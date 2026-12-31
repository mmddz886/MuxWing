part of 'main.dart';

typedef _GroupItem = ({String group, Profile? profile});
typedef _GroupDrop = ({_GroupItem item, bool after, bool reorder});

const _tools = {
  Panel.groups: ('配置分组', Icons.folder_open_rounded, blue),
  Panel.health: ('API 健康监测', Icons.monitor_heart_outlined, Color(0xffd9546d)),
  Panel.speed: ('API 测速', Icons.speed_rounded, Color(0xff008b78)),
  Panel.usage: ('用量统计', Icons.bar_chart_rounded, Color(0xff7951cd)),
  Panel.backup: (
    '备份与恢复',
    Icons.settings_backup_restore_rounded,
    Color(0xffc36a13),
  ),
};

extension _ToolsPanel on _HomeState {
  Widget toolsMenu() {
    final width =
        156 +
        5 * (MediaQuery.textScalerOf(context).scale(13) - 13).clamp(0.0, 20.0);
    final textStyle = label.copyWith(
      fontFamily: theme.textTheme.labelLarge?.fontFamily,
    );
    final rowStyle = MenuItemButton.styleFrom(
      textStyle: textStyle,
      foregroundColor: fg,
      overlayColor: accent,
      visualDensity: VisualDensity.standard,
      minimumSize: const Size(0, 38),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
    return MenuAnchor(
      controller: toolsController,
      childFocusNode: toolsFocus,
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      alignmentOffset: Offset(-width / 2, 6),
      style: MenuStyle(
        alignment: Alignment.bottomCenter,
        fixedSize: WidgetStatePropertyAll(Size.fromWidth(width)),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(5)),
        backgroundColor: WidgetStatePropertyAll(surface),
        elevation: const WidgetStatePropertyAll(8),
        shadowColor: WidgetStatePropertyAll(
          dark ? Colors.black54 : const Color(0x38203050),
        ),
        side: WidgetStatePropertyAll(BorderSide(color: edge, width: .7)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
      ),
      menuChildren: [
        for (final e in _tools.entries)
          MenuItemButton(
            style: rowStyle,
            onPressed: () => openTool(e.key),
            leadingIcon: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: e.value.$3.withValues(alpha: dark ? .22 : .10),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Icon(
                e.value.$2,
                size: 16,
                color: dark
                    ? Color.lerp(e.value.$3, Colors.white, .4)
                    : e.value.$3,
              ),
            ),
            child: Text(e.value.$1),
          ),
      ],
      builder: (context, controller, _) {
        final open = controller.isOpen;
        return Tooltip(
          message: '配置工具',
          child: TextButton(
            focusNode: toolsFocus,
            onPressed: open ? controller.close : () => controller.open(),
            style: TextButton.styleFrom(
              textStyle: textStyle,
              foregroundColor: open ? accent : fg,
              backgroundColor: open
                  ? accent.withValues(alpha: dark ? .17 : .09)
                  : null,
              minimumSize: const Size(0, 32),
              visualDensity: VisualDensity.standard,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                const Icon(Icons.grid_view_rounded, size: 16),
                const Text('工具'),
                Icon(
                  open ? Icons.expand_less : Icons.expand_more,
                  size: 15,
                  color: open ? accent : muted,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> openTool(Panel next) async {
    if (!loaded || testing || !await leave() || !mounted) return;
    reset();
    if (next == Panel.backup) {
      toolSelection.addAll(displayProfiles.take(500).map((p) => p.id));
    }
    if (next == Panel.usage) report = null;
    if (!await show(next)) return;
    if (next == Panel.usage) await scanUsage();
    if (next == Panel.settings) await readLogin();
  }

  void toolMessage(String text, {bool failed = false}) => update(() {
    toolNote = text;
    toolFailed = failed;
  });
  Widget toolHint(String text) =>
      Text(text, style: small.copyWith(color: muted, height: 1.55));
  Widget toolTitle(String text) => Text(
    text,
    style: label.copyWith(fontWeight: FontWeight.w600),
    overflow: TextOverflow.ellipsis,
  );
  Widget toolPage(
    Panel current,
    List<Widget> children, {
    Widget? trailing,
    Widget? listSliver,
    Widget? footer,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      header(
        current == Panel.settings ? '设置' : _tools[current]!.$1,
        trailing: trailing,
      ),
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
          key: ValueKey(current),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                24,
                16,
                24,
                current == Panel.groups ? 0 : (listSliver == null ? 20 : 6),
              ),
              sliver: SliverList.separated(
                itemCount: children.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, i) => children[i],
              ),
            ),
            if (listSliver != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                sliver: listSliver,
              ),
          ],
        ),
      ),
      if (footer != null) bar([Expanded(child: footer)], bottom: true),
    ],
  );
  Widget toolCard(Widget body) =>
      section([Padding(padding: const EdgeInsets.all(13), child: body)]);
  Widget toolAction(
    String text,
    IconData icon,
    VoidCallback? tap, {
    Color? color,
  }) => IconButton(
    tooltip: text,
    onPressed: tap,
    style: IconButton.styleFrom(
      minimumSize: const Size.square(30),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
    ),
    icon: Icon(icon, size: 18, color: color),
  );
  List<String> get groups => <String>{
    ...organizer.names,
    for (final p in profiles)
      if (organizer[p.id].group.isNotEmpty) organizer[p.id].group,
  }.toList();

  bool inGroup(Profile p) =>
      groupFilter.isEmpty || organizer[p.id].group == groupFilter;

  static const _filterFontSize = 11.5;

  Widget filterTab(String name, double width) {
    final active = groupFilter == name;
    final radius = BorderRadius.circular(8);
    final tab = SizedBox(
      width: width,
      child: Semantics(
        button: true,
        selected: active,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: active
              ? Color.alphaBlend(fg.withValues(alpha: dark ? .14 : 0), surface)
              : Colors.transparent,
          borderRadius: radius,
          elevation: active ? 1 : 0,
          shadowColor: Colors.black.withValues(alpha: .18),
          child: InkWell(
            borderRadius: radius,
            onTap: () => update(() {
              groupFilter = name;
              showAllGroups = false;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
              child: Text(
                name.isEmpty
                    ? '全部'
                    : name == '全部'
                    ? '分组 · 全部'
                    : name,
                style: small.copyWith(
                  color: active ? accent : fg.withValues(alpha: .72),
                  fontSize: _filterFontSize,
                  height: 14 / _filterFontSize,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ),
    );
    return name.isEmpty ? tab : Tooltip(message: name, child: tab);
  }

  Widget apiHeading(double width) {
    final search = profiles.length >= 5 || query.text.isNotEmpty;
    final scale =
        MediaQuery.textScalerOf(context).scale(_filterFontSize) /
        _filterFontSize;
    final names = groups;
    double tabWidth(String name) {
      final length = name == '全部' ? 6 : name.characters.length.clamp(3, 8);
      return (50 + (length - 3) * 12) * scale;
    }

    // Leave room for the search field, but show all short names when they fit.
    final available = width - (search ? 230 : 100) * scale;
    final showMore =
        names.length > 3 &&
        (names.length > 6 ||
            names.fold<double>(
                  4 + tabWidth(''),
                  (sum, n) => sum + tabWidth(n),
                ) >
                available);
    final visible = showAllGroups || !showMore ? names : names.take(3).toList();
    if (groupFilter.isNotEmpty &&
        names.contains(groupFilter) &&
        !visible.contains(groupFilter)) {
      visible.last = groupFilter;
    }
    final tabs = ['', ...visible];
    final total =
        tabs.fold<double>(4, (sum, name) => sum + tabWidth(name)) +
        (showMore ? 72 * scale : 0);
    final separate = total > available;
    final filters = Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? .085 : .055),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Wrap(
        runSpacing: 4,
        children: [
          for (final name in tabs) filterTab(name, tabWidth(name)),
          if (showMore)
            TextButton(
              onPressed: () => update(() => showAllGroups = !showAllGroups),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 20),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: small.copyWith(
                  fontFamily: theme.textTheme.labelLarge?.fontFamily,
                ),
              ),
              child: Text(
                showAllGroups ? '收起' : '另 ${names.length - visible.length} 组',
              ),
            ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 34),
          child: Row(
            spacing: 6,
            children: [
              sectionHeading('API 配置'),
              if (profiles.isNotEmpty)
                Text('${profiles.length}', style: small.copyWith(color: muted)),
              if (!search) const Spacer(),
              if (names.isNotEmpty && !separate)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: search ? 6 : 0),
                  child: filters,
                ),
              if (search)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 206),
                      child: searchField(query, '搜索名称或端点'),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (names.isNotEmpty && separate)
          Padding(padding: const EdgeInsets.only(bottom: 6), child: filters),
      ],
    );
  }

  Future<bool> saveTags(
    Map<String, ProfileTag> changes, {
    List<String>? names,
  }) async {
    try {
      final root = compressionRoot;
      if (root == null) throw '配置目录不可用';
      final previous = organizer.names;
      await call('checkWrite');
      if (!mounted || root != compressionRoot || previous != organizer.names) {
        return false;
      }
      organizer.save(root, changes, groups: names ?? groups);
      update(() {
        if (!groups.contains(groupFilter)) groupFilter = '';
        if (panel == Panel.groups) toolNote = '';
      });
      unawaited(syncTray());
      return true;
    } catch (e) {
      if (panel == Panel.groups) {
        toolMessage(message(e), failed: true);
      } else {
        flash(message(e));
      }
      return false;
    }
  }

  InputDecoration dialogInput(BuildContext ctx, String hint, {String? error}) {
    final theme = Theme.of(ctx);
    final colors = theme.colorScheme;
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: colors.onSurface.withValues(alpha: .22)),
    );
    final invalid = outline.copyWith(
      borderSide: BorderSide(color: colors.error, width: 1.4),
    );
    return InputDecoration(
      hintText: hint,
      visualDensity: VisualDensity.standard,
      filled: true,
      fillColor: theme.scaffoldBackgroundColor,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: colors.primary, width: 1.4),
      ),
      errorBorder: invalid,
      focusedErrorBorder: invalid,
      errorText: error,
      errorMaxLines: 2,
    );
  }

  Future<String?> groupName([String initial = '']) async {
    const limit = 40;
    var value = initial;
    final names = groups;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final name = value.trim();
          final error = name == '全部'
              ? '“全部”用于显示所有配置，请换一个名称。'
              : name != initial && names.contains(name)
              ? '已有同名分组。'
              : null;
          final canSave = name.isNotEmpty && name != initial && error == null;
          void submit() {
            if (canSave) Navigator.pop(ctx, name);
          }

          final theme = Theme.of(ctx);
          final font = theme.textTheme.bodyMedium?.fontFamily;
          return AlertDialog(
            title: Text(initial.isEmpty ? '新建分组' : '重命名分组'),
            titleTextStyle: theme.dialogTheme.titleTextStyle?.copyWith(
              fontFamily: font,
            ),
            contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
            content: SizedBox(
              width: 272,
              child: TextFormField(
                initialValue: initial,
                autofocus: true,
                maxLength: limit,
                style: label.copyWith(fontWeight: FontWeight.normal),
                textAlignVertical: TextAlignVertical.center,
                decoration: dialogInput(ctx, '输入分组名称', error: error).copyWith(
                  counterText: '',
                  suffixText: '${value.characters.length}/$limit',
                  suffixStyle: small.copyWith(
                    color: theme.hintColor,
                    fontFamily: font,
                  ),
                ),
                onChanged: (v) => refresh(() => value = v),
                onFieldSubmitted: (_) => submit(),
              ),
            ),
            actions: [
              button('取消', () => Navigator.pop(ctx)),
              button('保存', canSave ? submit : null, primary: true),
            ],
          );
        },
      ),
    );
  }

  Future<void> editGroup(String original, {bool remove = false}) async {
    String name;
    if (remove) {
      if (!await confirm(
        '删除分组「$original」？',
        '组内配置将移回「全部」，密钥、模型选择和聊天记录都会保留。',
        '删除分组',
        danger: true,
      )) {
        return;
      }
      name = '';
    } else {
      final result = await groupName(original);
      if (result == null) return;
      name = result;
    }
    if (!mounted) return;
    final names = groups;
    if (original.isEmpty) {
      names.add(name);
    } else if (remove) {
      names.remove(original);
    } else {
      names[names.indexOf(original)] = name;
    }
    final selected = original.isNotEmpty && groupFilter == original;
    final saved = await saveTags({
      if (original.isNotEmpty)
        for (final p in profiles)
          if (organizer[p.id].group == original)
            p.id: organizer[p.id].change(group: name),
    }, names: names);
    if (saved) {
      update(() {
        if (selected) groupFilter = name;
        if (original.isEmpty && names.length > 3) showAllGroups = true;
      });
    }
  }

  Future<void> copyProfile(Profile p) async {
    await edit();
    if (panel != Panel.edit || !mounted) return;
    update(() {
      base = Profile(
        id: uuid(),
        revision: uuid(),
        model: p.model,
        compact: p.compact,
        fastMode: p.fastMode,
      );
      icon = p.icon;
      responses = p.responses;
      fastMode = p.fastMode;
      url.text = p.url;
      name.text = '${p.name} 副本';
    });
  }

  void clearGroupDrop() {
    groupScroller?.stopAutoScroll();
    groupPointer = null;
    if (mounted) groupDrop.value = null;
  }

  void stopGroupScroll() {
    clearGroupDrop();
    groupScroller = null;
  }

  // A stationary pointer gets no drag updates as rows scroll underneath it.
  // Hit-test the current layout on scroll and once more on release.
  _GroupDrop? groupDropAt(DragTargetDetails<Object> d) {
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      hits,
      d.offset,
      View.of(context).viewId,
    );
    for (final hit in hits.path) {
      final box = hit.target;
      if (box is! RenderMetaData || box.metaData is! _GroupItem) continue;
      final item = box.metaData as _GroupItem;
      final source = d.data;
      if (source is String) {
        if (item.profile != null) continue;
        final names = groups;
        final from = names.indexOf(source), to = names.indexOf(item.group);
        if (from < 0 || to < 0 || from == to) return null;
        return (item: item, after: from < to, reorder: true);
      }
      if (source is Profile) {
        if (item.profile?.id == source.id ||
            (item.profile == null &&
                organizer[source.id].group == item.group)) {
          return null;
        }
        return (
          item: item,
          after: box.globalToLocal(d.offset).dy >= box.size.height / 2,
          reorder: false,
        );
      }
    }
    return null;
  }

  void trackGroupDrop() {
    final d = groupPointer;
    if (d == null || !mounted || panel != Panel.groups) return;
    groupDrop.value = groupDropAt(d);
    groupScroller?.startAutoScrollIfNecessary(
      Rect.fromCenter(center: d.offset, width: 1, height: 80),
    );
  }

  void acceptGroupDrop(DragTargetDetails<Object> d) {
    final drop = groupDropAt(d);
    if (drop == null || panel != Panel.groups) return;
    final group = drop.item.group;
    if (drop.reorder) {
      final next = groups;
      final index = next.indexOf(group);
      next.remove(d.data);
      next.insert(index, d.data as String);
      saveTags({}, names: next);
    } else {
      dropProfile(
        d.data as Profile,
        group,
        anchor: drop.item.profile,
        after: drop.after,
      );
    }
  }

  Widget groupDrag<T extends Object>(T data, String title, Widget child) =>
      Builder(
        builder: (ctx) => MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Draggable<T>(
            data: data,
            maxSimultaneousDrags: 1,
            hitTestBehavior: HitTestBehavior.opaque,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            onDragStarted: () {
              groupScroller = EdgeDraggingAutoScroller(
                Scrollable.of(ctx),
                velocityScalar: 26,
                onScrollViewScrolled: trackGroupDrop,
              );
            },
            onDragCompleted: stopGroupScroll,
            onDraggableCanceled: (_, _) => stopGroupScroll(),
            feedback: FractionalTranslation(
              translation: const Offset(-.5, -1.2),
              child: Material(
                color: surface,
                borderRadius: BorderRadius.circular(9),
                elevation: 6,
                shadowColor: Colors.black38,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 240),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Text(
                    title,
                    style: label.copyWith(color: accent),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            childWhenDragging: Opacity(opacity: .35, child: child),
            child: child,
          ),
        ),
      );

  void dropProfile(
    Profile p,
    String group, {
    Profile? anchor,
    bool after = false,
  }) {
    if (panel != Panel.groups ||
        (group.isNotEmpty && !groups.contains(group))) {
      return;
    }
    final slots = [
      for (final (i, item) in displayProfiles.indexed)
        if (item.id == p.id || organizer[item.id].group == group) i,
    ];
    final from = slots.indexWhere((i) => displayProfiles[i].id == p.id);
    if (from < 0) return;
    var to = slots.length - 1;
    if (anchor != null) {
      to = slots.indexWhere((i) => displayProfiles[i].id == anchor.id);
      if (to < 0 || to == from) return;
      if (after) to++;
      if (from < to) to--;
    }
    reorderProfiles(slots, from, to, destination: group);
  }

  Future<void> profileMenu(Profile p, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final point = overlay.globalToLocal(position);
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        point & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(value: 'copy', child: Text('复制配置（不含密钥）')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'new', child: Text('移到新分组')),
        for (final name in groups)
          if (organizer[p.id].group != name)
            PopupMenuItem(
              value: 'g:$name',
              child: Text('移到「$name」', overflow: TextOverflow.ellipsis),
            ),
        if (organizer[p.id].group.isNotEmpty)
          const PopupMenuItem(value: 'g:', child: Text('移出分组')),
      ],
    );
    if (!mounted || result == null || panel != Panel.groups) return;
    if (result == 'copy') return copyProfile(p);
    if (result == 'new') {
      final name = await groupName();
      if (name != null && mounted) {
        await saveTags({p.id: organizer[p.id].change(group: name)});
      }
    } else {
      dropProfile(p, result.substring(2));
    }
  }

  Widget groupRow(Profile p, String group) {
    final item = (group: group, profile: p);
    return MetaData(
      key: ValueKey(p.id),
      metaData: item,
      child: GestureDetector(
        onSecondaryTapUp: (d) => profileMenu(p, d.globalPosition),
        child: groupDrag(
          p,
          p.name,
          dropIndicator(
            item,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                spacing: 10,
                children: [
                  SizedBox.square(
                    dimension: 22,
                    child: FittedBox(child: avatar(p)),
                  ),
                  Expanded(
                    child: Text(
                      p.name,
                      style: label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(Icons.drag_indicator_rounded, size: 16, color: muted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget dropIndicator(_GroupItem item, Widget child) => ValueListenableBuilder(
    valueListenable: groupDrop,
    child: child,
    builder: (_, drop, content) {
      final active = drop != null && drop.item == item;
      final inset = item.profile == null ? -5.0 : 0.0;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          content!,
          if (active && item.profile == null && !drop.reorder)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: accent.withValues(alpha: .07),
                    border: Border.all(color: accent, width: 1.5),
                  ),
                ),
              ),
            )
          else if (active)
            Positioned(
              left: 8,
              right: 8,
              top: drop.after ? null : inset,
              bottom: drop.after ? inset : null,
              child: Container(height: 2, color: accent),
            ),
        ],
      );
    },
  );

  Widget groupCard(String group, List<Profile> members, List<String> names) {
    final custom = group.isNotEmpty;
    final title = custom
        ? group
        : names.isEmpty
        ? '全部配置'
        : '未分组';
    final heading = Row(
      spacing: 6,
      children: [
        if (custom && names.length > 1)
          Icon(Icons.drag_indicator_rounded, color: muted, size: 16),
        Flexible(child: toolTitle('$title  ·  ${members.length}')),
      ],
    );
    final card = section([
      Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: true,
          key: PageStorageKey(group),
          dense: true,
          tilePadding: const EdgeInsets.only(left: 14, right: 10),
          title: Row(
            children: [
              Expanded(
                child: custom && names.length > 1
                    ? groupDrag(group, title, heading)
                    : heading,
              ),
              if (custom) ...[
                toolAction(
                  '重命名分组',
                  Icons.edit_outlined,
                  () => editGroup(group),
                  color: muted,
                ),
                toolAction(
                  '删除分组',
                  Icons.delete_outline_rounded,
                  () => editGroup(group, remove: true),
                  color: muted,
                ),
              ],
            ],
          ),
          children: [
            if (members.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 14, top: 4),
                child: toolHint('拖动配置到这里'),
              ),
            for (final p in members) groupRow(p, group),
          ],
        ),
      ),
    ]);
    final _GroupItem item = (group: group, profile: null);
    return MetaData(
      metaData: item,
      behavior: HitTestBehavior.opaque,
      child: dropIndicator(item, card),
    );
  }

  Widget groupsPanel() {
    final names = groups;
    final buckets = <String, List<Profile>>{
      for (final name in names) name: [],
      '': [],
    };
    for (final p in displayProfiles) {
      buckets[organizer[p.id].group]!.add(p);
    }
    return DragTarget<Object>(
      onWillAcceptWithDetails: (d) => d.data is Profile || d.data is String,
      onMove: (d) {
        groupPointer = d;
        trackGroupDrop();
      },
      onLeave: (_) => clearGroupDrop(),
      onAcceptWithDetails: acceptGroupDrop,
      builder: (_, _, _) => toolPage(
        Panel.groups,
        [
          toolHint('拖动组名排序，拖动配置换组或排序。右键可复制。'),
          for (final e in buckets.entries) groupCard(e.key, e.value, names),
        ],
        trailing: button(
          '新建分组',
          () => editGroup(''),
          link: true,
          icon: Icons.add,
        ),
      ),
    );
  }
}
