part of 'main.dart';

enum _SettingsPage { profiles, compression, general, update, diagnostics }

const _settingsPages = {
  _SettingsPage.profiles: ('API 配置', Icons.dns_outlined),
  _SettingsPage.compression: ('自动压缩', Icons.compress_rounded),
  _SettingsPage.general: ('通用与外观', Icons.tune_rounded),
  _SettingsPage.update: ('当前版本', Icons.system_update_alt_rounded),
  _SettingsPage.diagnostics: ('诊断与日志', Icons.bug_report_outlined),
};

const _settingsGroups = {
  '服务管理': ['profiles', 'groups', 'health', 'speed', 'usage'],
  '聊天与数据': ['compression', 'copy', 'backup', 'batchDelete'],
  '应用': ['general', 'update', 'diagnostics'],
};

final _settingsDestinations = {
  for (final entry in _settingsPages.entries) entry.key.name: entry.value,
  for (final entry in _tools.entries)
    entry.key.name: (entry.value.$1, entry.value.$2),
};

extension _SettingsWorkspace on _HomeState {
  _SettingsPage? get selectedSettingsPage => switch (panel) {
    Panel.edit || Panel.models => _SettingsPage.profiles,
    Panel.settings => settingsPage,
    _ => null,
  };

  String get settingsLocation => selectedSettingsPage?.name ?? panel!.name;

  Future<void> selectSettingsPage(_SettingsPage next) async {
    if (!loaded || testing || busy.isNotEmpty) return;
    if (panel == Panel.settings && settingsPage == next && !closing) return;
    if (!await leave() || !mounted) return;
    reset();
    settingsPage = next;
    if (!await show(Panel.settings)) return;
    if (next == _SettingsPage.general) await readLogin();
  }

  Future<void> selectSettingsTool(Panel next) async {
    if (panel == next && !closing) return;
    await openTool(next);
  }

  void selectSettingsLocation(String location) {
    for (final page in _SettingsPage.values) {
      if (page.name == location) {
        unawaited(selectSettingsPage(page));
        return;
      }
    }
    for (final tool in _tools.keys) {
      if (tool.name == location) {
        unawaited(selectSettingsTool(tool));
        return;
      }
    }
  }

  Widget settingsWorkspace(double width) {
    final details = KeyedSubtree(
      key: ValueKey((panel, panel == Panel.settings ? settingsPage : null)),
      child: switch (panel!) {
        Panel.edit => editor(),
        Panel.models => modelsPanel(),
        Panel.groups => groupsPanel(),
        Panel.settings => settingsPanel(),
        Panel.health => healthPanel(),
        Panel.speed => speedPanel(),
        Panel.usage => usagePanel(),
        Panel.backup => backupPanel(),
        Panel.copy || Panel.batchDelete => historyPanel(),
      },
    );
    final narrow = width < 700;
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: narrow
          ? Column(
              children: [
                settingsCompactNavigation(),
                Expanded(child: details),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 220, child: settingsNavigation()),
                Expanded(child: details),
              ],
            ),
    );
  }

  Widget settingsCompactNavigation() => Container(
    height: 52,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: BoxDecoration(
      color: surface,
      border: Border(bottom: BorderSide(color: edge, width: .7)),
    ),
    child: Row(
      spacing: 12,
      children: [
        IconButton(
          tooltip: '返回主页',
          onPressed: returnHome,
          style: panelButtonStyle,
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
        ),
        Expanded(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey('settings-location'),
              value: settingsLocation,
              isExpanded: true,
              borderRadius: BorderRadius.circular(12),
              style: label.copyWith(color: fg),
              onChanged: testing
                  ? null
                  : (value) {
                      if (value != null) selectSettingsLocation(value);
                    },
              items: [
                for (final group in _settingsGroups.entries) ...[
                  DropdownMenuItem<String>(
                    enabled: false,
                    child: Text(group.key, style: small.copyWith(color: muted)),
                  ),
                  for (final id in group.value)
                    settingsDestination(
                      id,
                      _settingsDestinations[id]!.$1,
                      _settingsDestinations[id]!.$2,
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );

  DropdownMenuItem<String> settingsDestination(
    String id,
    String text,
    IconData icon,
  ) => DropdownMenuItem(
    value: id,
    child: Row(
      spacing: 9,
      children: [
        Icon(icon, size: 16, color: muted),
        Expanded(child: Text(text, overflow: TextOverflow.ellipsis)),
      ],
    ),
  );

  Widget settingsNavigation() => Container(
    key: const ValueKey('settings-navigation-pane'),
    decoration: BoxDecoration(
      color: Color.alphaBlend(fg.withValues(alpha: .025), surface),
      border: Border(right: BorderSide(color: edge, width: .7)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: edge, width: .7)),
          ),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: returnHome,
                icon: const Icon(Icons.arrow_back_rounded, size: 16),
                label: const Text('返回主页'),
                style: TextButton.styleFrom(
                  foregroundColor: muted,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  textStyle: small,
                ),
              ),
              const Spacer(),
              Text('设置', style: label.copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            key: const PageStorageKey('settings-navigation'),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final group in _settingsGroups.entries) ...[
                  settingsNavigationHeading(group.key),
                  for (final id in group.value)
                    if (_SettingsPage.values.any((page) => page.name == id))
                      settingsNavigationPage(
                        _SettingsPage.values.firstWhere(
                          (page) => page.name == id,
                        ),
                      )
                    else
                      settingsNavigationItem(
                        _settingsDestinations[id]!.$1,
                        _settingsDestinations[id]!.$2,
                        panel?.name == id,
                        () => selectSettingsLocation(id),
                        id: id,
                      ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget settingsNavigationHeading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 12, 10, 5),
    child: Text(text, style: small.copyWith(color: muted, fontSize: 11)),
  );

  Widget settingsNavigationPage(_SettingsPage page) {
    final (text, icon) = _settingsPages[page]!;
    return settingsNavigationItem(
      text,
      icon,
      selectedSettingsPage == page,
      () => selectSettingsPage(page),
      id: page.name,
      badge: page == _SettingsPage.update && hasUpdate,
      count: page == _SettingsPage.profiles ? displayProfiles.length : null,
    );
  }

  Widget settingsNavigationItem(
    String text,
    IconData icon,
    bool active,
    VoidCallback action, {
    required String id,
    bool badge = false,
    int? count,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Semantics(
      selected: active,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: Material(
        color: active
            ? accent.withValues(alpha: dark ? .18 : .09)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: ValueKey('settings-nav-$id'),
          onTap: testing ? null : action,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              spacing: 9,
              children: [
                Badge(
                  isLabelVisible: badge,
                  backgroundColor: accent,
                  child: Icon(icon, size: 16, color: active ? accent : muted),
                ),
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small.copyWith(
                      color: active ? accent : fg,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (count != null)
                  Text('$count', style: small.copyWith(color: muted)),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget settingsCategory(
    String title,
    List<Widget> children, {
    Widget? trailing,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      header(title, trailing: trailing),
      if (toolNote.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
          child: noticeLine(
            toolFailed ? Icons.info_outline : Icons.check_circle_outline,
            toolNote,
            color: toolFailed ? Colors.orange : green,
            dismiss: () => toolMessage(''),
          ),
        ),
      Expanded(
        child: CustomScrollView(
          key: const PageStorageKey(Panel.settings),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
              sliver: SliverList.separated(
                itemCount: children.length,
                separatorBuilder: (_, _) => const SizedBox(height: 14),
                itemBuilder: (_, i) => children[i],
              ),
            ),
          ],
        ),
      ),
    ],
  );
}
