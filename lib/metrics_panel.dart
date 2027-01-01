part of 'main.dart';

extension _MetricsPanel on _HomeState {
  void stopSpeed() {
    speedRun++;
    speedProbe?.stop();
    speedProbe = null;
    measuring = null;
  }

  List<String> testModels(Profile p) => speedChoices.putIfAbsent(
    p.id,
    () => preview
        ? previewModels[p.id]?.selected.toList() ?? []
        : modelCache?.backupSelection(p) ?? [],
  );
  String? testModel(Profile p) {
    final models = testModels(p);
    return models.contains(speedModels[p.id])
        ? speedModels[p.id]
        : models.firstOrNull;
  }

  bool canMeasure(Profile p) =>
      organizer.available && p.hasKey && testModel(p) != null;

  Future<void> measure(List<Profile> items) async {
    if (preview) {
      toolMessage('隔离预览不发送网络请求。', failed: true);
      return;
    }
    if (measuring != null || items.isEmpty || !groupsReady()) return;
    final serial = ++speedRun;
    if (!await confirm(
          '发送 ${items.length} 次测速请求？',
          '每个站点只向指定模型发送一次“从 1 数到 10”的英文短提示，最多生成 64 个 Token，可能产生费用。不包含聊天、文件或工具。\n\n${items.map((p) => "${p.name} · ${testModel(p)}\n${p.url}").join("\n")}',
          '开始测速',
        ) ||
        !mounted ||
        serial != speedRun) {
      return;
    }
    toolMessage('');
    var passed = 0;
    for (final p in items) {
      if (!mounted || serial != speedRun) return;
      if (!groupsReady()) {
        stopSpeed();
        toolMessage('分组文件异常，已停止测速。', failed: true);
        return;
      }
      final model = testModel(p);
      update(() {
        measuring = p.id;
        speedResults.remove(p.id);
        speedErrors.remove(p.id);
      });
      try {
        final key = await call('resolve', {'profile': p.toJson()}) as String;
        if (!mounted || serial != speedRun) return;
        final selection = modelCache?.selection(p, key);
        if (model == null ||
            selection == null ||
            !selection.ids.contains(model)) {
          throw '请重新刷新并勾选模型';
        }
        final check = speedProbe = SpeedTest();
        final result = await check.run(p, key, model, v1: selection.v1);
        if (serial != speedRun || !mounted) return;
        speedResults[p.id] = result;
        passed++;
      } catch (e, stack) {
        if (serial != speedRun || !mounted) return;
        recordFailure('speed.measure', e, stack);
        speedErrors[p.id] = message(e);
      } finally {
        if (serial == speedRun) speedProbe = null;
      }
    }
    if (serial == speedRun && mounted) {
      measuring = null;
      toolMessage(
        '测速完成，$passed / ${items.length} 个站点成功。',
        failed: passed != items.length,
      );
    }
  }

  Widget speedPanel() {
    final items = displayProfiles.toList();
    final eligible = items.where(canMeasure).toList();
    final running = measuring != null;
    return toolPage(
      Panel.speed,
      [
        Container(
          padding: const EdgeInsets.all(10),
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
                      Icon(Icons.speed_rounded, size: 17, color: accent),
                      Text('真实生成测试', style: label.copyWith(color: fg)),
                      Tooltip(
                        message: '每站选择一个已勾选的模型。首字时间从发送请求算起，平均速度包含等待时间。',
                        child: Icon(
                          Icons.info_outline_rounded,
                          size: 14,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '可测速 ${eligible.length} / ${items.length}',
                    style: small.copyWith(color: accent),
                  ),
                ],
              ),
              toolHint('每站发送一次短文本请求，最多生成 64 Token，可能消耗额度。'),
            ],
          ),
        ),
        if (items.isEmpty)
          toolCard(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Column(
                spacing: 10,
                children: [
                  Icon(Icons.speed_rounded, size: 28, color: muted),
                  toolTitle('还没有可测速的站点'),
                  toolHint('添加 API 配置并勾选模型后，即可开始测速。'),
                  button(
                    '添加 API 配置',
                    () => selectSettingsPage(_SettingsPage.profiles),
                    link: true,
                  ),
                ],
              ),
            ),
          )
        else
          section([
            for (var i = 0; i < items.length; i++) ...[
              if (i != 0)
                Divider(height: 1, thickness: .7, indent: 14, endIndent: 14),
              speedRow(items[i]),
            ],
          ]),
      ],
      footer: Row(
        spacing: 12,
        children: [
          Expanded(
            child: Text(
              running
                  ? '正在逐站测速…'
                  : eligible.isEmpty
                  ? '暂无可测速站点'
                  : '已就绪 · ${eligible.length} 个站点',
              style: small.copyWith(color: muted),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          button(
            running ? '停止测速' : '全部测速（${eligible.length}）',
            running
                ? () {
                    stopSpeed();
                    toolMessage('已停止后续请求。');
                  }
                : eligible.isEmpty
                ? null
                : () => measure(eligible),
            primary: !running,
            danger: running,
            icon: running ? Icons.stop_rounded : Icons.speed_rounded,
          ),
        ],
      ),
    );
  }

  Widget speedRow(Profile p) {
    final choices = testModels(p), model = testModel(p);
    final stored = speedResults[p.id];
    final result = stored?.model == model ? stored : null;
    final active = measuring == p.id;
    final available = canMeasure(p);
    final error = speedErrors[p.id];
    final reason = !organizer.available
        ? '无法读取分组文件'
        : !p.hasKey
        ? '需先填写密钥'
        : '请先勾选模型';
    final status = !available
        ? '未就绪'
        : active
        ? '测速中…'
        : error != null
        ? '测速失败'
        : result != null
        ? '已完成'
        : '待测速';
    final color = active
        ? accent
        : error != null
        ? (dark ? const Color(0xffffb45b) : const Color(0xffad6100))
        : result != null
        ? (dark ? green : const Color(0xff138257))
        : muted;
    return Container(
      key: ValueKey('speed-row-${p.id}'),
      color: active ? accent.withValues(alpha: .035) : null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth < 520 ||
              MediaQuery.textScalerOf(context).scale(13) > 16;
          final identity = Row(
            spacing: 9,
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
                      Uri.tryParse(p.url)?.authority ?? p.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small.copyWith(color: muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          );
          final selector = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 3,
            children: [
              Text('测试模型', style: small.copyWith(color: muted, fontSize: 11)),
              if (!available)
                Text(reason, style: small.copyWith(color: muted))
              else
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: dark ? .035 : .02),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: edge, width: .7),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        key: ValueKey('speed-model-${p.id}'),
                        isDense: true,
                        isExpanded: true,
                        value: model,
                        borderRadius: BorderRadius.circular(10),
                        dropdownColor: surface,
                        icon: Icon(
                          Icons.unfold_more_rounded,
                          size: 15,
                          color: muted,
                        ),
                        style: small.copyWith(color: fg),
                        selectedItemBuilder: (_) => [
                          for (final m in choices)
                            Tooltip(
                              message: m,
                              child: Text(m, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        items: [
                          for (final m in choices)
                            DropdownMenuItem(
                              value: m,
                              child: Text(m, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: measuring != null
                            ? null
                            : (v) {
                                if (v == null) return;
                                update(() {
                                  speedModels[p.id] = v;
                                  speedResults.remove(p.id);
                                  speedErrors.remove(p.id);
                                });
                              },
                      ),
                    ),
                  ),
                ),
            ],
          );
          final action = Column(
            spacing: 3,
            children: [
              Text(status, style: small.copyWith(color: color, fontSize: 11)),
              Tooltip(
                message: !available ? reason : '测试「${p.name}」的生成速度',
                child: FilledButton.tonal(
                  key: ValueKey('speed-measure-${p.id}'),
                  onPressed: available && measuring == null
                      ? () => measure([p])
                      : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(58, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    foregroundColor: accent,
                    backgroundColor: accent.withValues(alpha: dark ? .16 : .08),
                    textStyle: small.copyWith(fontWeight: FontWeight.w500),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  child: const Text('测速'),
                ),
              ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Row(
                spacing: 16,
                children: [
                  Expanded(flex: 5, child: identity),
                  if (!stacked) Expanded(flex: 4, child: selector),
                  action,
                ],
              ),
              if (stacked) selector,
              if (active)
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: const LinearProgressIndicator(minHeight: 2),
                ),
              if (error != null)
                noticeLine(Icons.error_outline_rounded, error, color: color),
              if (result != null) ...[
                Divider(color: edge, height: 1),
                Wrap(
                  spacing: 24,
                  runSpacing: 10,
                  children: [
                    metric(
                      '首字时间',
                      result.firstMs == null ? '非流式' : '${result.firstMs} ms',
                    ),
                    metric('总耗时', '${result.totalMs} ms'),
                    metric(
                      '平均速度',
                      result.perSecond == null
                          ? '未返回'
                          : '${result.perSecond!.toStringAsFixed(1)} t/s',
                    ),
                  ],
                ),
                Text(
                  '上次成功 · ${TimeOfDay.fromDateTime(result.time).format(context)}',
                  style: small.copyWith(color: muted, fontSize: 11),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget metric(String name, String value) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      toolHint(name),
      Text(value, style: label.copyWith(fontWeight: FontWeight.w600)),
    ],
  );
  String formatTokens(int n) => n.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  String money(double n) => '¥${n.toStringAsFixed(n > 0 && n < .01 ? 4 : 2)}';
  Future<void> scanUsage() async {
    final root = compressionRoot;
    if (scanning || root == null) return;
    final serial = transition;
    update(() {
      scanning = true;
      toolNote = '';
    });
    try {
      final prices = Pricing.load(root);
      final data = await UsageReport.scan(
        root,
        profiles.map((p) => p.id).toList(),
        DateTime.now(),
      );
      if (!mounted || serial != transition) return;
      pricing = prices;
      report = data;
    } catch (e, stack) {
      recordFailure('usage.scan', e, stack);
      if (mounted && serial == transition) {
        toolMessage(message(e), failed: true);
      }
    } finally {
      if (mounted && serial == transition) update(() => scanning = false);
    }
  }

  Future<void> editPrice([UsageKey? key]) async {
    final rate = key == null ? null : pricing.rates[Pricing.id(key)];
    final fields = key == null
        ? ['每月预算（元）']
        : ['输入（元 / 百万）', '缓存输入（元 / 百万）', '输出（元 / 百万）'];
    final values = key == null
        ? [pricing.budget.toString()]
        : [
            rate?.input.toString() ?? '',
            rate?.cached.toString() ?? '',
            rate?.output.toString() ?? '',
          ];
    final result = await showDialog<List<double>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, change) {
          final numbers = values.map((s) => double.tryParse(s.trim())).toList();
          final valid = numbers.every(
            (n) => n != null && n.isFinite && n >= 0 && n <= 1000000000,
          );
          return AlertDialog(
            title: Text(key == null ? '月预算提醒' : '模型单价'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                toolHint(
                  key == null
                      ? '在统计页提示，不会中断任务。设为 0 关闭。'
                      : '${windowName(key.window)} · ${key.model}\n按当前单价估算所有日期。无缓存优惠时填入相同的输入单价。',
                ),
                for (var i = 0; i < fields.length; i++)
                  TextFormField(
                    initialValue: values[i],
                    autofocus: i == 0,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(labelText: fields[i]),
                    onChanged: (s) => change(() => values[i] = s),
                  ),
              ],
            ),
            actions: [
              button('取消', () => Navigator.pop(ctx)),
              if (rate != null)
                button('清除', () => Navigator.pop(ctx, <double>[])),
              button(
                '保存',
                valid
                    ? () => Navigator.pop(ctx, numbers.cast<double>().toList())
                    : null,
                primary: true,
              ),
            ],
          );
        },
      ),
    );
    if (result == null || !mounted) return;
    try {
      await call('checkWrite');
      final next = Pricing.load(compressionRoot!);
      if (key == null) {
        next.budget = result.first;
      } else if (result.isEmpty) {
        next.rates.remove(Pricing.id(key));
      } else {
        next.rates[Pricing.id(key)] = Rates(result[0], result[1], result[2]);
      }
      next.save(compressionRoot!);
      update(() => pricing = next);
    } catch (e, stack) {
      recordFailure('usage.savePricing', e, stack);
      toolMessage(message(e), failed: true);
    }
  }

  String windowName(String id) => switch (id) {
    sharedWindow => '聚合订阅',
    ambiguousWindow => '来源不明的重复记录',
    _ => find(id)?.name ?? '独立窗口',
  };
  Widget usagePanel() {
    final now = DateTime.now(), month = DateTime(now.year, now.month);
    final start = [
      DateTime(now.year, now.month, now.day),
      DateTime(now.year, now.month, now.day - 6),
      month,
    ][period];
    final rows = report?.since(start) ?? <UsageKey, UsageTotal>{};
    final entries = rows.entries.toList()
      ..sort((a, b) => b.value.tokens.compareTo(a.value.tokens));
    final total = UsageTotal();
    for (final row in rows.values) {
      total.add(row);
    }
    Rates? rate(UsageKey key) =>
        key.window == ambiguousWindow ? null : pricing.rates[Pricing.id(key)];
    double cost(Map<UsageKey, UsageTotal> data) => data.entries.fold(
      0.0,
      (sum, e) => sum + (rate(e.key)?.cost(e.value) ?? 0),
    );
    final monthly = cost(report?.since(month) ?? {});
    final priced = rows.keys.where((k) => rate(k) != null).length;
    final estimate = cost(rows);
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final range = period == 0
        ? '${now.month} 月 ${now.day} 日'
        : '${start.month}.${start.day} — ${now.month}.${now.day}';
    return toolPage(
      Panel.usage,
      [
        Wrap(
          spacing: 14,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: dark ? .07 : .045),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, title) in ['今日', '近 7 天', '本月'].indexed)
                    Semantics(
                      selected: period == i,
                      inMutuallyExclusiveGroup: true,
                      child: TextButton(
                        onPressed: () => update(() => period = i),
                        style: TextButton.styleFrom(
                          foregroundColor: period == i ? accent : muted,
                          backgroundColor: period == i
                              ? sectionColor
                              : Colors.transparent,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          minimumSize: const Size(64, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7),
                          ),
                          textStyle: small.copyWith(
                            fontWeight: period == i
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        child: Text(title),
                      ),
                    ),
                ],
              ),
            ),
            Text(range, style: small.copyWith(color: muted)),
          ],
        ),
        if (scanning) const LinearProgressIndicator(minHeight: 2),
        if (report != null) ...[
          LayoutBuilder(
            builder: (context, constraints) {
              final overview = usageTotalCard(total);
              final expense = usageCostCard(
                estimate,
                monthly,
                priced,
                rows.length,
              );
              if (constraints.maxWidth < 600 * scale) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [overview, expense],
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Expanded(flex: 3, child: overview),
                    Expanded(flex: 2, child: expense),
                  ],
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                Expanded(child: toolTitle('用量明细')),
                Text(
                  '${entries.length} 项 · 按 Token 排序',
                  style: small.copyWith(color: muted, fontSize: 11),
                ),
              ],
            ),
          ),
          if (entries.isEmpty)
            toolCard(
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  spacing: 8,
                  children: [
                    Icon(Icons.bar_chart_rounded, size: 28, color: muted),
                    toolTitle('暂无用量记录'),
                    toolHint('所选时间范围内没有可统计的用量。'),
                  ],
                ),
              ),
            )
          else
            section([
              for (var i = 0; i < entries.length; i++) ...[
                if (i != 0)
                  Divider(height: 1, thickness: .7, indent: 16, endIndent: 16),
                usageDetail(entries[i].key, entries[i].value, total.tokens),
              ],
            ]),
          if (rows.keys.any((k) => k.window == ambiguousWindow))
            toolHint('旧聊天在多个窗口重复出现，来源无法确认的用量只计一次，不估算费用。'),
          if (report!.legacyRecords > 0)
            toolHint('已读取旧版用量记录，按增量估算，响应次数可能与实际请求次数不同。'),
        ],
        toolHint(
          '仅在打开或刷新时，本地汇总独立和聚合窗口的用量记录。聚合按模型合计，官方独立窗口、测速及缺少用量记录的会话不计入。费用仅供参考。${(report?.skipped ?? 0) > 0 ? "\n跳过 ${report!.skipped} 个不可读文件或记录。" : ""}',
        ),
      ],
      trailing: toolAction(
        '刷新用量',
        Icons.refresh_rounded,
        scanning ? null : scanUsage,
      ),
    );
  }

  Widget usageTotalCard(UsageTotal total) => Container(
    key: const ValueKey('usage-total'),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Color.alphaBlend(
        accent.withValues(alpha: dark ? .09 : .035),
        sectionColor,
      ),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: accent.withValues(alpha: .16), width: .7),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Row(
          spacing: 7,
          children: [
            Icon(Icons.data_usage_rounded, color: accent, size: 16),
            Text('总 Token', style: small.copyWith(color: muted)),
          ],
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            formatTokens(total.tokens),
            style: heading.copyWith(
              fontSize: 30,
              height: 1.15,
              color: accent,
              fontFeatures: const [ui.FontFeature.tabularFigures()],
            ),
          ),
        ),
        Text(
          '${formatTokens(total.requests)} 次有用量记录的响应',
          style: small.copyWith(color: muted, fontSize: 11),
        ),
        Divider(height: 1, color: accent.withValues(alpha: .12)),
        Wrap(
          spacing: 18,
          runSpacing: 10,
          children: [
            metric('输入', formatTokens(total.input)),
            metric('输出', formatTokens(total.output)),
            metric(
              '缓存命中',
              total.input == 0
                  ? '—'
                  : '${(total.cached / total.input * 100).toStringAsFixed(1)}%',
            ),
          ],
        ),
      ],
    ),
  );

  Widget usageCostCard(double estimate, double monthly, int priced, int count) {
    final budget = pricing.budget;
    final over = budget > 0 && monthly >= budget;
    final tone = over
        ? (dark ? Colors.orange.shade300 : Colors.orange.shade800)
        : accent;
    return Container(
      key: const ValueKey('usage-cost'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sectionColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: edge, width: .7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 9,
        children: [
          Text('预估费用', style: small.copyWith(color: muted)),
          Text(
            priced == 0 ? '—' : money(estimate),
            style: heading.copyWith(fontSize: 24),
          ),
          Wrap(
            spacing: 5,
            runSpacing: 3,
            children: [
              Text(
                '已定价 $priced / $count 项',
                style: small.copyWith(color: muted, fontSize: 11),
              ),
              Tooltip(
                message: '未定价项不计入费用，按当前单价估算所选时间范围。',
                child: Icon(Icons.info_outline_rounded, color: muted, size: 14),
              ),
            ],
          ),
          Divider(height: 1, color: edge),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 3,
            children: [
              Text(
                budget == 0
                    ? '未设月预算'
                    : over
                    ? '本月已达到预算'
                    : '本月预算',
                style: small.copyWith(color: over ? tone : muted),
              ),
              button('设置预算', () => editPrice(), link: true),
            ],
          ),
          if (budget > 0) ...[
            LinearProgressIndicator(
              value: (monthly / budget).clamp(0, 1),
              minHeight: 4,
              borderRadius: BorderRadius.circular(4),
              color: tone,
              backgroundColor: tone.withValues(alpha: .12),
            ),
            Text(
              '${money(monthly)} / ${money(budget)}',
              style: small.copyWith(color: over ? tone : muted, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }

  Widget usageDetail(UsageKey key, UsageTotal value, int tokens) {
    final share = tokens == 0 ? 0.0 : value.tokens / tokens;
    final rate = pricing.rates[Pricing.id(key)];
    return Padding(
      key: ValueKey('usage-row-${Pricing.id(key)}'),
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Tooltip(
                      message: windowName(key.window),
                      child: toolTitle(windowName(key.window)),
                    ),
                    Tooltip(
                      message: key.model,
                      child: Text(
                        key.model,
                        style: small.copyWith(color: muted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 3,
                children: [
                  Text(
                    formatTokens(value.tokens),
                    style: label.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    'Token · ${(share * 100).toStringAsFixed(1)}%',
                    style: small.copyWith(color: muted, fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
          LinearProgressIndicator(
            value: share.clamp(0, 1),
            minHeight: 3,
            borderRadius: BorderRadius.circular(4),
            color: accent.withValues(alpha: .75),
            backgroundColor: accent.withValues(alpha: .09),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final details = Wrap(
                spacing: 16,
                runSpacing: 5,
                children: [
                  for (final item in [
                    ('输入', formatTokens(value.input)),
                    ('其中缓存', formatTokens(value.cached)),
                    ('输出', formatTokens(value.output)),
                    ('响应', '${formatTokens(value.requests)} 次'),
                  ])
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${item.$1}  ',
                            style: TextStyle(color: muted),
                          ),
                          TextSpan(text: item.$2),
                        ],
                      ),
                      style: small.copyWith(fontSize: 11),
                    ),
                ],
              );
              final action = key.window == ambiguousWindow
                  ? toolHint('不计费')
                  : Tooltip(
                      message: '设置输入、缓存输入和输出单价',
                      child: button(
                        rate == null
                            ? '设置单价'
                            : '${money(rate.cost(value))} · 编辑单价',
                        () => editPrice(key),
                        link: true,
                      ),
                    );
              final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
              if (constraints.maxWidth >= 500 * scale) {
                return Row(
                  spacing: 16,
                  children: [
                    Expanded(child: details),
                    action,
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 4,
                children: [
                  details,
                  Align(alignment: Alignment.centerRight, child: action),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
