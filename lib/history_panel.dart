part of 'main.dart';

extension _HistoryPanel on _HomeState {
  Future<void> history(bool clear, [Profile? p]) async {
    if (!loaded || !await leave()) return;
    reset();
    from = official;
    to = p?.id ?? profiles.firstOrNull?.id ?? '';
    selected = {if (p != null) p.id};
    await show(clear ? Panel.clear : Panel.copy);
  }

  Map<String, String> get targets => {for (final p in profiles) p.id: p.name};
  Map<String, String> get locations => {official: '官方订阅', ...targets};
  Future<void> copyChats() async {
    final source = {...locations, ...extras}[from];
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

  Future<void> clearChats() async {
    await perform('正在检查聊天记录…', () async {
      final summary = await call('preview', {'ids': selected.toList()});
      update(() => busy = '');
      if (!await confirm(
        '删除所有聊天记录？',
        '$summary\n\n所选窗口的普通和归档会话、历史输入及相关索引将从本机移出。官方订阅与命令行可能共用历史。保留账号、配置和项目文件。',
        '删除所有聊天记录',
        danger: true,
      )) {
        return;
      }
      update(() => busy = '正在清理聊天记录…');
      final String report = await call('clear');
      result(
        report,
        ok: report
            .split('\n')
            .every((s) => s.contains('已清理') || s.contains('恢复目录')),
      );
      update(() => selected.clear());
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
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Icon(icon, size: 17, color: warn ? Colors.orange : muted),
        Expanded(
          child: Text(
            text,
            style: small.copyWith(
              color: warn ? Colors.orange : muted,
              height: 1.55,
            ),
          ),
        ),
      ],
    ),
  );
  Widget historyPanel() {
    final clear = panel == Panel.clear;
    final running = selected.any(occupied);
    final all = selected.length == locations.length;
    return Column(
      children: [
        header(clear ? '删除所有聊天记录' : '导入聊天'),
        Expanded(
          child: ListView(
            controller: scroll,
            padding: inset,
            children: [
              if (clear) ...[
                Row(
                  children: [
                    const Text('选择窗口', style: label),
                    const Spacer(),
                    button(all ? '取消全选' : '全选', () {
                      selected = all ? {} : locations.keys.toSet();
                      changed();
                    }, link: true),
                  ],
                ),
                const SizedBox(height: 8),
                section([
                  for (final e in locations.entries) ...[
                    if (e.key != official)
                      Divider(height: 1, indent: 12, color: edge),
                    InkWell(
                      onTap: () {
                        if (!selected.remove(e.key)) selected.add(e.key);
                        changed();
                      },
                      child: SizedBox(
                        height: 44,
                        child: Row(
                          children: [
                            Checkbox(
                              value: selected.contains(e.key),
                              onChanged: (v) {
                                if (v == true) {
                                  selected.add(e.key);
                                } else {
                                  selected.remove(e.key);
                                }
                                changed();
                              },
                            ),
                            Expanded(
                              child: Text(
                                e.value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: label,
                              ),
                            ),
                            Text(
                              occupied(e.key) ? '运行中' : '已退出',
                              style: small.copyWith(color: muted),
                            ),
                            gap,
                          ],
                        ),
                      ),
                    ),
                  ],
                ]),
                if (running)
                  hint(
                    Icons.error_outline,
                    '请先完全退出所选的客户端。切换器不会替你关闭窗口。',
                    warn: true,
                  ),
                space,
                Divider(height: 1, color: edge),
                hint(
                  Icons.inventory_2_outlined,
                  '删除所选窗口的本地会话、归档和历史输入。下一步会先统计数量，再由你确认。',
                ),
                hint(
                  Icons.delete_outline,
                  Platform.isMacOS
                      ? '聊天文件和索引副本移到 Mac 废纸篓。云端、其他窗口及已导出的副本不受影响。'
                      : '聊天文件和索引副本会移到本地恢复目录。云端和其他窗口不受影响。',
                ),
                hint(Icons.lock_outline, '保留账号、密钥、站点配置和项目文件。'),
              ] else if (profiles.isEmpty) ...[
                const Text('先添加一条 API 配置，再把聊天导入它的独立窗口。', style: label),
                space,
                Align(
                  alignment: Alignment.centerLeft,
                  child: button('新增配置', () => edit(), primary: true),
                ),
              ] else ...[
                picker(
                  '聊天来源',
                  {
                    official: '官方订阅',
                    ...Map<String, String>.from(extras),
                    ...targets,
                  }..remove(to),
                  from,
                  (s) => from = s,
                ),
                space,
                picker('导入到', targets, to, (s) {
                  to = s;
                  if (from == to) from = official;
                }),
                space,
                Divider(height: 1, color: edge),
                hint(Icons.copy_outlined, '只复制未归档的本地聊天。已有会话会跳过，原始记录保持不变。'),
                hint(Icons.sync, '导入后不会双向同步。项目分组、标题和置顶可能需要重新设置。'),
                hint(
                  Icons.back_hand_outlined,
                  '导入时不会联网。使用新 API 续聊时，服务商可能收到历史消息、代码和工具结果。',
                ),
              ],
              feedback(),
            ],
          ),
        ),
        bar([
          if (clear)
            Text(
              '已选 ${selected.length} 个窗口',
              style: small.copyWith(color: muted),
            ),
          const Spacer(),
          button(clear ? '关闭' : '取消', close),
          if (clear)
            button(
              '检查并确认…',
              running || selected.isEmpty ? null : clearChats,
              primary: true,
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
