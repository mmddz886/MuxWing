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
    } catch (error, stack) {
      recordFailure('settings.load', error, stack);
      settingsError = '无法读取 desktop-settings.json，已保留原文件并暂停保存。';
      return;
    }
    applyTheme();
    if (!desktopEnabled) return;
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
    } catch (error, stack) {
      recordFailure('settings.save', error, stack);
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
    } catch (error, stack) {
      if (mounted) recordFailure('update.check', error, stack);
      update(() => updateStatus = '检查失败，请稍后重试');
    } finally {
      client.close(force: true);
      update(() => updateClient = null);
    }
  }

  Future<void> openRelease([bool? zip]) async {
    if (!hasUpdate || !desktopEnabled) return;
    await openProjectPage(release!.link(zip: zip, windows: Platform.isWindows));
  }

  Future<void> openProjectPage(String url) async {
    if (!desktopEnabled) return;
    try {
      await call('openRelease', {'url': url});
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

  Widget settingsHeading(String title, IconData icon) => Padding(
    padding: const EdgeInsets.only(left: 2, top: 6),
    child: Row(
      spacing: 7,
      children: [
        Icon(icon, size: 15, color: muted),
        Text(
          title,
          style: small.copyWith(color: muted, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

  Widget preference(
    String text,
    Widget action, {
    String hint = '',
    bool flexible = false,
    bool actionWithTitle = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: LayoutBuilder(
      builder: (context, constraints) {
        if (actionWithTitle) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              Row(
                spacing: 12,
                children: [
                  Expanded(child: Text(text, style: label)),
                  action,
                ],
              ),
              if (hint.isNotEmpty) toolHint(hint),
            ],
          );
        }
        final description = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(text, style: label),
            if (hint.isNotEmpty) toolHint(hint),
          ],
        );
        if (flexible &&
            (constraints.maxWidth < 300 ||
                MediaQuery.textScalerOf(context).scale(13) > 16)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              description,
              Align(alignment: Alignment.centerLeft, child: action),
            ],
          );
        }
        return Row(
          spacing: 12,
          children: [
            Expanded(child: description),
            action,
          ],
        );
      },
    ),
  );

  Widget segmentedChoices<T>(
    Map<T, String> items,
    T value,
    ValueChanged<T>? select,
  ) => Container(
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
    for (var i = 0; i < displayProfiles.length; i++) ...[
      if (i > 0) Divider(height: 1, indent: 48, color: edge),
      Tooltip(
        message: '编辑${displayProfiles[i].name}',
        child: InkWell(
          onTap: () => edit(displayProfiles[i]),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              spacing: 10,
              children: [
                SizedBox.square(
                  dimension: 24,
                  child: FittedBox(child: avatar(displayProfiles[i])),
                ),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          displayProfiles[i].name,
                          style: label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (displayProfiles[i].fastMode) ...[
                        const SizedBox(width: 2),
                        fastModeIndicator(),
                      ],
                      const SizedBox(width: 6),
                      Tooltip(
                        message: '选择${displayProfiles[i].name}的模型',
                        child: TextButton(
                          onPressed: testing
                              ? null
                              : () => showModels(displayProfiles[i]),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(0, 28),
                            textStyle: small,
                          ),
                          child: modelCountText(
                            modelCounts[displayProfiles[i].id],
                            active: false,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Text('编辑', style: small.copyWith(color: accent)),
                Icon(Icons.chevron_right_rounded, size: 16, color: muted),
              ],
            ),
          ),
        ),
      ),
    ],
  ]);

  Widget settingsPanel() => switch (settingsPage) {
    _SettingsPage.profiles => profilesSettingsPanel(),
    _SettingsPage.compression => chatSettingsPanel(),
    _SettingsPage.general => generalSettingsPanel(),
    _SettingsPage.update => updatesSettingsPanel(),
    _SettingsPage.diagnostics => diagnosticsPanel(),
  };

  List<Widget> get settingsNotices => [
    if (settingsError.isNotEmpty) toolHint(settingsError),
    if (preview) toolHint('隔离预览中，系统设置和联网检查已关闭。'),
  ];

  Widget profilesSettingsPanel() => settingsCategory('API 配置', [
    ...settingsNotices,
    toolHint('编辑 API 配置，管理连接信息和已加入聚合的模型。'),
    if (displayProfiles.isNotEmpty)
      profileSettings()
    else
      toolCard(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            toolTitle('还没有 API 配置'),
            toolHint('添加服务商的 API 端点和密钥，再勾选要使用的模型。'),
          ],
        ),
      ),
  ], trailing: button('新增配置', () => edit(), primary: true, icon: Icons.add));

  Widget chatSettingsPanel() => settingsCategory('自动压缩', [
    ...settingsNotices,
    toolHint('为独立 API 窗口和聚合订阅中的 API 会话提前整理上下文，修改自动保存。'),
    section([
      preference(
        '启用自动压缩',
        Semantics(
          label: '所有 API 自动压缩',
          child: compactSwitch(
            compressionOn,
            (v) => queueCompression(() => CompressionPolicy(v, defaults)),
          ),
        ),
        actionWithTitle: true,
        hint: compressionOn ? '按照下方规则提前压缩，各会话独立计算。' : '提前压缩已关闭 · Codex 仍可能自行压缩',
      ),
    ]),
    compressionRules(),
    compressionCard(),
    toolHint('压缩用于腾出上下文空间，不能保证解除服务商的会话轮数限制，摘要可能消耗额度。'),
    toolHint('修改后，新打开的 API 窗口使用新规则；运行中的窗口需重开后生效。'),
  ]);

  Widget generalSettingsPanel() {
    final editable = desktopStore != null && settingsError.isEmpty;
    return settingsCategory('通用与外观', [
      ...settingsNotices,
      toolHint('设置 MuxWing 的显示外观和运行方式，更改自动保存。'),
      settingsHeading('外观', Icons.palette_outlined),
      section([
        preference(
          '外观',
          segmentedChoices<ThemeMode>(
            const {
              ThemeMode.system: '跟随系统',
              ThemeMode.light: '浅色',
              ThemeMode.dark: '深色',
            },
            prefs.theme,
            editable ? (v) => savePrefs(prefs.copyWith(theme: v)) : null,
          ),
          flexible: true,
        ),
      ]),
      settingsHeading('运行方式', Icons.tune_rounded),
      section([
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
    ]);
  }

  Widget updatesSettingsPanel() {
    final editable = desktopStore != null && settingsError.isEmpty;
    return settingsCategory('当前版本', [
      ...settingsNotices,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          spacing: 10,
          children: [
            SizedBox.square(
              dimension: 52,
              child: Image.asset('assets/muxwing.png'),
            ),
            Text('MuxWing $appVersion', style: heading),
            if (updateStatus.isNotEmpty) toolHint(updateStatus),
            button(
              updateClient == null ? '检查更新' : '正在检查…',
              desktopEnabled && updateClient == null ? checkUpdate : null,
              primary: true,
            ),
          ],
        ),
      ),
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
      toolCard(
        Align(
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              toolTitle('官方仓库'),
              toolHint('github.com/mmddz886/MuxWing'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  button(
                    '访问 GitHub',
                    desktopEnabled
                        ? () => openProjectPage(officialRepositoryUrl)
                        : null,
                    icon: Icons.open_in_new_rounded,
                  ),
                  button(
                    '发布记录',
                    desktopEnabled
                        ? () => openProjectPage(releaseHistoryUrl)
                        : null,
                    icon: Icons.open_in_new_rounded,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ]);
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
    } catch (error, stack) {
      recordFailure('health.settingsChanged', error, stack);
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
    final items = displayProfiles.toList();
    final checking = health.current != null;
    return toolPage(
      Panel.health,
      [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: dark ? .10 : .045),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: .12)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 7,
                    children: [
                      Icon(
                        Icons.monitor_heart_outlined,
                        size: 17,
                        color: accent,
                      ),
                      Text('自动连接检测', style: label.copyWith(color: fg)),
                    ],
                  ),
                  Text(
                    '已开启 ${watched.length} / ${items.length}',
                    style: small.copyWith(color: accent),
                  ),
                ],
              ),
              toolHint('按站点开启，每 5 分钟检查一次。仅请求模型列表，不发送聊天内容。'),
            ],
          ),
        ),
        if (settingsError.isNotEmpty) toolHint(settingsError),
        if (preview) toolHint('隔离预览中，健康监测已关闭。'),
        if (!organizer.available) toolHint('无法读取分组，健康监测已暂停。'),
        if (items.isEmpty)
          toolCard(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Column(
                spacing: 10,
                children: [
                  Icon(Icons.dns_outlined, size: 28, color: muted),
                  toolTitle('还没有可检测的站点'),
                  toolHint('添加 API 配置后，即可开启自动连接检测。'),
                  button(
                    '添加 API 配置',
                    () => selectSettingsPage(_SettingsPage.profiles),
                    link: true,
                  ),
                ],
              ),
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Expanded(child: toolTitle('站点列表')),
                Text('自动检测', style: small.copyWith(color: muted)),
              ],
            ),
          ),
          section([
            for (var i = 0; i < items.length; i++) ...[
              if (i != 0)
                Divider(height: 1, thickness: .7, indent: 14, endIndent: 14),
              healthRow(items[i]),
            ],
          ]),
          toolHint('延迟为读取模型列表的耗时，不代表生成速度。'),
        ],
      ],
      trailing: Tooltip(
        message: watched.isEmpty
            ? '请先开启至少一个站点的自动检测'
            : checking
            ? '正在检查已开启的站点'
            : '检查所有已开启的站点',
        child: FilledButton.tonalIcon(
          onPressed: watched.isNotEmpty && !checking
              ? () => startHealth()
              : null,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            textStyle: small.copyWith(fontWeight: FontWeight.w500),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          icon: Icon(Icons.refresh_rounded, size: 16),
          label: Text(checking ? '检查中…' : '立即检查'),
        ),
      ),
    );
  }

  Widget healthRow(Profile p) {
    final id = monitorId(p), result = health.results[id];
    final enabled = prefs.monitored.contains(id);
    final watching = enabled && canWatch(p);
    final checking = watching && health.current == id;
    final status = !p.hasKey
        ? '缺少 API Key'
        : organizer[p.id].paused
        ? '已暂停'
        : !enabled
        ? '未开启'
        : !watching
        ? '监测已暂停'
        : checking
        ? '检查中…'
        : result == null
        ? '等待检查'
        : result.latency == null
        ? result.lastError!
        : '可用 · ${result.latency} ms';
    final color = !watching
        ? muted
        : checking || result == null
        ? accent
        : result.latency == null
        ? (dark ? const Color(0xffffb45b) : const Color(0xffad6100))
        : (dark ? green : const Color(0xff138257));
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 5,
        children: [
          Icon(
            checking
                ? Icons.sync_rounded
                : watching && result != null
                ? result.latency == null
                      ? Icons.error_outline_rounded
                      : Icons.check_circle_outline_rounded
                : Icons.circle,
            size: watching && (checking || result != null) ? 13 : 5,
            color: color,
          ),
          Flexible(
            child: Text(status, style: small.copyWith(color: color)),
          ),
        ],
      ),
    );
    final toggle = Tooltip(
      message: '${enabled ? '关闭' : '开启'}「${p.name}」的自动检测',
      child: Semantics(
        label: '${p.name}自动检测',
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: compactSwitch(
              enabled,
              settingsError.isEmpty && (canWatch(p) || enabled)
                  ? (v) => toggleHealth(p, v)
                  : null,
            ),
          ),
        ),
      ),
    );
    return Padding(
      key: ValueKey('health-row-${p.id}'),
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth < 440 ||
              MediaQuery.textScalerOf(context).scale(13) > 16;
          final identity = Row(
            spacing: 8,
            children: [
              SizedBox.square(
                dimension: 28,
                child: FittedBox(child: avatar(p)),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Tooltip(message: p.name, child: toolTitle(p.name)),
                    Text(
                      Uri.tryParse(p.url)?.host ?? p.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small.copyWith(color: muted),
                    ),
                  ],
                ),
              ),
            ],
          );
          final details = Column(
            crossAxisAlignment: stacked
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.end,
            spacing: 5,
            children: [
              badge,
              if (watching && result != null && !checking)
                Text(
                  '最近检查 ${healthTime(result.at)}',
                  style: small.copyWith(color: muted, fontSize: 11),
                ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 12,
                children: [
                  Expanded(child: identity),
                  if (!stacked)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 190),
                      child: details,
                    ),
                  toggle,
                ],
              ),
              if (stacked)
                Padding(
                  padding: const EdgeInsets.only(left: 36),
                  child: details,
                ),
              if (watching &&
                  !checking &&
                  result?.latency != null &&
                  result?.lastError != null)
                Padding(
                  padding: const EdgeInsets.only(left: 36),
                  child: toolHint(
                    '上次异常 · ${healthTime(result!.failedAt!)} · ${result.lastError}',
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
