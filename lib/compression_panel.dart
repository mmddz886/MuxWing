part of 'main.dart';

extension _CompressionPanel on _HomeState {
  bool get hasLegacy =>
      compression == null && profiles.any((p) => p.compact != null);
  bool get compressionOn =>
      compression?.enabled ??
      (profiles.isNotEmpty && profiles.every((p) => p.compact != null));
  CompactOptions get defaults => compression?.options ?? const CompactOptions();

  Future<void> saveCompression(
    CompressionPolicy value, {
    bool fromTray = false,
  }) async {
    try {
      final root = compressionRoot;
      if (root == null) throw '无法定位设置目录，请重新打开 MuxWing。';
      await call('checkWrite');
      if (fromTray &&
          jsonEncode(CompressionPolicy.load(root)) != jsonEncode(compression)) {
        throw '压缩设置已变化，请重新打开 MuxWing。';
      }
      value.save(root);
      update(() {
        compression = value;
        for (final e in status.entries) {
          if (e.key != official && e.value['pid'] is int) {
            pendingCompression[e.key] = e.value['pid'];
          }
        }
      });
      unawaited(syncTray());
      if (pendingCompression.isNotEmpty && !fromTray) {
        flash('已保存 · 运行中的 API 窗口重开后生效');
      }
    } catch (e) {
      update(() => error = message(e));
      await revealForTray();
    }
  }

  Future<void> compressionSettings() async {
    var on = compressionOn, resume = defaults.resume;
    var threshold = defaults.threshold;
    final selection = await showDialog<CompressionPolicy>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, change) {
          Widget toggle(String title, bool value, ValueChanged<bool> set) =>
              Row(
                children: [
                  Expanded(child: Text(title, style: label)),
                  compactSwitch(value, (v) => change(() => set(v))),
                ],
              );
          return AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.all(24),
            title: const Text('自动压缩上下文', style: heading),
            content: SizedBox(
              width: 380,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 14,
                children: [
                  toggle('所有 API 模型', on, (v) => on = v),
                  Text(
                    '适用于聚合订阅和独立 API 窗口，官方订阅除外。已打开的窗口需重开后生效。',
                    style: small.copyWith(color: muted, height: 1.45),
                  ),
                  if (hasLegacy)
                    Text(
                      '保存后会统一使用这里的设置。',
                      style: small.copyWith(color: Colors.orange),
                    ),
                  Row(
                    children: [
                      const Expanded(child: Text('压缩阈值', style: label)),
                      SizedBox(
                        width: 68,
                        child: TextFormField(
                          initialValue: threshold.toString(),
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(2),
                          ],
                          onChanged: (v) =>
                              change(() => threshold = int.tryParse(v) ?? 0),
                          style: label,
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(vertical: 8),
                          ),
                        ),
                      ),
                      gap,
                      const Text('次', style: small),
                    ],
                  ),
                  Text(
                    '每条聊天单独累计成功生成次数（2–95）。达到阈值后，下次请求前压缩，可能消耗额度。',
                    style: small.copyWith(
                      color: threshold < 2 || threshold > 95
                          ? Colors.orange
                          : muted,
                      height: 1.45,
                    ),
                  ),
                  toggle('任务中途压缩并自动续跑', resume, (v) => resume = v),
                  Text(
                    resume
                        ? '启用自动压缩后，长任务会根据摘要继续。涉及付款、发布或删除时建议关闭续跑，避免重复操作。'
                        : '等到新一轮对话开始前再压缩，不打断任务。',
                    style: small.copyWith(
                      color: resume ? Colors.orange : muted,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              button('取消', () => Navigator.pop(dialog)),
              button(
                '保存',
                threshold < 2 || threshold > 95
                    ? null
                    : () => Navigator.pop(
                        dialog,
                        CompressionPolicy(
                          on,
                          CompactOptions(threshold: threshold, resume: resume),
                        ),
                      ),
                primary: true,
              ),
            ],
          );
        },
      ),
    );
    if (mounted && selection != null) saveCompression(selection);
  }

  Widget compactSwitch(bool value, ValueChanged<bool>? onChanged) => SizedBox(
    width: 36,
    height: 22,
    child: FittedBox(
      child: CupertinoSwitch(
        value: value,
        activeTrackColor: blue,
        onChanged: onChanged,
      ),
    ),
  );

  Widget compressionCard() {
    final row =
        progress.where((r) => r.id == selectedProgress).firstOrNull ??
        progress.firstOrNull;
    final active = pendingCompression.isNotEmpty;
    final hint = active
        ? '设置已更改 · 运行中的 API 窗口重开后生效'
        : hasLegacy
        ? '沿用各配置的设置 · 点右侧设置可统一调整'
        : !compressionOn
        ? '所有 API 模型 · 官方订阅除外'
        : '等待 API 会话 · 官方订阅除外';
    // Keep the same space when a poll temporarily returns no session.
    const trackGap = 6.0, trackHeight = 3.0;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(label.fontSize!) * label.height!;
    final warning = row?.phase == 'error';
    final color = warning ? Colors.orange : green;
    String description(ProgressRow r) =>
        '${r.name} · …${r.id.substring((r.id.length - 6).clamp(0, r.id.length))}';
    final state = switch (row?.phase) {
      'compacting' => '正在压缩',
      'error' => '压缩异常',
      _ => '已压缩 ${row?.total ?? 0} 次',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 10),
      child: section([
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
          child: Column(
            children: [
              Row(
                children: [
                  SizedBox.square(
                    dimension: _iconSize,
                    child: Icon(
                      Icons.compress_rounded,
                      size: 17,
                      color: compressionOn ? accent : muted,
                    ),
                  ),
                  gap,
                  const Text('自动压缩', style: label),
                  if (active && row != null)
                    Flexible(
                      child: Text(
                        '  · 重开后生效',
                        maxLines: 1,
                        style: small.copyWith(color: Colors.orange),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  const Spacer(),
                  if (hasLegacy)
                    Text('沿用旧设置', style: small.copyWith(color: muted))
                  else if (compressionOn)
                    Text(
                      '${defaults.resume ? "自动续跑 · " : ""}阈值 ${defaults.threshold}',
                      style: small.copyWith(color: muted),
                    ),
                  IconButton(
                    tooltip: '压缩设置',
                    icon: const Icon(Icons.tune_rounded, size: 17),
                    color: muted,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 24,
                    ),
                    onPressed: compressionSettings,
                  ),
                  const SizedBox(width: 4),
                  Semantics(
                    label: '所有 API 自动压缩',
                    child: compactSwitch(
                      compressionOn,
                      (v) => saveCompression(CompressionPolicy(v, defaults)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SizedBox(
                height: lineHeight.ceilToDouble() + trackGap + trackHeight,
                child: row == null
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          hint,
                          style: small.copyWith(color: muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      )
                    : Column(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Expanded(
                                  child: progress.length < 2
                                      ? Text(
                                          row.name,
                                          style: small.copyWith(color: muted),
                                          overflow: TextOverflow.ellipsis,
                                        )
                                      : PopupMenuButton<String>(
                                          tooltip: '选择查看的 API 会话',
                                          onSelected: (v) => update(
                                            () => selectedProgress = v,
                                          ),
                                          itemBuilder: (_) => [
                                            const PopupMenuItem(
                                              value: '',
                                              child: Text(
                                                '跟随最近生成的会话',
                                                style: label,
                                              ),
                                            ),
                                            for (final r in progress)
                                              PopupMenuItem(
                                                value: r.id,
                                                child: Text(
                                                  '${description(r)}  ·  ${r.count}/${r.threshold}',
                                                  style: small,
                                                ),
                                              ),
                                          ],
                                          child: Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  description(row),
                                                  style: small.copyWith(
                                                    color: muted,
                                                  ),
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                              Icon(
                                                Icons.expand_more,
                                                size: 15,
                                                color: muted,
                                              ),
                                            ],
                                          ),
                                        ),
                                ),
                                gap,
                                Text(
                                  '${row.count} / ${row.threshold}',
                                  style: label,
                                ),
                                gap,
                                Text(
                                  state,
                                  style: small.copyWith(color: color),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: trackGap),
                          LinearProgressIndicator(
                            value: (row.count / row.threshold).clamp(0, 1),
                            minHeight: trackHeight,
                            color: color,
                            backgroundColor: fg.withValues(alpha: .07),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}
