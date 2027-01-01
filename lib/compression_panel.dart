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
  }) => queueCompression(() => value, fromTray: fromTray);

  Future<void> queueCompression(
    CompressionPolicy Function() next, {
    bool fromTray = false,
    VoidCallback? onSaved,
  }) => compressionSave = compressionSave.then((_) async {
    if (!mounted) return;
    await writeCompression(next(), fromTray: fromTray, onSaved: onSaved);
  });

  Future<void> writeCompression(
    CompressionPolicy value, {
    bool fromTray = false,
    VoidCallback? onSaved,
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
        onSaved?.call();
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
    } catch (e, stack) {
      recordFailure('compression.save', e, stack);
      update(() => error = message(e));
      if (panel == Panel.settings) toolMessage(message(e), failed: true);
      await revealForTray();
    }
  }

  Future<void> saveCompressionOptions({
    CompactMode? mode,
    int? threshold,
    int? percent,
    bool? midTask,
  }) => queueCompression(() {
    final options = defaults;
    final allowMidTask = midTask ?? options.midTaskEnabled;
    return CompressionPolicy(
      compressionOn,
      CompactOptions(
        mode: mode ?? options.mode,
        threshold: threshold ?? options.threshold,
        percent: percent ?? options.percent,
        midTask: allowMidTask,
        resume: allowMidTask,
        overlay: options.overlay,
      ),
    );
  });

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

  String get compressionPreset {
    final o = defaults;
    if (hasLegacy ||
        compressionCustom ||
        o.mode != CompactMode.adaptive ||
        o.percent != 80 ||
        o.threshold != 90 ||
        o.resume != o.midTaskEnabled) {
      return 'custom';
    }
    return o.midTaskEnabled ? 'long' : 'daily';
  }

  Future<void> applyCompressionPreset(bool midTask) {
    FocusManager.instance.primaryFocus?.unfocus();
    final inputRevision = compressionInputRevision;
    final selectionRevision = ++compressionSelectionRevision;
    return queueCompression(
      () => CompressionPolicy(
        compressionOn,
        CompactOptions(
          midTask: midTask,
          resume: midTask,
          overlay: defaults.overlay,
        ),
      ),
      onSaved: () {
        if (selectionRevision == compressionSelectionRevision) {
          compressionCustom = false;
        }
        // A later edit stays visible while its queued save finishes.
        if (inputRevision == compressionInputRevision) {
          compressionFieldsRevision++;
        }
      },
    );
  }

  Widget compressionPresetChoice(String id, String title, String description) {
    final selected = compressionPreset == id;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? accent.withValues(alpha: dark ? .14 : .06)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? accent : edge,
            width: selected ? 1.2 : .7,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('compression-preset-$id'),
          onTap: () {
            if (id == 'custom') {
              update(() {
                compressionSelectionRevision++;
                compressionCustom = true;
                compressionDetails = true;
              });
            } else {
              unawaited(applyCompressionPreset(id == 'long'));
            }
          },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 5,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: label.copyWith(
                          color: selected ? accent : fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.circle_outlined,
                      size: 16,
                      color: selected ? accent : muted.withValues(alpha: .5),
                    ),
                  ],
                ),
                Text(
                  description,
                  style: small.copyWith(color: muted, height: 1.4),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget compressionRules() {
    final o = defaults;
    final trigger = switch (o.mode) {
      CompactMode.adaptive => '上下文 ${o.percent}% · 缺少用量时 ${o.threshold} 次保底',
      CompactMode.context => '上下文 ${o.percent}%',
      CompactMode.count => '成功生成 ${o.threshold} 次',
      CompactMode.hybrid => '${o.threshold} 次或上下文 ${o.percent}%，任一达标',
    };
    final timing = !o.midTaskEnabled
        ? '达到阈值后，在下次发送前压缩，任务中途不打断。'
        : o.resume
        ? '执行中达到阈值时压缩上下文，成功后自动继续未完成的工作。'
        : '允许中途压缩，成功后等待你手动继续。';
    return section([
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            toolTitle('使用方案'),
            Text(
              '日常使用在下次发送前整理上下文；长任务在执行中自动压缩并继续。',
              style: small.copyWith(color: muted, height: 1.5),
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final choices = [
                  compressionPresetChoice('daily', '日常使用', '默认推荐 · 下次发送前压缩'),
                  compressionPresetChoice('long', '长任务', '中途自动压缩 · 成功后继续'),
                  compressionPresetChoice('custom', '自定义', '保留当前值，按需调整规则'),
                ];
                if (constraints.maxWidth < 520 ||
                    MediaQuery.textScalerOf(context).scale(13) > 16) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: choices,
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    for (final choice in choices) Expanded(child: choice),
                  ],
                );
              },
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: .035),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    hasLegacy ? '各 API 沿用原有压缩规则' : trigger,
                    style: small.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    hasLegacy ? '触发条件与续跑行为保持不变，可在会话进度中查看。' : timing,
                    style: small.copyWith(color: muted, height: 1.5),
                  ),
                  if (!compressionOn && !hasLegacy)
                    Text(
                      '开启上方自动压缩后，将按所选规则运行。',
                      style: small.copyWith(color: muted, height: 1.5),
                    ),
                ],
              ),
            ),
            if (hasLegacy)
              Text(
                '当前沿用各 API 配置的旧规则。选择方案或修改详细规则后，将统一设置。',
                style: small.copyWith(color: muted, height: 1.5),
              ),
          ],
        ),
      ),
      Divider(height: 1, color: edge),
      Semantics(
        expanded: compressionDetails,
        child: InkWell(
          key: const ValueKey('compression-details-toggle'),
          onTap: () => update(() => compressionDetails = !compressionDetails),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              spacing: 9,
              children: [
                Icon(Icons.tune_rounded, size: 16, color: muted),
                const Expanded(child: Text('调整详细规则', style: label)),
                Icon(
                  compressionDetails
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 19,
                  color: muted,
                ),
              ],
            ),
          ),
        ),
      ),
      if (compressionDetails) ...[
        Divider(height: 1, color: edge),
        compressionDetailedRules(),
      ],
    ]);
  }

  Widget compressionDetailedRules() {
    final options = defaults;
    Widget note(String text) =>
        Text(text, style: small.copyWith(color: muted, height: 1.5));
    Widget divider() => Divider(height: 1, color: edge, indent: 14);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text('触发条件', style: label),
              DropdownButtonHideUnderline(
                child: DropdownButton<CompactMode>(
                  key: const ValueKey('compression-mode'),
                  isExpanded: true,
                  isDense: true,
                  style: label.copyWith(color: fg),
                  borderRadius: BorderRadius.circular(10),
                  value: options.mode,
                  items: const [
                    DropdownMenuItem(
                      value: CompactMode.adaptive,
                      child: Text(
                        '上下文优先 · 次数保底（推荐）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: CompactMode.count,
                      child: Text(
                        '按成功生成次数',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: CompactMode.context,
                      child: Text(
                        '按上下文占用',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: CompactMode.hybrid,
                      child: Text(
                        '混合 · 任一阈值达到即触发',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) saveCompressionOptions(mode: v);
                  },
                ),
              ),
              if (options.mode != CompactMode.count) ...[
                _CompressionPercentSlider(
                  key: const ValueKey('compression-percent'),
                  value: options.percent,
                  color: accent,
                  onChanged: (v) => saveCompressionOptions(percent: v),
                ),
                note(
                  options.mode == CompactMode.adaptive
                      ? '有有效用量时仅按占用判断，避免因次数多而提前压缩；缺少用量时按次数保底。'
                      : options.mode == CompactMode.context
                      ? '按最近用量估算。缺少有效数据时不触发。'
                      : '次数或占用任一达标即触发，缺少用量时按次数判断。',
                ),
              ],
              if (options.mode != CompactMode.context) ...[
                Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        options.mode == CompactMode.adaptive
                            ? '保底生成次数'
                            : '压缩阈值',
                        style: label,
                      ),
                    ),
                    SizedBox(
                      width: 68,
                      child: KeyedSubtree(
                        key: ValueKey(compressionFieldsRevision),
                        child: TextFormField(
                          key: const ValueKey('compression-threshold'),
                          initialValue: options.threshold.toString(),
                          textAlign: TextAlign.center,
                          textAlignVertical: TextAlignVertical.center,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(2),
                          ],
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          validator: (v) {
                            final value = int.tryParse(v ?? '') ?? 0;
                            return value < 2 || value > 95 ? '2–95 次' : null;
                          },
                          onChanged: (v) {
                            compressionInputRevision++;
                            final value = int.tryParse(v);
                            if (value != null && value >= 2 && value <= 95) {
                              saveCompressionOptions(threshold: value);
                            }
                          },
                          style: label,
                          decoration: InputDecoration(
                            isDense: true,
                            filled: true,
                            fillColor: surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(color: edge),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(color: edge, width: .7),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 9,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Text(
                      '次',
                      style: small.copyWith(color: muted, height: 18 / 12),
                    ),
                  ],
                ),
                note(
                  options.mode == CompactMode.adaptive
                      ? '范围 2–95 次，仅在缺少有效上下文用量时使用。每条聊天单独累计，一条消息可能生成多次。'
                      : '范围 2–95 次，每条聊天单独累计，一条消息可能生成多次。服务商的轮数计算可能不同。',
                ),
              ],
              if (options.mode == CompactMode.hybrid ||
                  options.mode == CompactMode.count)
                note('成功生成次数不等于服务商轮数。仅在确认服务商限制、且压缩能重置轮数后，按实际情况调整次数。'),
            ],
          ),
        ),
        divider(),
        preference(
          '允许任务中途压缩',
          compactSwitch(
            options.midTaskEnabled,
            (v) => saveCompressionOptions(midTask: v),
          ),
          actionWithTitle: true,
          hint: options.midTaskEnabled
              ? '执行中达到阈值时整理上下文，压缩成功后自动继续，无需发送“继续”。'
              : '仅在下一次发送前检查阈值，长任务仍可能触及服务商的轮数上限。',
        ),
      ],
    );
  }

  Widget compressionCard() {
    final row =
        progress.where((r) => r.id == selectedProgress).firstOrNull ??
        progress.firstOrNull;
    final active = pendingCompression.isNotEmpty;
    final hint = active
        ? '当前窗口仍使用启动时的设置'
        : hasLegacy
        ? '沿用各配置的设置 · 在上方使用方案中统一调整'
        : !compressionOn
        ? '启用后，在这里查看各会话的压缩进度'
        : compressionHint;
    final overviewStyle = small.copyWith(height: 18 / 12);
    // Keep the same space when a poll temporarily returns no session.
    const trackGap = 6.0, trackHeight = 3.0;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(label.fontSize!) * label.height!;
    final warning = const {
      'error',
      'unavailable',
      'uncertain',
      'limit',
    }.contains(row?.phase);
    String usage(ProgressRow r) =>
        r.window == null ? '未知' : '${(100 * r.used! / r.window!).floor()}%';
    String metric(ProgressRow r, {String sep = ' / '}) {
      final count = '${r.count}$sep${r.threshold}';
      final context = '${usage(r)}$sep${r.percent}%';
      return switch (r.mode) {
        'context' => context,
        'adaptive' => r.window == null ? count : context,
        'hybrid' => '$count · $context',
        _ => count,
      };
    }

    double fraction(ProgressRow r) {
      final count =
          r.mode == 'context' || r.mode == 'adaptive' && r.window != null
          ? 0.0
          : r.count / r.threshold;
      final context = r.mode == 'count' || r.window == null
          ? 0.0
          : 100 * r.used! / r.window! / r.percent;
      return (count > context ? count : context).clamp(0, 1);
    }

    String details(ProgressRow r) => [
      if (r.title != null) r.title!,
      r.name,
      '成功生成 ${r.count} 次 · 上下文 ${usage(r)}',
      if (r.window != null) '${r.used} / ${r.window} tokens',
      r.basisText,
      r.executionText,
      r.compactionText,
      if (r.phase == 'uncertain') '响应编号为空或重复，本次未计入生成次数。',
      if (r.phase == 'unavailable') '会话未启用计数事件。',
      if (r.phase == 'error')
        '${r.reason ?? "压缩失败"}，自动压缩已暂停。请确认发送结果，手动压缩成功后恢复。',
      if (r.phase == 'limit') '上游拒绝了当前请求。请手动压缩后继续，原任务不会自动重发。',
    ].join('\n');
    final color = warning
        ? (dark ? const Color(0xffffbc66) : const Color(0xffb56a14))
        : row?.phase == 'restoring'
        ? muted
        : accent;
    final policyText = row != null
        ? switch (row.mode) {
            'adaptive' => '上下文优先 · 次数保底',
            'context' => '上下文 ${row.percent}%',
            'hybrid' => '混合 ${row.threshold} 次 / ${row.percent}%',
            _ => '生成 ${row.threshold} 次',
          }
        : hasLegacy
        ? '沿用旧设置'
        : !compressionOn
        ? '已关闭'
        : switch (defaults.mode) {
            CompactMode.adaptive => '上下文优先 · 次数保底',
            CompactMode.count =>
              '${defaults.midTaskEnabled && defaults.resume ? "自动续跑 · " : ""}阈值 ${defaults.threshold}',
            CompactMode.context => '上下文 ${defaults.percent}%',
            CompactMode.hybrid =>
              '混合 ${defaults.threshold} 次 / ${defaults.percent}%',
          };
    String shortID(ProgressRow r) =>
        '…${r.id.substring((r.id.length - 6).clamp(0, r.id.length))}';
    String description(ProgressRow r) => r.title ?? '未命名会话 · ${shortID(r)}';
    String identity(ProgressRow r) =>
        '${description(r)}\n${r.name} · ${shortID(r)}';
    final state = switch (row?.phase) {
      'compacting' => '正在压缩',
      'error' => '已暂停',
      'limit' => '轮数已达上限',
      'restoring' => '恢复计数中',
      'unavailable' => '计数不可用',
      'uncertain' => '计数异常',
      'idle' when row != null && row.count == 0 && row.total == 0 => '等待首次生成',
      'paused' => '等待继续',
      _ => '已压缩 ${row?.total ?? 0} 次',
    };
    return section([
      Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                SizedBox.square(
                  dimension: _iconSize,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: (compressionOn ? accent : muted).withValues(
                        alpha: .09,
                      ),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Icon(
                      Icons.compress_rounded,
                      size: 15,
                      color: compressionOn ? accent : muted,
                    ),
                  ),
                ),
                gap,
                const Text('会话进度', style: label),
                if (active && row != null)
                  Flexible(
                    child: Text(
                      '  · 重开后生效',
                      maxLines: 1,
                      style: small.copyWith(color: Colors.orange),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: fg.withValues(alpha: .035),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        policyText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small.copyWith(fontSize: 11, color: muted),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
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
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              children: [
                                Expanded(
                                  child: progress.length < 2
                                      ? Tooltip(
                                          message: identity(row),
                                          child: Text(
                                            description(row),
                                            maxLines: 1,
                                            style: overviewStyle.copyWith(
                                              color: fg,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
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
                                                child: Tooltip(
                                                  message: identity(r),
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        description(r),
                                                        style: label,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      ),
                                                      const SizedBox(height: 3),
                                                      Text(
                                                        '${r.name} · ${shortID(r)} · ${metric(r, sep: '/')}',
                                                        style: small.copyWith(
                                                          color: muted,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                          ],
                                          child: Tooltip(
                                            message: identity(row),
                                            child: Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    description(row),
                                                    maxLines: 1,
                                                    style: overviewStyle
                                                        .copyWith(color: muted),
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
                                ),
                                gap,
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth * .65,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Tooltip(
                                          message: details(row),
                                          child: Text(
                                            metric(row),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: small.copyWith(
                                              fontSize: 13,
                                              height: 18 / 13,
                                              fontWeight: FontWeight.w600,
                                              color: fg,
                                            ),
                                          ),
                                        ),
                                      ),
                                      gap,
                                      Flexible(
                                        child: Tooltip(
                                          message: details(row),
                                          child: Text(
                                            state,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: small.copyWith(
                                              fontSize: 11,
                                              height: 18 / 11,
                                              color: color,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: trackGap),
                        LinearProgressIndicator(
                          value: row.phase == 'compacting'
                              ? null
                              : fraction(row),
                          minHeight: trackHeight,
                          color: color,
                          backgroundColor: fg.withValues(alpha: .07),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      row?.basisText ?? '判断依据：尚无会话数据',
                      style: small.copyWith(color: muted, height: 1.5),
                    ),
                    Text(
                      row?.executionText ?? '压缩时机：以 API 窗口加载的设置为准',
                      style: small.copyWith(color: muted, height: 1.5),
                    ),
                    Text(
                      row?.compactionText ?? '最近压缩：等待会话记录',
                      style: small.copyWith(color: muted, height: 1.5),
                    ),
                  ],
                ),
              ),
            ),
            if (active ||
                row?.phase == 'limit' ||
                row?.phase == 'error' ||
                row?.phase == 'paused')
              Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    row?.phase == 'limit'
                        ? '上游限制了会话轮数。请在 Codex 输入 /compact，成功后继续未完成任务；若仍被拒绝，请新建会话。原任务不会自动重发。'
                        : row?.phase == 'error'
                        ? '${row?.reason ?? "压缩失败"}，自动压缩已暂停。请确认任务结果，手动压缩成功后恢复。'
                        : row?.phase == 'paused'
                        ? '压缩已完成。请核对已完成的步骤，再在 Codex 中发送消息继续未完成任务。'
                        : '设置已保存，运行中的 API 窗口重开后生效。',
                    style: small.copyWith(color: color, height: 1.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    ]);
  }
}

class _CompressionPercentSlider extends StatefulWidget {
  final int value;
  final Color color;
  final Future<void> Function(int) onChanged;
  const _CompressionPercentSlider({
    super.key,
    required this.value,
    required this.color,
    required this.onChanged,
  });

  @override
  State<_CompressionPercentSlider> createState() =>
      _CompressionPercentSliderState();
}

class _CompressionPercentSliderState extends State<_CompressionPercentSlider> {
  int? dragging;

  @override
  Widget build(BuildContext context) {
    final percent = dragging ?? widget.value;
    return Column(
      spacing: 8,
      children: [
        Row(
          children: [
            const Expanded(child: Text('上下文阈值', style: label)),
            Text('$percent%', style: label.copyWith(color: widget.color)),
          ],
        ),
        SizedBox(
          height: 24,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: percent.toDouble(),
              min: 1,
              max: 95,
              divisions: 94,
              onChanged: (v) => setState(() => dragging = v.round()),
              onChangeEnd: (v) async {
                await widget.onChanged(v.round());
                if (mounted) setState(() => dragging = null);
              },
            ),
          ),
        ),
      ],
    );
  }
}
