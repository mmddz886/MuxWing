part of 'main.dart';

extension _ModelPanel on _HomeState {
  Future<void> showModels(Profile p, {bool loadMissing = true}) async {
    if (!loaded || testing) return;
    if (!p.hasKey) return edit(p);
    if (panel == Panel.models && !closing && base.id == p.id) {
      if (!loadingModels && modelList?.picked == null) flash('请先勾选要使用的模型。');
      return;
    }
    if (!await leave() || !mounted) return;
    await _openModels(p, loadMissing: loadMissing);
  }

  Future<void> _openModels(
    Profile p, {
    bool loadMissing = true,
    bool keepSettingsParent = false,
  }) async {
    reset();
    base = p;
    loadingModels = true;
    if (!await show(Panel.models, keepSettingsParent: keepSettingsParent)) {
      return;
    }
    await _readModels(p, loadMissing: loadMissing);
  }

  Future<void> _readModels(
    Profile p, {
    bool refresh = false,
    bool loadMissing = true,
  }) async {
    final serial = transition;
    bool current() =>
        mounted &&
        transition == serial &&
        !closing &&
        panel == Panel.models &&
        base.id == p.id;
    if (!current() || (refresh && loadingModels)) return;
    update(() {
      loadingModels = true;
      modelError = '';
    });
    try {
      if (preview) {
        modelList = previewModels.putIfAbsent(
          p.id,
          () => ModelList([standardModel, 'demo-chat', 'demo-code'], false),
        );
        return;
      }
      final cache = modelCache;
      if (cache == null) throw '无法读取模型配置目录。';
      final key = validKey(
        await call('resolve', {'profile': p.toJson()}) as String,
      );
      if (!current()) return;
      stored = key;
      modelList = cache.read(p, key);
      if (refresh || (loadMissing && modelList == null)) {
        final check = modelProbe = ConnectionCheck();
        final next = await cache.refresh(p, key, check);
        if (current()) modelList = next;
      }
    } catch (e, stack) {
      if (current()) {
        recordFailure('models.read', e, stack);
        if (modelProbe?.accessDenied == true) modelList = null;
        modelError = message(e);
      }
    } finally {
      if (current()) {
        update(() {
          modelCounts[p.id] = modelList?.count;
          modelProbe = null;
          loadingModels = false;
        });
      }
    }
  }

  void selectModels(Set<String> selected) {
    final list = modelList;
    if (list == null || loadingModels || closing) return;
    final next = ModelList(list.ids, list.v1, selected);
    try {
      if (preview) {
        previewModels[base.id] = next;
      } else {
        modelCache!.save(base, stored, next);
      }
      update(() {
        modelList = next;
        modelCounts[base.id] = next.count;
      });
    } catch (error, stack) {
      recordFailure('models.saveSelection', error, stack);
      update(() => modelError = '未能保存勾选，请检查本地目录权限。');
    }
  }

  Widget modelCountText(ModelCount? count, {required bool active}) {
    final status = switch ((active, loadingModels, modelError.isNotEmpty)) {
      (true, true, _) => '读取中…',
      (true, _, true) => '读取失败',
      _ => '未读取',
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 64),
      child: FittedBox(
        alignment: Alignment.centerLeft,
        fit: BoxFit.scaleDown,
        child: Text(
          count != null ? '${count.selected} / ${count.total}' : status,
          semanticsLabel: count != null
              ? '已选 ${count.selected} 个模型，共 ${count.total} 个'
              : '模型列表$status',
          style: small.copyWith(
            color: muted,
            fontSize: 11,
            height: 16 / 11,
            wordSpacing: -1,
          ),
          maxLines: 1,
        ),
      ),
    );
  }

  Widget modelsPanel() {
    final p = base;
    final list = modelList;
    final ids = list?.ids ?? const <String>[];
    final selected = list?.selected ?? const <String>{};
    final modelFilter = modelQuery.text.trim().toLowerCase();
    final matches = modelFilter.isEmpty
        ? ids
        : ids.where((id) => id.toLowerCase().contains(modelFilter)).toList();
    final refreshedAt = preview ? null : modelCache?.refreshedAt(p);
    final refreshedLabel = refreshedAt == null
        ? null
        : '上次刷新：${refreshedAt.toLocal().toString().substring(0, 16)}';
    final all = matches.isNotEmpty && matches.every(selected.contains);
    final running = occupied(p.id) || info(sharedWindow)['pid'] != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header(
          '选择模型',
          trailing: IconButton(
            tooltip: '刷新模型列表',
            style: panelButtonStyle,
            onPressed: loadingModels
                ? null
                : () => _readModels(p, refresh: true),
            icon: const Icon(Icons.refresh_rounded, size: 19),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 10,
                children: [
                  SizedBox.square(
                    dimension: _iconSize,
                    child: FittedBox(child: avatar(p)),
                  ),
                  Expanded(
                    child: Text(
                      p.name,
                      style: label.copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (list != null)
                    Text(
                      '已选 ${selected.length} / ${ids.length}',
                      style: small.copyWith(color: muted),
                    ),
                ],
              ),
              Text(
                '独立窗口和聚合订阅仅显示已选模型。${running ? '重开窗口后生效。' : '勾选后自动保存。'}',
                style: small.copyWith(color: muted, height: 1.5),
              ),
              if (refreshedLabel != null)
                Text(
                  refreshedLabel,
                  style: small.copyWith(color: muted, height: 1.5),
                ),
              if (list != null && organizer[p.id].wanted.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: button('应用备份勾选', () async {
                    final matches = organizer[p.id].wanted
                        .where(list.ids.contains)
                        .toSet();
                    if (matches.isEmpty) {
                      flash('当前站点没有备份中的模型。');
                      return;
                    }
                    if (!await confirm('合并模型勾选？', matches.join('、'), '合并') ||
                        base.id != p.id ||
                        !mounted) {
                      return;
                    }
                    selectModels({...list.selected, ...matches});
                    if (modelList?.selected.containsAll(matches) == true) {
                      await saveTags({
                        p.id: organizer[p.id].change(wanted: []),
                      });
                    }
                  }, link: true),
                ),
              if (modelError.isNotEmpty)
                Text(
                  modelError,
                  style: small.copyWith(
                    color: dark ? Colors.orange.shade200 : Colors.red.shade700,
                  ),
                ),
              searchField(modelQuery, '筛选模型'),
            ],
          ),
        ),
        Divider(height: 1, color: edge),
        Expanded(
          child: loadingModels
              ? Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 10,
                    children: [
                      const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      Text('正在读取模型列表…', style: label.copyWith(color: muted)),
                    ],
                  ),
                )
              : matches.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 10,
                    children: [
                      Text(
                        ids.isNotEmpty
                            ? '没有匹配的模型'
                            : modelError.isNotEmpty
                            ? '未能读取模型列表'
                            : list == null
                            ? '请先读取并勾选模型'
                            : '此配置暂无可用模型',
                        style: label.copyWith(color: muted),
                      ),
                      if (ids.isEmpty)
                        button(
                          modelError.isNotEmpty ? '重新读取' : '读取模型列表',
                          () => _readModels(p, refresh: true),
                          link: true,
                          icon: Icons.refresh_rounded,
                        ),
                    ],
                  ),
                )
              : ListView.builder(
                  key: ValueKey((p.id, modelFilter)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  itemCount: matches.length,
                  itemBuilder: (_, i) {
                    final id = matches[i];
                    final checked = selected.contains(id);
                    void toggle() => selectModels(
                      checked ? ({...selected}..remove(id)) : {...selected, id},
                    );
                    return MergeSemantics(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        canRequestFocus: false,
                        onTap: toggle,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
                          child: Row(
                            spacing: 16,
                            children: [
                              _selectionBox(checked, toggle),
                              Expanded(child: Text(id, style: label)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        bar([
          if (matches.isNotEmpty && !loadingModels)
            button(
              modelFilter.isEmpty
                  ? (all ? '取消全选' : '全选')
                  : (all ? '取消选择筛选结果' : '全选筛选结果'),
              () => selectModels(
                all
                    ? selected.difference(matches.toSet())
                    : {...selected, ...matches},
              ),
              link: true,
            ),
          const Spacer(),
          button('完成', cancel, primary: true),
        ], bottom: true),
      ],
    );
  }
}
