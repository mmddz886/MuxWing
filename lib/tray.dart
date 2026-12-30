part of 'main.dart';

extension _Tray on _HomeState {
  String get runningSummary {
    final running = status.values.where((s) => s['pid'] != null);
    if (running.isEmpty) return '';
    final total = running.fold<int>(
      0,
      (sum, s) => sum + (s['bytes'] as int? ?? 0),
    );
    return '${running.length} 个客户端运行中${total > 0 ? " · 约 ${memory(total)}" : ""}';
  }

  // Only send display labels and opaque commands to the native menus.
  List<Json> trayItems() {
    Json client(String title, String id, String action) {
      final state = info(id);
      final suffix = state['pid'] == null
          ? ''
          : state['stale'] == true
          ? '  ·  待重启'
          : '  ·  运行中';
      return {'title': '$title$suffix', 'action': action};
    }

    final names = groups;
    final buckets = <String, List<Json>>{
      for (final group in names) group: [],
      '': [],
    };
    for (final p in displayProfiles) {
      final target = active(p);
      final title = target.id == p.id ? p.name : '${p.name} → ${target.name}';
      buckets[organizer[p.id].group]!.add(
        client(
          title.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' '),
          p.id,
          'profile:${p.id}:${p.revision}',
        ),
      );
    }
    final summary = runningSummary;
    return [
      {
        'title': preview
            ? 'MuxWing · 隔离预览'
            : summary.isEmpty
            ? '暂无运行中的客户端'
            : summary,
      },
      {'title': '显示主窗口', 'action': 'show'},
      {'title': '快捷切换', 'action': 'quick'},
      {},
      client('官方订阅', official, 'official'),
      client('聚合订阅', sharedWindow, 'shared'),
      {
        'title': 'API 配置',
        'children': [
          if (displayProfiles.isEmpty) {'title': '暂无配置'},
          if (names.isEmpty)
            ...buckets['']!
          else
            for (final e in buckets.entries)
              if (e.value.isNotEmpty)
                {'title': e.key.isEmpty ? '未分组' : e.key, 'children': e.value},
        ],
      },
      {},
      {
        'title': hasLegacy
            ? '自动压缩 · 沿用旧设置'
            : pendingCompression.isNotEmpty
            ? '自动压缩 · 重开后生效'
            : '自动压缩',
        'checked': compressionOn,
        'action': compressionOn ? 'compression:off' : 'compression:on',
      },
      {'title': '用量统计', 'action': 'usage'},
      {'title': '设置', 'action': 'settings'},
      {},
      {'title': '退出 MuxWing', 'action': 'quit'},
    ];
  }

  Future<void> syncTray() async {
    if (!mounted || !loaded) return;
    final items = trayItems();
    final snapshot = jsonEncode(items);
    if (snapshot == traySnapshot) return;
    traySnapshot = snapshot;
    try {
      await channel.invokeMethod<void>('tray', {'items': items});
    } on MissingPluginException {
      // Widget tests and hosts without a native tray.
    } on PlatformException {
      if (traySnapshot == snapshot) traySnapshot = null;
    }
  }

  Future<void> revealForTray() async {
    if (!trayNeedsWindow || !mounted) return;
    trayNeedsWindow = false;
    await call('reveal');
  }

  Future<void> runTray(String action) async {
    if (!loaded || trayBusy || testing || opening || closing) {
      await call('reveal');
      return;
    }
    if (toolsController.isOpen) toolsController.close();
    trayBusy = trayNeedsWindow = true;
    try {
      switch (action) {
        case 'quick':
          await revealForTray();
          if (mounted) await quickSwitch();
        case 'settings':
          await revealForTray();
          if (mounted) await openTool(Panel.settings);
        case 'usage':
          await revealForTray();
          if (mounted) await openTool(Panel.usage);
        case 'official':
        case 'shared':
          await openSubscription(action == 'shared');
        case 'compression:on':
        case 'compression:off':
          final enable = action == 'compression:on';
          if (enable == compressionOn) return;
          if (hasLegacy &&
              !await confirm(
                '统一自动压缩设置？',
                '当前沿用各配置的旧设置。继续后，所有 API 配置将统一${enable ? "开启" : "关闭"}自动压缩，旧配置会保留。',
                '确认',
              )) {
            return;
          }
          if (mounted) {
            await saveCompression(
              CompressionPolicy(enable, defaults),
              fromTray: true,
            );
          }
        default:
          if (!action.startsWith('profile:')) return;
          final p = profiles
              .where((p) => 'profile:${p.id}:${p.revision}' == action)
              .firstOrNull;
          if (p == null) {
            await revealForTray();
            if (mounted) flash('配置已变化，请重新打开快捷菜单。');
            return;
          }
          await open(p);
      }
    } catch (e) {
      update(() => error = message(e));
      await revealForTray();
    } finally {
      trayBusy = trayNeedsWindow = false;
    }
  }
}
