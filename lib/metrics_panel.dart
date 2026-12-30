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
      } catch (e) {
        if (serial != speedRun || !mounted) return;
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
    final eligible = displayProfiles.where(canMeasure).toList();
    return toolPage(
      Panel.speed,
      [
        toolHint('每站选择一个已勾选的模型做真实生成测试。首字时间从发送请求算起，平均速度包含等待时间。测速可能消耗额度。'),
        if (profiles.isEmpty) toolHint('请先添加 API 配置。'),
        for (final p in displayProfiles)
          Builder(
            builder: (_) {
              final choices = testModels(p), model = testModel(p);
              final result = speedResults[p.id];
              final active = measuring == p.id;
              final available = canMeasure(p);
              return toolCard(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    Row(
                      spacing: 6,
                      children: [
                        Icon(
                          Icons.circle,
                          size: 7,
                          color: active
                              ? accent
                              : speedErrors.containsKey(p.id)
                              ? Colors.orange
                              : result == null
                              ? muted
                              : green,
                        ),
                        Expanded(child: toolTitle(p.name)),
                        button(
                          active ? '测速中…' : '测速',
                          available && measuring == null
                              ? () => measure([p])
                              : null,
                          link: true,
                        ),
                      ],
                    ),
                    toolHint(Uri.parse(p.url).authority),
                    if (!available)
                      toolHint(
                        !organizer.available
                            ? '无法读取分组文件'
                            : !p.hasKey
                            ? '需先填写密钥'
                            : '请先勾选模型',
                      )
                    else
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          isExpanded: true,
                          value: model,
                          style: label.copyWith(color: fg),
                          items: [
                            for (final m in choices)
                              DropdownMenuItem(
                                value: m,
                                child: Text(m, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: measuring != null
                              ? null
                              : (v) => update(() {
                                  speedModels[p.id] = v!;
                                  speedResults.remove(p.id);
                                  speedErrors.remove(p.id);
                                }),
                        ),
                      ),
                    if (active) const LinearProgressIndicator(minHeight: 2),
                    if (speedErrors[p.id] != null)
                      Text(
                        speedErrors[p.id]!,
                        style: small.copyWith(color: Colors.orange),
                      ),
                    if (result != null && result.model == model) ...[
                      Divider(color: edge, height: 9),
                      Wrap(
                        spacing: 14,
                        runSpacing: 5,
                        children: [
                          metric(
                            '首字',
                            result.firstMs == null
                                ? '非流式'
                                : '${result.firstMs} ms',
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
                      toolHint(
                        '上次成功 · ${TimeOfDay.fromDateTime(result.time).format(context)}',
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
      ],
      footer: measuring == null
          ? button(
              '全部测速（${eligible.length}）',
              eligible.isEmpty ? null : () => measure(eligible),
              primary: true,
              icon: Icons.speed_rounded,
            )
          : button('停止测速', () {
              stopSpeed();
              toolMessage('已停止后续请求。');
            }, danger: true),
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
    } catch (e) {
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
    } catch (e) {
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
    final over = pricing.budget > 0 && monthly >= pricing.budget;
    return toolPage(
      Panel.usage,
      [
        Wrap(
          spacing: 6,
          children: [
            for (final (i, title) in ['今日', '近 7 天', '本月'].indexed)
              button(
                title,
                () => update(() => period = i),
                primary: i == period,
              ),
          ],
        ),
        if (scanning) const LinearProgressIndicator(minHeight: 2),
        if (report != null) ...[
          toolCard(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 9,
              children: [
                toolHint('总 Token · ${total.requests} 次有用量记录的响应'),
                Text(
                  formatTokens(total.tokens),
                  style: heading.copyWith(fontSize: 26, color: accent),
                ),
                Wrap(
                  spacing: 16,
                  runSpacing: 5,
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
                Divider(height: 1, color: edge),
                toolTitle(
                  priced == 0 ? '预估费用  —' : '预估费用  ${money(cost(rows))}',
                ),
                toolHint('已定价 $priced / ${rows.length} 项，未定价项不计入费用。'),
                if (rows.keys.any((k) => k.window == ambiguousWindow))
                  toolHint('旧聊天在多个窗口重复出现，来源无法确认的用量只计一次，不估算费用。'),
                if (report!.legacyRecords > 0)
                  toolHint('已读取旧版用量记录，按增量估算，响应次数可能与实际请求次数不同。'),
              ],
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  pricing.budget == 0
                      ? '未设月预算'
                      : '${over ? "已达到预算 · " : "本月 "}${money(monthly)} / ${money(pricing.budget)}',
                  style: small.copyWith(color: over ? Colors.orange : muted),
                ),
              ),
              button('设置预算', () => editPrice(), link: true),
            ],
          ),
          if (entries.isEmpty) toolHint('所选时间范围内没有可统计的用量。'),
          for (final e in entries)
            toolCard(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 7,
                children: [
                  Row(
                    children: [
                      Expanded(child: toolTitle(windowName(e.key.window))),
                      if (e.key.window == ambiguousWindow)
                        toolHint('不计费')
                      else
                        button(
                          pricing.rates.containsKey(Pricing.id(e.key))
                              ? money(
                                  pricing.rates[Pricing.id(e.key)]!.cost(
                                    e.value,
                                  ),
                                )
                              : '设置单价',
                          () => editPrice(e.key),
                          link: true,
                        ),
                    ],
                  ),
                  Text(
                    e.key.model,
                    style: small,
                    overflow: TextOverflow.ellipsis,
                  ),
                  LinearProgressIndicator(
                    value: e.value.tokens / total.tokens,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  toolHint(
                    '输入 ${formatTokens(e.value.input)} · 其中缓存 ${formatTokens(e.value.cached)}\n输出 ${formatTokens(e.value.output)} · ${e.value.requests} 次响应',
                  ),
                ],
              ),
            ),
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
}
