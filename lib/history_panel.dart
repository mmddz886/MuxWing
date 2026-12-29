part of 'main.dart';

extension _HistoryPanel on _HomeState {
  Future<void> history(bool batch) async {
    if (!loaded || !await leave()) return;
    reset();
    from = official;
    to = profiles.firstOrNull?.id ?? '';
    selected = {};
    await show(batch ? Panel.batchDelete : Panel.copy);
  }

  Map<String, String> get targets => {
    for (final p in profiles)
      if (uuidPattern.hasMatch(p.id)) p.id: p.name,
  };
  Map<String, String> get sources => {official: '官方订阅', ...extras, ...targets};

  Widget removalOption(bool checked, VoidCallback toggle) => MergeSemantics(
    child: InkWell(
      onTap: toggle,
      canRequestFocus: false,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          spacing: 8,
          children: [
            _selectionBox(checked, toggle),
            Expanded(
              child: Text(
                '同时删除聊天记录',
                style: label.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<Json?> confirmRemoval(List<Profile> items) {
    final single = items.length == 1;
    final ids = [for (final p in items) p.id];
    Future<({String? token, String detail})> previewChats() async {
      try {
        final data = await call('previewDelete', {
          if (single) 'id': ids.single else 'ids': ids,
        });
        if (data case {
          'token': String token,
          'count': int count,
        } when token.isNotEmpty && count >= 0) {
          final warning = data['xingchi'] == true ? '\n星驰桌面版也使用这些记录。' : '';
          return (
            token: token,
            detail: '将清理 $count 条本地会话（含归档）、历史输入和索引。$warning',
          );
        }
        throw '无法核对聊天记录，请重新勾选。';
      } catch (e) {
        return (token: null, detail: message(e));
      }
    }

    Future<({String? token, String detail})>? check;
    return showDialog<Json>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: dark ? .46 : .32),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refreshDialog) => FutureBuilder(
          future: check,
          builder: (ctx, snapshot) {
            final checked = check != null;
            final plan = snapshot.connectionState == ConnectionState.done
                ? snapshot.data
                : null;
            final detail = checked
                ? plan?.detail ?? '正在检查聊天记录…'
                : '聊天记录会保留在本机。\n重新添加同名配置时，可能无法直接恢复。';
            return AlertDialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 16,
              ),
              scrollable: true,
              titlePadding: const EdgeInsets.fromLTRB(24, 21, 24, 0),
              contentPadding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
              actionsPadding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
              title: Text(
                single
                    ? '删除「${items.single.name}」配置？'
                    : '删除 ${items.length} 个 API 配置？',
              ),
              content: SizedBox(
                width: 344,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!single) ...[
                      Text(
                        items.map((p) => '「${p.name}」').join('、'),
                        style: label.copyWith(height: 1.5),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Text(
                      single ? '此配置和对应的本地密钥将被删除。' : '以上配置和对应的本地密钥将被删除。',
                      style: TextStyle(color: fg.withValues(alpha: .72)),
                    ),
                    const SizedBox(height: 15),
                    Divider(height: 1, thickness: .7, color: edge),
                    const SizedBox(height: 9),
                    removalOption(
                      checked,
                      () => refreshDialog(() {
                        check = checked ? null : previewChats();
                      }),
                    ),
                    Container(
                      padding: const EdgeInsets.only(left: 26),
                      constraints: const BoxConstraints(minHeight: 36),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          detail,
                          style: small.copyWith(
                            height: 1.5,
                            color: plan != null && plan.token == null
                                ? theme.colorScheme.error
                                : fg.withValues(alpha: .64),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                button('取消', () => Navigator.pop(ctx)),
                button(
                  checked ? '删除配置和聊天记录' : '删除配置',
                  checked && plan?.token == null
                      ? null
                      : () => Navigator.pop(ctx, <String, dynamic>{
                          if (checked) 'chatToken': plan!.token,
                        }),
                  primary: true,
                  danger: true,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> copyChats() async {
    final source = sources[from];
    if (!await confirm(
      '导入聊天到「${targets[to]}」？',
      '将复制「$source」中未归档的会话。请先退出目标客户端，确认你信任目标 API 服务商。',
      '开始导入',
    )) {
      return;
    }
    await perform('正在导入聊天…', () async {
      result(await call('import', {'id': to, 'from': from}), ok: true);
    }, inline: true);
  }

  String? removalBlock(String id) {
    if (hub?.uses(id) == true) return '聚合订阅使用中';
    if (occupied(id) || status.values.any((s) => s['active'] == id)) {
      return '使用中';
    }
    return null;
  }

  Future<void> removeProfiles(List<Profile> items) async {
    final ids = {for (final p in items) p.id};
    if (items.isEmpty ||
        ids.length != items.length ||
        !ids.every(targets.containsKey)) {
      return;
    }
    final batch = panel == Panel.batchDelete;
    if (items.any((p) => removalBlock(p.id) != null)) {
      flash('请先关闭使用所选配置的窗口。');
      return;
    }
    final request = await confirmRemoval(items);
    if (!mounted || request == null) return;
    await perform('正在删除配置…', () async {
      await refresh();
      for (final p in items) {
        if (removalBlock(p.id) != null) throw '请先关闭使用「${p.name}」的窗口。';
      }
      final errors = <String>[];
      final backups = <String>[];
      final deleted = <String>{};
      for (final p in items) {
        try {
          final String? backup = await call('delete', {'id': p.id, ...request});
          deleted.add(p.id);
          if (backup != null) backups.add(backup);
        } catch (e) {
          errors.add('${p.name} · ${message(e)}');
        }
      }
      if (!mounted) return;
      await load();
      if (!mounted) return;
      for (final p in items) {
        if (deleted.contains(p.id) || find(p.id) == null) {
          modelCache?.discard(p);
          modelCounts.remove(p.id);
          previewModels.remove(p.id);
          selected.remove(p.id);
        }
      }
      final name = items.length == 1
          ? '「${items.single.name}」'
          : '${items.length} 个配置';
      final summary = request.containsKey('chatToken')
          ? '已删除$name及其本地聊天记录'
          : '已删除$name，聊天记录已保留';
      if (errors.isNotEmpty) {
        final report = [
          if (batch) '已删除 ${deleted.length} 个配置，${errors.length} 项出现问题',
          ...errors,
          for (final path in backups) '恢复目录 $path',
        ].join('\n');
        if (!batch && find(items.single.id) == null) {
          await close();
          update(() => error = report);
        } else {
          result(report);
        }
        return;
      }
      query.clear();
      await close();
      flash(backups.isEmpty ? summary : '$summary · 恢复目录 ${backups.join("、")}');
    }, inline: true);
  }

  Widget picker(
    String labelText,
    Map<String, String> items,
    String value,
    ValueChanged<String> change,
  ) => field(
    labelText,
    DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: value,
        isExpanded: true,
        isDense: true,
        style: label.copyWith(color: fg),
        icon: Icon(Icons.unfold_more, size: 16, color: muted),
        items: [
          for (final e in items.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (s) {
          if (s != null) {
            change(s);
            changed();
          }
        },
      ),
    ),
  );
  Widget hint(IconData icon, String text, {bool warn = false}) => Padding(
    padding: const EdgeInsets.only(top: 15),
    child: noticeLine(icon, text, color: warn ? Colors.orange : muted),
  );

  Widget _profileSelection(Profile p) {
    final id = p.id;
    final block = removalBlock(id);
    final enabled = block == null || selected.contains(id);
    void toggle() {
      if (!selected.remove(id)) selected.add(id);
      changed();
    }

    return MergeSemantics(
      child: InkWell(
        onTap: enabled ? toggle : null,
        canRequestFocus: false,
        child: SizedBox(
          height: _rowHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              spacing: 10,
              children: [
                _selectionBox(selected.contains(id), enabled ? toggle : null),
                Expanded(
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: enabled ? label : label.copyWith(color: muted),
                  ),
                ),
                Text(block ?? '已退出', style: small.copyWith(color: muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget historyPanel() {
    final batch = panel == Panel.batchDelete;
    final api = targets;
    final items = displayProfiles.where((p) => api.containsKey(p.id)).toList();
    final available = {
      for (final p in items)
        if (removalBlock(p.id) == null) p.id,
    };
    final blocked = !available.containsAll(selected);
    final all = available.isNotEmpty && selected.containsAll(available);
    return Column(
      children: [
        header(batch ? '批量删除' : '导入聊天'),
        Expanded(
          child: ListView(
            controller: scroll,
            padding: batch ? inset.copyWith(top: 12) : inset,
            children: [
              if (batch && items.isEmpty)
                const Text('暂无可删除的 API 配置。', style: label)
              else if (batch) ...[
                Row(
                  children: [
                    const Text('选择 API 配置', style: label),
                    const Spacer(),
                    button(
                      all ? '取消全选' : '全选',
                      available.isEmpty
                          ? null
                          : () {
                              selected = all ? {} : available;
                              changed();
                            },
                      link: true,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                section([
                  for (final p in items) ...[
                    if (p != items.first)
                      Divider(height: 1, indent: 40, color: edge),
                    _profileSelection(p),
                  ],
                ]),
                if (available.length != items.length)
                  hint(
                    Icons.info_outline,
                    '请先关闭使用中的窗口，再选择对应配置。',
                    warn: blocked,
                  ),
                space,
                Divider(height: 1, color: edge),
                hint(
                  Icons.delete_outline_rounded,
                  '将删除所选 API 配置和本地密钥。\n聊天记录默认保留，可在确认时勾选删除。',
                ),
                hint(Icons.lock_outline_rounded, '官方订阅和聚合订阅不受影响。'),
              ] else if (profiles.isEmpty) ...[
                const Text('先添加一条 API 配置，再把聊天导入它的独立窗口。', style: label),
                space,
                Align(
                  alignment: Alignment.centerLeft,
                  child: button('新增配置', () => edit(), primary: true),
                ),
              ] else ...[
                picker('聊天来源', sources..remove(to), from, (s) => from = s),
                space,
                picker('导入到', api, to, (s) {
                  to = s;
                  if (from == to) from = official;
                }),
                space,
                Divider(height: 1, color: edge),
                hint(Icons.copy_outlined, '只复制未归档的本地聊天。已有会话会跳过，原始记录保持不变。'),
                hint(Icons.sync, '导入后不会双向同步。项目分组、标题和置顶可能需要重新设置。'),
                hint(
                  Icons.privacy_tip_outlined,
                  '导入时不会联网。使用新 API 续聊时，服务商可能收到历史消息、代码和工具结果。',
                ),
              ],
              feedback(),
            ],
          ),
        ),
        bar([
          if (batch)
            Text(
              '已选 ${selected.length} 个配置',
              style: small.copyWith(color: muted),
            ),
          const Spacer(),
          button(batch ? '关闭' : '取消', close),
          if (batch)
            button(
              '删除所选…',
              blocked || selected.isEmpty
                  ? null
                  : () => removeProfiles(
                      items.where((p) => selected.contains(p.id)).toList(),
                    ),
              primary: true,
              danger: true,
            )
          else
            button(
              '开始导入',
              profiles.isEmpty || occupied(to) ? null : copyChats,
              primary: true,
            ),
        ], bottom: true),
      ],
    );
  }
}
