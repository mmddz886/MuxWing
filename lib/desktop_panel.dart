part of 'main.dart';

extension _DesktopPanel on _HomeState {
  bool get hasUpdate => release?.newerThan(appVersion) == true;
  bool get desktopEnabled => widget.nativeDesktop && !preview;

  void setupDesktop() {
    final root = compressionRoot;
    if (root == null) return;
    try {
      final store = DesktopStore(root);
      prefs = store.load();
      desktopStore = store;
    } catch (_) {
      settingsError = '无法读取 desktop-settings.json，已保留原文件并暂停保存。';
      return;
    }
    applyTheme();
    if (!desktopEnabled) return;
    if (prefs.shortcut.isNotEmpty) {
      changeShortcut(prefs.shortcut, startup: true);
    }
    if (prefs.autoCheck) checkUpdate();
  }

  void applyTheme() {
    widget.onTheme?.call(prefs.theme);
    if (desktopEnabled) {
      call('appearance', {'theme': prefs.theme.name}).catchError((_) => null);
    }
  }

  bool savePrefs(DesktopSettings next) {
    if (desktopStore == null) return false;
    try {
      desktopStore!.save(next);
      final themeChanged = prefs.theme != next.theme;
      update(() => prefs = next);
      if (themeChanged) applyTheme();
      return true;
    } catch (_) {
      pauseHealth('设置无法写入，监测已暂停。原文件已保留，请重启后检查设置。');
      return false;
    }
  }

  Future<void> readLogin([bool? enabled]) async {
    if (!desktopEnabled || changingLogin) return;
    update(() => changingLogin = true);
    try {
      final result = await call('login', {'enabled': ?enabled});
      update(() => loginState = result as String);
    } catch (_) {
      update(() => loginState = 'error');
    } finally {
      update(() => changingLogin = false);
    }
  }

  Future<void> changeShortcut(String key, {bool startup = false}) async {
    if (!desktopEnabled || changingShortcut) return;
    update(() => changingShortcut = true);
    final old = registeredShortcut;
    try {
      await call('hotkey', {'key': key});
      if (!mounted) return;
      if (!startup && !savePrefs(prefs.copyWith(shortcut: key))) {
        await call('hotkey', {'key': old});
        return;
      }
      update(() {
        registeredShortcut = key;
        shortcutError = '';
      });
    } catch (_) {
      update(() => shortcutError = '无法注册快捷键 $key，请检查是否已被占用。');
    } finally {
      update(() => changingShortcut = false);
    }
  }

  Future<void> checkUpdate() async {
    if (!desktopEnabled || updateClient != null) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    update(() {
      updateClient = client;
      updateStatus = '正在检查…';
    });
    try {
      final info = await latestRelease(
        client,
      ).timeout(const Duration(seconds: 12));
      update(() {
        release = info;
        updateStatus = hasUpdate ? '发现新版本 ${info.version}' : '已是最新版本';
      });
    } catch (_) {
      update(() => updateStatus = '检查失败，请稍后重试');
    } finally {
      client.close(force: true);
      update(() => updateClient = null);
    }
  }

  Future<void> openRelease([bool? zip]) async {
    if (!hasUpdate || !desktopEnabled) return;
    try {
      await call('openRelease', {
        'url': release!.link(zip: zip, windows: Platform.isWindows),
      });
    } catch (_) {
      if (mounted && panel == Panel.settings) {
        toolMessage('无法打开浏览器，请检查默认浏览器设置。', failed: true);
      }
    }
  }

  Widget desktopAction(
    String text,
    IconData icon,
    VoidCallback action, {
    bool badge = false,
  }) => IconButton(
    tooltip: text,
    onPressed: action,
    style: IconButton.styleFrom(
      fixedSize: const Size.square(32),
      minimumSize: Size.zero,
      padding: EdgeInsets.zero,
      foregroundColor: fg,
    ),
    icon: Badge(
      isLabelVisible: badge,
      backgroundColor: accent,
      child: Icon(icon, size: 18),
    ),
  );

  Widget preference(String text, Widget action, {String hint = ''}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    child: Row(
      spacing: 10,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 3,
            children: [
              Text(text, style: label),
              if (hint.isNotEmpty) toolHint(hint),
            ],
          ),
        ),
        action,
      ],
    ),
  );

  Widget choices<T>(Map<T, String> items, T value, ValueChanged<T>? select) =>
      Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: fg.withValues(alpha: .07),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in items.entries)
              TextButton(
                onPressed: select == null ? null : () => select(item.key),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  minimumSize: const Size(32, 26),
                  visualDensity: VisualDensity.standard,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                  backgroundColor: item.key == value ? surface : null,
                  foregroundColor: item.key == value ? accent : fg,
                  textStyle: small.copyWith(fontWeight: FontWeight.w600),
                ),
                child: Text(item.value),
              ),
          ],
        ),
      );

  Widget profileSettings() => section([
    Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const PageStorageKey(Panel.settings),
        initiallyExpanded: displayProfiles.length <= 4,
        dense: true,
        tilePadding: const EdgeInsets.only(left: 14, right: 10),
        title: Row(
          spacing: 8,
          children: [
            Flexible(child: toolTitle('编辑 API 配置')),
            Text(
              '${displayProfiles.length}',
              style: small.copyWith(color: muted),
            ),
          ],
        ),
        children: [
          for (final p in displayProfiles) ...[
            Divider(height: 1, indent: 14, color: edge),
            Tooltip(
              message: '编辑${p.name}',
              child: InkWell(
                onTap: () => edit(p),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Row(
                    spacing: 10,
                    children: [
                      SizedBox.square(
                        dimension: 22,
                        child: FittedBox(child: avatar(p)),
                      ),
                      Expanded(
                        child: Text(
                          p.name,
                          style: label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text('编辑', style: label.copyWith(color: accent)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  ]);

  Widget settingsPanel() {
    final editable = desktopStore != null && settingsError.isEmpty;
    final hotkeyPrefix = Platform.isMacOS ? 'Control + Option' : 'Ctrl + Alt';
    return toolPage(
      Panel.settings,
      [
        if (settingsError.isNotEmpty) toolHint(settingsError),
        if (preview) toolHint('隔离预览中，系统设置和联网检查已关闭。'),
        if (displayProfiles.isNotEmpty) profileSettings(),
        section([
          preference(
            '外观',
            choices<ThemeMode>(
              const {
                ThemeMode.system: '跟随系统',
                ThemeMode.light: '浅色',
                ThemeMode.dark: '深色',
              },
              prefs.theme,
              editable ? (v) => savePrefs(prefs.copyWith(theme: v)) : null,
            ),
          ),
          Divider(height: 1, color: edge, indent: 14),
          preference(
            '登录时启动',
            loginState == 'error'
                ? button('重试', () => readLogin(), link: true)
                : compactSwitch(
                    loginState == 'on',
                    desktopEnabled && !changingLogin ? readLogin : null,
                  ),
            hint: switch (loginState) {
              'approval' => '请在系统设置的登录项中允许 MuxWing。',
              'error' => '无法设置登录项，请检查系统权限。',
              _ => '',
            },
          ),
          Divider(height: 1, color: edge, indent: 14),
          preference(
            '关闭窗口后继续运行',
            compactSwitch(
              prefs.background,
              editable ? (v) => savePrefs(prefs.copyWith(background: v)) : null,
            ),
            hint: prefs.background
                ? (Platform.isMacOS ? '可从菜单栏重新打开。' : '可从系统托盘重新打开。')
                : '关闭会退出应用并中断聚合和转接服务。',
          ),
        ]),
        toolTitle('快捷切换'),
        section([
          preference(
            '窗口内快捷键',
            Text(
              Platform.isMacOS ? '⌘ K' : 'Ctrl + K',
              style: label.copyWith(color: muted),
            ),
          ),
          Divider(height: 1, color: edge, indent: 14),
          preference(
            '全局快捷键',
            choices<String>(
              const {'': '关闭', 'M': 'M', 'K': 'K', 'J': 'J'},
              registeredShortcut,
              editable && desktopEnabled && !changingShortcut
                  ? (key) => changeShortcut(key)
                  : null,
            ),
            hint: '$hotkeyPrefix + 字母',
          ),
          if (shortcutError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(10),
              child: toolHint(shortcutError),
            ),
        ]),
        toolTitle('版本更新'),
        section([
          preference(
            '启动时检查更新',
            compactSwitch(
              prefs.autoCheck,
              editable && !preview
                  ? (v) => savePrefs(prefs.copyWith(autoCheck: v))
                  : null,
            ),
            hint: '从 GitHub 获取正式版信息。',
          ),
          Divider(height: 1, color: edge, indent: 14),
          preference(
            'MuxWing $appVersion',
            button(
              '检查更新',
              desktopEnabled && updateClient == null ? checkUpdate : null,
              link: true,
            ),
            hint: updateStatus,
          ),
          if (hasUpdate)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  toolHint('下载 ${release!.version} 后，请退出 MuxWing 再安装。'),
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      button(
                        Platform.isWindows ? '下载 EXE' : '下载 DMG',
                        () => openRelease(false),
                        primary: true,
                      ),
                      button('ZIP', () => openRelease(true)),
                      button('更新说明', () => openRelease(), link: true),
                    ],
                  ),
                ],
              ),
            ),
        ]),
      ],
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          toolsMenu(),
          button('新增配置', () => edit(), primary: true, icon: Icons.add),
        ],
      ),
    );
  }

  bool canWatch(Profile p) =>
      desktopEnabled &&
      p.hasKey &&
      organizer.available &&
      !organizer[p.id].paused &&
      desktopStore != null &&
      settingsError.isEmpty;

  Set<String> get watchedIds => {
    if (prefs.monitored.isNotEmpty)
      for (final p in profiles)
        if (canWatch(p) && prefs.monitored.contains(monitorId(p))) monitorId(p),
  };

  bool authorized(Profile p) {
    if (!mounted ||
        !canWatch(p) ||
        find(p.id)?.revision != p.revision ||
        !prefs.monitored.contains(monitorId(p))) {
      return false;
    }
    try {
      desktopStore!.requireCurrent();
      organizer.requireCurrent(compressionRoot!);
      return true;
    } catch (_) {
      pauseHealth('设置或分组文件已变化，健康监测已暂停。请重启应用。');
      return false;
    }
  }

  void pauseHealth(String reason) {
    healthTimer?.cancel();
    healthTimer = null;
    health.retain({});
    update(() => settingsError = reason);
  }

  void syncHealth([Profile? added]) {
    if (!mounted) return;
    final watched = watchedIds;
    health.retain(watched);
    if (watched.isEmpty) {
      healthTimer?.cancel();
      healthTimer = null;
      return;
    }
    if (healthTimer == null) {
      healthTimer = Timer.periodic(
        const Duration(minutes: 5),
        (_) => startHealth(),
      );
      startHealth();
    } else if (added != null) {
      startHealth(added);
    }
  }

  void startHealth([Profile? added]) {
    if (!desktopEnabled || healthTimer == null) return;
    health.run(
      added == null
          ? displayProfiles.where((p) => prefs.monitored.contains(monitorId(p)))
          : [added],
      allowed: authorized,
      resolve: (p) async =>
          await call('resolve', {'profile': p.toJson()}) as String,
      changed: () => update(),
    );
  }

  Future<void> toggleHealth(Profile p, bool enabled) async {
    final id = monitorId(p);
    if (enabled &&
        (!canWatch(p) ||
            !await confirm(
              '开启「${p.name}」的监测？',
              '现在及之后每 5 分钟，使用此配置的 API Key 请求下方站点的模型列表。不会发送聊天内容。\n\n${p.url}',
              '开启监测',
            ))) {
      return;
    }
    if (!mounted || find(p.id)?.revision != p.revision) return;
    final selected = {...prefs.monitored};
    selected.retainAll(profiles.map(monitorId).toSet());
    if (enabled) {
      selected.add(id);
    } else {
      selected.remove(id);
    }
    if (!savePrefs(prefs.copyWith(monitored: selected))) return;
    syncHealth(enabled ? p : null);
  }

  String healthTime(DateTime time) =>
      TimeOfDay.fromDateTime(time).format(context);
  String healthText(HealthResult result) =>
      '${result.latency == null ? result.lastError : "可用 · ${result.latency} ms"} · ${healthTime(result.at)}';

  Widget healthAvatar(Profile? p) {
    final image = FittedBox(child: avatar(p));
    if (p == null || health.results.isEmpty) return image;
    final result = health.results[monitorId(p)];
    if (result == null) return image;
    return Tooltip(
      message: healthText(result),
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          image,
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: result.latency == null ? Colors.orange : green,
                border: Border.all(color: sectionColor, width: 1.6),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget healthPanel() {
    final watched = watchedIds;
    return toolPage(
      Panel.health,
      [
        toolHint('按站点开启，每 5 分钟检查一次。延迟为读取模型列表的耗时，不代表生成速度。'),
        if (settingsError.isNotEmpty) toolHint(settingsError),
        if (preview) toolHint('隔离预览中，健康监测已关闭。'),
        if (!organizer.available) toolHint('无法读取分组，健康监测已暂停。'),
        if (profiles.isEmpty) toolHint('请先添加 API 配置。'),
        for (final p in displayProfiles) healthRow(p),
      ],
      trailing: button(
        health.current == null ? '立即检查' : '检查中…',
        watched.isNotEmpty && health.current == null
            ? () => startHealth()
            : null,
        link: true,
      ),
    );
  }

  Widget healthRow(Profile p) {
    final id = monitorId(p), result = health.results[id];
    final enabled = prefs.monitored.contains(id);
    final status = !p.hasKey
        ? '缺少 API Key'
        : organizer[p.id].paused
        ? '已暂停'
        : !enabled
        ? '未开启'
        : health.current == id
        ? '检查中…'
        : result == null
        ? '等待检查'
        : healthText(result);
    return section([
      preference(
        p.name,
        compactSwitch(
          enabled,
          settingsError.isEmpty && (canWatch(p) || enabled)
              ? (v) => toggleHealth(p, v)
              : null,
        ),
        hint: Uri.tryParse(p.url)?.host ?? '',
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              status,
              style: small.copyWith(
                color: result == null
                    ? muted
                    : result.latency == null
                    ? Colors.orange
                    : green,
              ),
            ),
            if (result?.latency != null && result?.lastError != null)
              toolHint(
                '上次异常 · ${healthTime(result!.failedAt!)} · ${result.lastError}',
              ),
          ],
        ),
      ),
    ]);
  }
}
