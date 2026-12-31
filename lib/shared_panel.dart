part of 'main.dart';

extension _SharedPanel on _HomeState {
  bool get quotaBlocked => quota?.blocked == true;

  Future<void> refreshQuota({
    Duration maxAge = const Duration(minutes: 2),
  }) async {
    if (preview || compressionRoot == null || desktopAvailable != true) return;
    if (quotaPending != null) return quotaPending;
    if (quotaChecked != null &&
        DateTime.now().difference(quotaChecked!) < maxAge) {
      return;
    }
    quotaPending = _readQuota();
    update();
    await quotaPending;
    update(() {
      quotaPending = null;
      quotaChecked = DateTime.now();
    });
  }

  Future<void> _readQuota() async {
    final previous = quota;
    OfficialQuota? next;
    try {
      next = await call('sharedQuota', {'root': compressionRoot});
    } catch (_) {
      // A missing login or an offline CLI does not establish exhaustion.
    }
    // An in-flight read must not overwrite a newer live restriction.
    if (quota != previous || (quotaBlocked && next?.available != true)) return;
    quota = next;
  }

  Widget sharedDetails() {
    final current = quota;
    final low = current?.low == true;
    final blocked = quotaBlocked;
    final tokens = current?.tokens;
    final percent = current?.percent;
    final left = switch ((tokens, percent)) {
      (final int n, _) => '${shortTokens(n)} Tokens',
      (_, 0) => '<1%',
      (_, final int n) => '$n%',
      _ => null,
    };
    final text = blocked
        ? '官方流量已用完，仅可使用 API'
        : left != null
        ? '官方流量${low ? "仅剩" : "剩余"} $left'
        : current?.available == true
        ? '官方流量可用'
        : quotaPending != null
        ? '正在查询官方流量…'
        : '暂未获取官方流量';
    final hint = [
      if (tokens != null) '剩余 ${formatTokens(tokens)} Tokens',
      if (tokens == null && percent != null) '按官方限额中剩余比例最低的周期显示',
      if (blocked) '官方额度恢复后可重新选择「官方 + API」',
      if (current == null) '请确认已在聚合窗口登录官方账号',
      if (!preview) '点击刷新官方流量',
    ].join('\n');
    final running = info(sharedWindow)['pid'] != null;
    final disconnected = running && hub == null;
    final apiOnly = running
        ? hub?.official == false
        : blocked || preferredApiOnly;
    final locked = blocked && apiOnly;
    final mode = disconnected
        ? '选择模式'
        : apiOnly
        ? '仅 API'
        : '官方 + API';
    final red = dark ? Colors.redAccent.shade100 : Colors.red.shade700;
    final yellow = dark ? const Color(0xffffd54f) : const Color(0xff957000);
    final description = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        if (blocked || low)
          Icon(
            blocked ? Icons.error_outline_rounded : Icons.warning_rounded,
            color: blocked ? red : const Color(0xffffc400),
            size: 14,
          ),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: small.copyWith(
              fontSize: 11,
              color: blocked
                  ? red
                  : low
                  ? yellow
                  : muted,
            ),
          ),
        ),
      ],
    );
    final selector = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Text(
          mode,
          style: small.copyWith(
            fontSize: 11,
            color: locked ? muted : fg.withValues(alpha: .76),
          ),
        ),
        Icon(
          locked ? Icons.lock_rounded : Icons.keyboard_arrow_down_rounded,
          size: locked ? 11 : 15,
          color: muted,
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(left: _nameInset, right: 14, bottom: 6),
      child: SizedBox(
        height: 20,
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: hint,
                  child: InkWell(
                    onTap: preview
                        ? null
                        : () => refreshQuota(maxAge: Duration.zero),
                    child: description,
                  ),
                ),
              ),
            ),
            if (locked)
              Tooltip(message: '官方流量已用完，仅可使用 API', child: selector)
            else
              PopupMenuButton<bool>(
                tooltip: '选择聚合模式',
                position: PopupMenuPosition.under,
                offset: const Offset(0, 4),
                enabled: loaded && busy.isEmpty,
                onSelected: (only) {
                  if (quotaBlocked && !only) return;
                  if (running != (info(sharedWindow)['pid'] != null)) return;
                  if (running) {
                    if (disconnected || only != apiOnly) {
                      openSubscription(true, apiOnly: only);
                    }
                  } else {
                    update(() => preferredApiOnly = only);
                  }
                },
                itemBuilder: (_) => [
                  for (final only in [false, true])
                    PopupMenuItem(
                      value: only,
                      enabled: only || !quotaBlocked,
                      height: 34,
                      child: Row(
                        spacing: 8,
                        children: [
                          SizedBox(
                            width: 15,
                            child: !disconnected && only == apiOnly
                                ? Icon(
                                    Icons.check_rounded,
                                    color: accent,
                                    size: 15,
                                  )
                                : null,
                          ),
                          Text(only ? '仅 API' : '官方 + API', style: label),
                        ],
                      ),
                    ),
                ],
                child: selector,
              ),
          ],
        ),
      ),
    );
  }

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

  Future<bool> _confirmSharedRestart(
    SharedHub replacement,
    ApiSelection? selection,
  ) async {
    // Validate the target before interrupting a working window.
    if (selection != null) {
      final site = replacement.bridges[selection.provider];
      if (hub?.run != selection.run ||
          site?.allowed?.contains(selection.model) != true) {
        return false;
      }
    }
    final tasks = await taskNotice(sharedWindow);
    final title = replacement.official ? '重新接入官方订阅？' : '切换到仅 API 模式？';
    final detail = [
      if (selection != null)
        '官方额度受限，可能导致「${replacement.routes[selection.provider]!["name"]}」也无法发送。',
      replacement.official
          ? '将重新显示官方模型和聊天，已接入的 API 仍可使用。'
          : '本次只使用已勾选的第三方 API。官方聊天会暂时隐藏，登录和记录保留。',
      '$tasks请先保存未发送的内容。只会重开聚合订阅窗口。',
    ].join('\n\n');
    const action = '切换并重启';
    if (selection != null && Platform.isMacOS) {
      return await call('switchConsent', {
            'run': selection.run,
            'purpose': 'apiOnly',
            'notice': title,
            'detail': detail,
            'action': action,
          }) ==
          true;
    }
    if (selection != null) await call('reveal');
    return confirm(title, detail, action);
  }

  Future<void> _offerApiOnly(ApiSelection selection) async {
    if (!mounted ||
        hub?.run != selection.run ||
        info(sharedWindow)['compactRun'] != selection.run) {
      return;
    }
    update(() => quota = const OfficialQuota(blocked: true));
    if (busy.isNotEmpty || ModalRoute.of(context)?.isCurrent != true) return;
    await openShared(apiOnly: true, selection: selection);
  }

  Future<void> openShared({
    bool manage = false,
    bool? apiOnly,
    ApiSelection? selection,
  }) async {
    if (!mounted) return;
    final int? pid = info(sharedWindow)['pid'];
    if (pid != null && (apiOnly == null || hub?.official == !apiOnly)) {
      return _manageShared(pid, manage: manage);
    }
    if (manage) return;
    final requestedApiOnly = apiOnly ?? (preferredApiOnly || quotaBlocked);
    if (!requestedApiOnly) {
      await refreshQuota(maxAge: const Duration(seconds: 30));
      if (!mounted || busy.isNotEmpty || info(sharedWindow)['pid'] != pid) {
        return;
      }
      if (apiOnly == null && preferredApiOnly) return;
      if (quotaBlocked && apiOnly == false) {
        flash('官方流量已用完，仅可使用 API。');
        return;
      }
    }
    final includeOfficial = !requestedApiOnly && !quotaBlocked;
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
      flash(
        '隔离预览 · ${includeOfficial ? "官方订阅和 " : "仅 "}$count 个已选 API 模型，不连接或启动客户端',
      );
      return;
    }
    final cache = modelCache;
    if (cache == null) {
      flash('无法读取本地模型选择。');
      return;
    }
    final chosen = available.where(cache.hasSelection).toList();
    if (selection != null) {
      // A limit notice may only reopen the sites already in this window.
      chosen.removeWhere((p) => hub?.uses(p.id) != true);
    }
    // Don't silently route requests to a site excluded in an older version.
    final legacy = chosen.where((p) => organizer[p.id].paused).toList();
    if (legacy.isNotEmpty && selection == null) {
      final decision = await ask(
        '接入旧版曾排除的配置？',
        '以下配置在旧版中未参与聚合。接入后可能向这些站点发送请求。\n\n${legacy.map((p) => "${p.name} · ${p.url}").join("\n")}',
        ['本次跳过', '本次接入'],
      );
      if (decision == null || !mounted || !groupsReady()) return;
      if (decision == '本次跳过') chosen.removeWhere(legacy.contains);
    }
    if (!includeOfficial && chosen.isEmpty) {
      flash('请先点击 API 配置，勾选要使用的模型。');
      return;
    }
    // The client can report a saved API selection as soon as /ready returns,
    // before the launch and first poll have published the new run and PID.
    final launched = Completer<void>();
    await perform('正在检查 Codex 兼容性…', () async {
      final report = await Compatibility.check(
        await call('catalogCli') as String,
      );
      if (!report.shared) throw '${report.version} 未通过聚合订阅兼容性检查，请使用独立窗口。';
      if (!report.speed && chosen.any((p) => p.fastMode)) {
        throw '${report.version} 不支持快速模式，请更新 Codex，或在 API 配置编辑页关闭快速模式后重试。';
      }
      if (!mounted) return;
      update(() => busy = '正在加载已选模型…');
      final current = await SharedHub.start(
        chosen,
        includeOfficial,
        call,
        _switchConsent,
        compact: report.compact,
        speed: report.speed,
        deliver: includeOfficial && report.handoff ? _deliverDraft : null,
        usageBlocked: (choice) async {
          await launched.future;
          await _offerApiOnly(choice);
        },
        compression: compression,
        selection: cache.selection,
      );
      try {
        if (!mounted) return;
        if (pid != null) {
          final restart = await _confirmSharedRestart(current, selection);
          if (!restart || !mounted) return;
          if (includeOfficial && quotaBlocked) {
            flash('官方流量已用完，仅可使用 API。');
            return;
          }
          update(() => busy = '正在关闭聚合订阅窗口…');
          await call('shared', {'id': sharedWindow, 'pid': pid, 'quit': true});
          hub?.stop();
          hub = null;
          if (!mounted) return;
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
        if (!mounted) return;
        preferredApiOnly = !current.official;
        hub = current;
        await refresh();
      } catch (_) {
        await refresh();
        rethrow;
      } finally {
        if (hub != current) current.stop();
      }
    }).whenComplete(launched.complete);
  }
}
