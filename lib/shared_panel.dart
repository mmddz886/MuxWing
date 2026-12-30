part of 'main.dart';

extension _SharedPanel on _HomeState {
  Future<void> _deliverDraft(Json fields) async {
    if (!mounted || hub?.run != fields['run']) return;
    if (Platform.isMacOS) {
      await call('switchDraft', fields);
      return;
    }
    await call('reveal');
    if (!mounted) return;
    final draft = fields['draft'] as String?;
    if (draft == null) {
      flash(fields['failure'] as String);
      return;
    }
    if (await confirm('续聊草稿已准备好', '请在聚合窗口新建聊天，选好目标模型后粘贴。检查内容后再发送。', '复制草稿')) {
      await Clipboard.setData(ClipboardData(text: draft));
      final pid = info(sharedWindow)['pid'];
      if (pid != null) await call('shared', {'pid': pid, 'id': sharedWindow});
    }
  }

  Future<bool> _switchConsent(SwitchPrompt prompt) async {
    if (!mounted || hub?.run != prompt.run) return false;
    if (Platform.isMacOS) {
      // The native panel follows the verified aggregate client. Never reveal
      // MuxWing or approve via a fallback if the target disappears.
      final approved = await call('switchConsent', prompt.arguments);
      return mounted && hub?.run == prompt.run && approved == true;
    }
    if (busy.isNotEmpty ||
        panel != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    await call('reveal');
    if (!mounted) return false;
    var approved = false;
    if (prompt.blocked && prompt.detail.isNotEmpty) {
      approved = await confirm(prompt.title, prompt.detail, prompt.action);
    } else if (prompt.blocked) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(prompt.title),
          actions: [
            button(prompt.action, () => Navigator.pop(ctx), primary: true),
          ],
        ),
      );
    } else {
      approved = await confirm(
        prompt.title,
        '${prompt.from} → ${prompt.to}\n${prompt.model} · 聊天 …${prompt.chat}\n\n${prompt.detail}\n\n${SwitchPrompt.warning}',
        prompt.action,
      );
    }
    final pid = info(sharedWindow)['pid'];
    if (pid != null && mounted) {
      try {
        await call('shared', {'pid': pid, 'id': sharedWindow});
      } catch (_) {
        return false;
      }
    }
    return approved;
  }

  Future<void> _manageShared(int pid, {required bool manage}) async {
    final connected =
        hub != null && hub!.run == info(sharedWindow)['compactRun'];
    final action = connected && !manage
        ? '切回窗口'
        : await ask(
            connected ? '聚合订阅正在运行' : '聚合订阅连接已断开',
            connected
                ? '已接入 ${[if (hub!.official) "官方订阅", ...hub!.routes.values.where((r) => (r['ids'] as List).isNotEmpty).map((r) => r["name"])].join("、")}。'
                      '${hub!.warnings.isEmpty ? "" : "\n\n${hub!.warnings.join("\n")}"}'
                      '\n\n更换配置前，请等任务完成，关闭聚合订阅窗口后重新打开。'
                : '请先保存工作，关闭聚合订阅窗口后重新打开，恢复本地转接。',
            [
              '切回窗口',
              if (connected && hub?.lastDraft != null) '复制续聊草稿',
              '关闭聚合订阅窗口',
            ],
          );
    if (action == null) return;
    if (action == '复制续聊草稿') {
      final text = hub?.lastDraft;
      if (text == null) {
        flash('草稿已过期，请重新生成。');
        return;
      }
      await Clipboard.setData(ClipboardData(text: text));
      flash('已复制，请在目标聊天中粘贴并检查。');
      return;
    }
    final quit = action == '关闭聚合订阅窗口';
    if (quit &&
        !await confirm(
          '关闭聚合订阅窗口？',
          '未完成的任务可能中断。其他独立窗口不受影响。',
          '确认退出',
          danger: true,
        )) {
      return;
    }
    await perform(quit ? '正在关闭聚合订阅窗口…' : '正在切回聚合订阅…', () async {
      await call('shared', {'id': sharedWindow, 'pid': pid, 'quit': quit});
      await refresh();
    });
  }

  Future<void> openShared({bool manage = false}) async {
    if (!mounted) return;
    final int? pid = info(sharedWindow)['pid'];
    if (pid != null) return _manageShared(pid, manage: manage);
    if (manage) return;
    if (!groupsReady()) return;
    final available = profiles.where((p) => p.hasKey).toList();
    if (available.isEmpty) {
      flash('请先添加带密钥的 API 配置。');
      return;
    }
    if (preview) {
      final count = previewModels.values.fold(
        0,
        (n, list) => n + list.selected.length,
      );
      flash('隔离预览 · 官方订阅和 $count 个已选 API 模型，不连接或启动客户端');
      return;
    }
    final cache = modelCache;
    if (cache == null) {
      flash('无法读取本地模型选择。');
      return;
    }
    final chosen = available.where(cache.hasSelection).toList();
    // Don't silently route requests to a site excluded in an older version.
    final legacy = chosen.where((p) => organizer[p.id].paused).toList();
    if (legacy.isNotEmpty) {
      final decision = await ask(
        '接入旧版曾排除的配置？',
        '以下配置在旧版中未参与聚合。接入后可能向这些站点发送请求。\n\n${legacy.map((p) => "${p.name} · ${p.url}").join("\n")}',
        ['本次跳过', '本次接入'],
      );
      if (decision == null || !mounted || !groupsReady()) return;
      if (decision == '本次跳过') chosen.removeWhere(legacy.contains);
    }
    await perform('正在检查 Codex 兼容性…', () async {
      final report = await Compatibility.check(
        await call('catalogCli') as String,
      );
      if (!report.shared) throw '${report.version} 未通过聚合订阅兼容性检查，请使用独立窗口。';
      if (!mounted) return;
      update(() => busy = '正在加载已选模型…');
      final current = await SharedHub.start(
        chosen,
        true,
        call,
        _switchConsent,
        compact: report.compact,
        deliver: report.handoff ? _deliverDraft : null,
        compression: compression,
        selection: cache.selection,
      );
      try {
        if (!mounted) {
          current.stop();
          return;
        }
        update(() => busy = '正在打开聚合订阅…');
        await call('shared', current.args);
        if (mounted && !current.ready.isCompleted) {
          update(() => busy = '正在等待 Codex 就绪…');
        }
        await current.ready.future.timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw '未收到 Codex 聚合订阅确认，已停止转接。请关闭聚合订阅窗口，改用独立窗口。',
        );
        if (!mounted) {
          current.stop();
          return;
        }
        hub = current;
        await refresh();
      } catch (_) {
        if (hub != current) current.stop();
        await refresh();
        rethrow;
      }
    });
  }
}
