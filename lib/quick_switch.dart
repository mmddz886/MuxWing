part of 'main.dart';

typedef _Destination = ({
  String id,
  String name,
  String detail,
  bool running,
  Profile? profile,
});

extension _QuickSwitch on _HomeState {
  Future<void> quickSwitch() async {
    if (!loaded ||
        busy.isNotEmpty ||
        opening ||
        closing ||
        testing ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (toolsController.isOpen) toolsController.close();
    _Destination target(String id, String name, {Profile? profile}) {
      final group = profile == null ? '' : organizer[id].group;
      final host = profile == null ? '' : Uri.tryParse(profile.url)?.host ?? '';
      return (
        id: id,
        name: name,
        profile: profile,
        running: info(id)['pid'] != null,
        detail: [
          if (group.isNotEmpty) group,
          if (host.isNotEmpty) host,
        ].join(' · '),
      );
    }

    final entries = [
      target(official, '官方订阅'),
      target(sharedWindow, '聚合订阅'),
      for (final p in displayProfiles)
        target(
          p.id,
          active(p).id == p.id ? p.name : '${p.name} → ${active(p).name}',
          profile: p,
        ),
    ];
    final selected = await showDialog<_Destination>(
      context: context,
      builder: (_) => _Switcher(entries, avatar),
    );
    if (selected == null || !mounted || busy.isNotEmpty) return;
    if (selected.profile == null) {
      await openSubscription(selected.id == sharedWindow);
    } else {
      final p = find(selected.id);
      if (p == null || p.revision != selected.profile!.revision) {
        flash('配置已变化，请重新选择。');
        return;
      }
      await open(p);
    }
  }
}

class _Switcher extends StatefulWidget {
  final List<_Destination> entries;
  final Widget Function(Profile?) avatar;
  const _Switcher(this.entries, this.avatar);
  @override
  State<_Switcher> createState() => _SwitcherState();
}

class _SwitcherState extends State<_Switcher> {
  final scroll = ScrollController();
  final input = TextEditingController();
  late List<_Destination> entries = widget.entries;
  int selected = 0;
  double get height => 14 + MediaQuery.textScalerOf(context).scale(34);

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void filter(String raw) {
    final query = raw.trim().toLowerCase();
    setState(() {
      selected = 0;
      entries = widget.entries
          .where(
            (item) =>
                '${item.name} ${item.detail}'.toLowerCase().contains(query),
          )
          .toList();
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  KeyEventResult navigate(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent ||
        !input.value.composing.isCollapsed ||
        entries.isEmpty ||
        (key != LogicalKeyboardKey.arrowUp &&
            key != LogicalKeyboardKey.arrowDown)) {
      return KeyEventResult.ignored;
    }
    setState(
      () => selected =
          (selected + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) %
          entries.length,
    );
    if (scroll.hasClients) {
      final position = scroll.position;
      final top = height * selected + 6;
      if (top < position.pixels) {
        scroll.jumpTo(selected == 0 ? 0 : top);
      } else if (top + height > position.pixels + position.viewportDimension) {
        scroll.jumpTo(
          (top + height - position.viewportDimension).clamp(
            0.0,
            position.maxScrollExtent,
          ),
        );
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(24),
      constraints: const BoxConstraints(maxWidth: 410, maxHeight: 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
            child: Row(
              spacing: 10,
              children: [
                Icon(Icons.search_rounded, size: 20, color: accent),
                Expanded(
                  child: Focus(
                    onKeyEvent: navigate,
                    child: TextField(
                      controller: input,
                      autofocus: true,
                      style: label,
                      decoration: const InputDecoration(hintText: '搜索配置、分组或域名'),
                      onChanged: filter,
                      // Keep keyboard focus if Enter is pressed with no matches.
                      onEditingComplete: () {},
                      onSubmitted: (_) {
                        if (entries.isNotEmpty) {
                          Navigator.pop(context, entries[selected]);
                        }
                      },
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭快捷切换',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: entries.isEmpty
                ? Center(
                    heightFactor: 5,
                    child: Text(
                      '没有匹配的配置',
                      style: label.copyWith(color: theme.hintColor),
                    ),
                  )
                : ListView.builder(
                    controller: scroll,
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(6),
                    itemExtent: height,
                    itemCount: entries.length,
                    itemBuilder: (_, i) {
                      final item = entries[i];
                      return Semantics(
                        selected: selected == i,
                        child: Material(
                          color: selected == i
                              ? accent.withValues(alpha: .10)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => Navigator.pop(context, item),
                            canRequestFocus: false,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Row(
                                spacing: 10,
                                children: [
                                  SizedBox.square(
                                    dimension: 24,
                                    child: item.id == sharedWindow
                                        ? Icon(
                                            Icons.layers_rounded,
                                            color: accent,
                                            size: 20,
                                          )
                                        : FittedBox(
                                            child: widget.avatar(item.profile),
                                          ),
                                  ),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          item.name,
                                          style: label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (item.detail.isNotEmpty)
                                          Text(
                                            item.detail,
                                            style: small.copyWith(
                                              color: theme.hintColor,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (item.running)
                                    Text(
                                      '运行中',
                                      style: small.copyWith(color: green),
                                    ),
                                  if (i == selected)
                                    Icon(
                                      Icons.keyboard_return_rounded,
                                      size: 16,
                                      color: accent,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '↑ ↓  选择      Enter  打开      Esc  取消',
              style: small.copyWith(color: theme.hintColor),
            ),
          ),
        ],
      ),
    );
  }
}
