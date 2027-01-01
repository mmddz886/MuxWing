part of 'main.dart';

typedef _AggregatedModel = ({Profile profile, String id, String providerName});

extension _HomeWorkspace on _HomeState {
  List<_AggregatedModel> get aggregateModels {
    final current = hub;
    if (current != null && info(sharedWindow)['pid'] != null) {
      return [
        for (final entry in current.bridges.entries)
          for (final id
              in (current.routes[entry.key]?['ids'] as List? ?? [])
                  .whereType<String>())
            (
              profile: entry.value.profile,
              id: id,
              providerName:
                  current.routes[entry.key]?['name'] as String? ??
                  entry.value.profile.name,
            ),
      ];
    }
    return [
      for (final p in displayProfiles)
        if (p.hasKey)
          for (final id
              in preview
                  ? previewModels[p.id]?.selected.toList() ?? const <String>[]
                  : modelCache?.backupSelection(p) ?? const <String>[])
            (profile: p, id: id, providerName: p.name),
    ];
  }

  Widget homeWorkspace(double width) {
    if (width < 760) {
      return Column(
        children: [
          Container(
            key: const ValueKey('home-location'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: surface,
            child: Row(
              children: [
                Expanded(
                  child: segmentedChoices<bool>(
                    const {false: '启动入口', true: '聚合模型'},
                    homeModelsOnly,
                    (next) => update(() => homeModelsOnly = next),
                  ),
                ),
                if (homeModelsOnly)
                  desktopAction('设置', Icons.settings_outlined, () {
                    settingsPage = _SettingsPage.general;
                    openTool(Panel.settings);
                  }),
              ],
            ),
          ),
          Expanded(
            child: homeModelsOnly ? aggregateModelsPanel() : list(width),
          ),
        ],
      );
    }
    final launcherWidth = (width * 516 / 913).clamp(380.0, 560.0);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          key: const ValueKey('home-launcher-pane'),
          width: launcherWidth,
          child: list(launcherWidth),
        ),
        Expanded(child: aggregateModelsPanel()),
      ],
    );
  }

  Widget aggregateModelsPanel() {
    final items = aggregateModels;
    final live = hub != null && info(sharedWindow)['pid'] != null;
    return Container(
      key: const ValueKey('aggregate-models-pane'),
      decoration: BoxDecoration(
        color: surface,
        border: Border(left: BorderSide(color: edge, width: .7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bar([
            const Text('聚合模型', style: heading),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: .055),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${items.length}',
                style: small.copyWith(color: muted),
              ),
            ),
            const Spacer(),
            toolAction(
              '刷新聚合模型',
              Icons.refresh_rounded,
              loaded && !refreshing ? () => load() : null,
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 13, 24, 6),
            child: Text(
              live ? '运行中的聚合窗口已加载的三方模型' : '已勾选的三方模型，下次打开聚合时加载',
              style: small.copyWith(color: muted, fontSize: 11),
            ),
          ),
          if (items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 9, 24, 8),
              child: Row(
                children: [
                  Text('模型', style: small.copyWith(color: muted, fontSize: 11)),
                  const Spacer(),
                  Text(
                    '服务商',
                    style: small.copyWith(color: muted, fontSize: 11),
                  ),
                ],
              ),
            ),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 12,
                        children: [
                          Icon(Icons.layers_outlined, size: 32, color: muted),
                          const Text('还没有聚合模型', style: label),
                          Text(
                            '在 API 配置中勾选模型后，这里会同步显示。',
                            style: small.copyWith(color: muted),
                            textAlign: TextAlign.center,
                          ),
                          button(
                            '选择模型',
                            loaded
                                ? () =>
                                      selectSettingsPage(_SettingsPage.profiles)
                                : null,
                            primary: true,
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    key: const PageStorageKey('aggregate-models'),
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => Divider(height: 1, color: edge),
                    itemBuilder: (_, index) {
                      final item = items[index];
                      return Tooltip(
                        message: '管理 ${item.id} · ${item.providerName}',
                        child: InkWell(
                          key: ValueKey((item.profile.id, item.id)),
                          onTap: loaded
                              ? () {
                                  settingsPage = _SettingsPage.profiles;
                                  showModels(item.profile);
                                }
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            child: Row(
                              spacing: 10,
                              children: [
                                SizedBox.square(
                                  dimension: 24,
                                  child: FittedBox(child: avatar(item.profile)),
                                ),
                                Expanded(
                                  child: Text(
                                    item.id,
                                    style: label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 100,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: fg.withValues(alpha: .045),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      item.providerName,
                                      style: small.copyWith(
                                        color: muted,
                                        fontSize: 11,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          bar([
            Expanded(
              child: Text(
                live ? '修改模型选择后，重开聚合窗口生效' : '同名模型按服务商分别显示',
                style: small.copyWith(color: muted, fontSize: 11),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            button(
              '管理模型',
              loaded ? () => selectSettingsPage(_SettingsPage.profiles) : null,
              link: true,
            ),
          ], bottom: true),
        ],
      ),
    );
  }
}
