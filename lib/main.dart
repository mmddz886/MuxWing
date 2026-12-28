import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'connection.dart';
import 'compact_strip.dart';
import 'model.dart';
import 'windows.dart';

part 'editor.dart';
part 'history_panel.dart';

const blue = Color(0xff2d5ef0);
const green = Color(0xff1fb378);
const heading = TextStyle(
  fontSize: 18,
  fontWeight: FontWeight.w600,
  letterSpacing: -.35,
);
const gap = SizedBox(width: 10);
const space = SizedBox(height: 15);
const small = TextStyle(fontSize: 12);
const label = TextStyle(fontSize: 13, fontWeight: FontWeight.w500);
const inset = EdgeInsets.symmetric(horizontal: 24, vertical: 18);

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    Switcher(
      Platform.isWindows
          ? WindowsHost(args).call
          : (method, args) => channel.invokeMethod(method, args),
      fixedStage: Platform.isMacOS || Platform.isWindows,
    ),
  );
}

class Switcher extends StatefulWidget {
  final Backend backend;
  final bool fixedStage;
  const Switcher(this.backend, {super.key, this.fixedStage = false});
  @override
  State<Switcher> createState() => _SwitcherState();
}

class _SwitcherState extends State<Switcher> {
  final wide = ValueNotifier(false);
  @override
  void dispose() {
    wide.dispose();
    super.dispose();
  }

  // The desktop view normally stays 913 points wide. Limit the Navigator too, so dialogs
  // and popup menus stay inside the visible window when the drawer is shut.
  Widget viewport(BuildContext context, Widget? child) {
    final media = MediaQuery.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: wide,
      child: child,
      builder: (context, expanded, navigator) {
        final width = expanded
            ? media.size.width
            : media.size.width.clamp(0.0, 516.0);
        return Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: width,
            height: double.infinity,
            child: MediaQuery(
              data: media.copyWith(size: Size(width, media.size.height)),
              child: navigator!,
            ),
          ),
        );
      },
    );
  }

  ThemeData theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final surface = dark ? const Color(0xff25262a) : Colors.white;
    final scheme = ColorScheme.fromSeed(seedColor: blue, brightness: brightness)
        .copyWith(
          primary: dark ? const Color(0xff709eff) : blue,
          surface: surface,
        );
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: dark
          ? const Color(0xff1d1e22)
          : const Color(0xfff6f7fa),
      fontFamily: Platform.isWindows
          ? 'Microsoft YaHei UI'
          : '.AppleSystemUIFont',
      dividerColor: scheme.onSurface.withValues(alpha: .095),
      hintColor: scheme.onSurface.withValues(alpha: .57),
      splashFactory: NoSplash.splashFactory,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: TextStyle(fontSize: 13, color: scheme.onSurface),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintStyle: TextStyle(
          fontSize: 13,
          color: scheme.onSurface.withValues(alpha: .4),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        titleTextStyle: heading.copyWith(color: scheme.onSurface),
        contentTextStyle: TextStyle(
          fontSize: 13,
          height: 1.55,
          color: scheme.onSurface,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'MDCSwitcher',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    builder: widget.fixedStage ? viewport : null,
    home: Home(
      widget.backend,
      setWide: widget.fixedStage ? (value) => wide.value = value : null,
    ),
  );
}

enum Panel { edit, copy, clear }

class Home extends StatefulWidget {
  final Backend backend;
  final ValueChanged<bool>? setWide;
  const Home(this.backend, {super.key, this.setWide});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final query = TextEditingController(),
      name = TextEditingController(),
      secret = TextEditingController(),
      url = TextEditingController(),
      limit = TextEditingController(text: "90"),
      model = TextEditingController();
  final keyFocus = FocusNode(), nameFocus = FocusNode();
  final shortcutsFocus = FocusNode();
  final scroll = ScrollController();
  final strip = CompactStrip();
  Timer? timer, toast;
  Panel? panel;
  int transition = 0;
  bool opening = false, closing = false;
  Widget? preparedEditor;
  bool traceMotion = false;
  String previewSummary = '隔离预览';
  List<Profile> profiles = [];
  Map status = {}, extras = {};
  Profile base = Profile.blank();
  String? icon;
  bool compactOn = false, showStrip = true, resumeTask = false;
  bool responses = true,
      reveal = false,
      success = false,
      loaded = false,
      preview = false,
      refreshing = false;
  String error = '',
      notice = '',
      busy = '',
      note = '',
      stored = '',
      from = official,
      to = '';
  Set<String> selected = {};
  ConnectionCheck? probe;
  Uint8List? originalIcon;
  final symbols = <String, Uint8List>{};
  final profileImages = <String, MemoryImage>{};
  void pruneImages() {
    final used = {for (final profile in profiles) profile.icon, icon};
    profileImages.removeWhere((data, _) => !used.contains(data));
  }

  ThemeData get theme => Theme.of(context);
  Color get muted => theme.hintColor;
  Color get edge => theme.dividerColor;
  Color get accent => theme.colorScheme.primary;
  Color get fg => theme.colorScheme.onSurface;
  Color get surface => theme.colorScheme.surface;
  bool get dark => theme.brightness == Brightness.dark;
  bool get testing => probe != null;
  Profile? find(String id) => profiles.where((p) => p.id == id).firstOrNull;
  Map info(String id) => status[id] ?? {};
  bool occupied(String id) =>
      info(id)['pid'] != null || info(id)['occupied'] == true;
  Profile? get original => find(base.id);
  Profile get draft => Profile(
    id: base.id,
    revision: base.revision,
    name: name.text,
    url: url.text,
    model: model.text,
    responses: responses,
    compact: compactOn
        ? CompactOptions(
            threshold: int.tryParse(limit.text.trim()) ?? 0,
            overlay: showStrip,
            resume: resumeTask,
          )
        : null,
    icon: icon,
    keyID: base.keyID,
  );
  bool get dirty =>
      !closing &&
      panel == Panel.edit &&
      (jsonEncode(base) != jsonEncode(draft) || entered.isNotEmpty);
  String get entered => secret.text == stored ? '' : secret.text;
  Future<dynamic> call(String method, [Json args = const {}]) =>
      widget.backend(method, args);
  void update([VoidCallback? change]) {
    if (mounted) setState(change ?? () {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    keyFocus.addListener(() => update());
    channel.setMethodCallHandler((call) async {
      if (busy.isNotEmpty ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true) {
        return false;
      }
      if (call.method == 'canQuit') return await leave();
      if (call.method == 'close' && await leave()) {
        await close(immediate: true);
        await this.call('hide');
      }
      if (call.method == 'icon' && !testing) {
        if (panel == Panel.edit &&
            (icon != null || original != null) &&
            !await confirm('更换当前配置图标？', '只更新正在编辑的草稿，点击保存后才会生效。', '更换图标')) {
          return false;
        }
        if (closing || panel != Panel.edit) await edit();
        if (panel == Panel.edit) await choose(call.arguments);
      }
      if (call.method == 'exit' && await leave()) {
        if (profiles.any(
              (p) => info(p.id)['pid'] != null && active(p).bridge,
            ) &&
            !await confirm('退出兼容服务？', '转接中的窗口将停止响应。仅关闭窗口可保留连接。', '退出')) {
          return false;
        }
        await this.call('exit');
      }
    });
    load(first: true);
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (loaded && busy.isEmpty) refresh();
    });
  }

  @override
  void dispose() {
    strip.dispose();
    timer?.cancel();
    toast?.cancel();
    probe?.stop();
    channel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    for (final c in [name, secret, url, model, query, limit]) {
      c.dispose();
    }
    scroll.dispose();
    keyFocus.dispose();
    nameFocus.dispose();
    shortcutsFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) hideKey();
  }

  Future<void> load({bool first = false}) async {
    try {
      final data = await call('load');
      profiles = [for (final p in data['profiles']) Profile.from(p)];
      pruneImages();
      preview = data['preview'] == true;
      traceMotion = preview && data['traceMotion'] == true;
      extras = data['sources'] ?? {};
      error = data['warning'] ?? '';
      loaded = true;
      await refresh();
      if (first && mounted) {
        originalIcon = await call('officialIcon');
        if (widget.setWide != null &&
            transition == 0 &&
            (data['argument'] ?? '').isEmpty) {
          // Let the list render first, then lay out one empty form offstage.
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          if (transition == 0) preparedEditor = editor();
        }
        if ((data['argument'] ?? '').isNotEmpty) {
          await edit();
          await choose(data['argument']);
        }
      }
      for (final p in profiles) {
        if (p.icon != null) loadSymbol(p.icon!);
      }
    } catch (e) {
      error = message(e);
    }
    update();
  }

  Future<void> refresh() async {
    if (refreshing) return;
    refreshing = true;
    try {
      status = await call('poll');
      if (!preview) strip.sync(status, profiles);
    } catch (e) {
      error = message(e);
    } finally {
      refreshing = false;
    }
    update();
  }

  void flash(String text) {
    toast?.cancel();
    notice = text;
    toast = Timer(const Duration(seconds: 4), () => update(() => notice = ''));
    update();
  }

  Future<void> perform(
    String title,
    Future<void> Function() action, {
    bool inline = false,
  }) async {
    if (busy.isNotEmpty) return;
    update(() {
      busy = title;
      error = '';
      note = '';
    });
    try {
      await action();
    } catch (e) {
      if (inline && panel != null) {
        result(message(e));
      } else {
        error = message(e);
      }
    } finally {
      update(() => busy = '');
    }
  }

  Future<String?> ask(
    String title,
    String detail,
    List<String> actions, {
    bool danger = false,
  }) => showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      scrollable: true,
      title: Text(title),
      content: SelectableText(detail),
      actions: [
        button('取消', () => Navigator.pop(ctx)),
        for (final a in actions.reversed)
          button(
            a,
            () => Navigator.pop(ctx, a),
            primary: a == actions.first,
            danger: danger,
          ),
      ],
    ),
  );
  Future<bool> confirm(
    String title,
    String detail,
    String action, {
    bool danger = false,
  }) async => await ask(title, detail, [action], danger: danger) != null;
  Future<bool> leave() async =>
      !dirty ||
      await confirm('放弃还没保存的修改？', '继续后，当前面板中未保存的内容将丢失。', '放弃修改', danger: true);
  void reset() {
    probe?.stop();
    probe = null;
    icon = null;
    pruneImages();
    stored = '';
    reveal = false;
    secret.clear();
    note = '';
    shortcutsFocus.requestFocus();
    if (scroll.hasClients && scroll.offset != 0) scroll.jumpTo(0);
  }

  Future<void> movePanel(bool open, {bool immediate = false}) async {
    final serial = transition;
    final metrics = await call('panel', {
      'open': open,
      if (immediate) 'immediate': true,
      if (traceMotion) 'trace': true,
    });
    if (!traceMotion || serial != transition || metrics is! Map) return;
    debugPrint('panel $metrics');
    final duration = metrics['motionMs'], gap = metrics['maxGapMs'];
    if (duration is num && gap is num) {
      update(
        () => previewSummary =
            '预览 · ${open ? "展开" : "收起"} ${duration.round()}ms · 最长间隔 ${gap.toStringAsFixed(1)}ms',
      );
    }
  }

  Future<bool> show(Panel next) async {
    final serial = ++transition;
    final watch = traceMotion ? (Stopwatch()..start()) : null;
    final resize = panel == null || closing;
    preparedEditor = null;
    opening = true;
    widget.setWide?.call(true);
    update(() {
      closing = false;
      panel = next;
    });
    if (widget.setWide != null) {
      // Submit the final layout before the native window starts exposing the drawer.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || serial != transition) return false;
    }
    final prepared = watch?.elapsedMilliseconds;
    try {
      if (resize || widget.setWide != null) {
        await movePanel(true);
      }
    } finally {
      if (serial == transition) opening = false;
    }
    if (watch != null) {
      debugPrint(
        'panel prepare=${prepared}ms total=${watch.elapsedMilliseconds}ms',
      );
    }
    return mounted && serial == transition;
  }

  Future<void> close({bool immediate = false}) async {
    if (panel == null || (closing && !immediate)) return;
    final serial = ++transition;
    opening = false;
    hideKey();
    probe?.stop();
    probe = null;
    shortcutsFocus.requestFocus();
    update(() => closing = true);
    if (widget.setWide != null && !immediate) {
      // Finish the focus and text-input updates before the first resize.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || serial != transition) return;
    }
    await movePanel(false, immediate: immediate);
    // A second click can reverse the animation while the old reply is in flight.
    if (!mounted || serial != transition) return;
    reset();
    widget.setWide?.call(false);
    update(() {
      closing = false;
      panel = null;
    });
  }

  Future<void> cancel() async {
    if (await leave()) await close();
  }

  Future<void> remove(Profile p) async {
    if (!await confirm(
      '删除「${p.name}」配置？',
      '将删除配置及对应的本地密钥。聊天目录会保留，重新添加同名配置将创建新目录。',
      '删除配置',
      danger: true,
    )) {
      return;
    }
    await perform('正在删除配置…', () async {
      await call('delete', {'id': p.id});
      if (panel != Panel.edit || base.id == p.id) await close();
      query.clear();
      await load();
      flash('已删除「${p.name}」');
    }, inline: panel == Panel.edit && base.id == p.id);
  }

  Future<String> taskNotice(String id) async {
    final int? count = await call('turns', {'id': id});
    return count != null && count > 0
        ? '检测到 $count 个可能仍在运行的任务，建议等任务完成后再操作。'
        : '请确认该窗口的任务已完成，以免中断。';
  }

  Profile active(Profile p) => find(info(p.id)['active'] ?? '') ?? p;
  Future<void> open(Profile? owner, [Profile? next]) async {
    final id = owner?.id ?? official;
    final state = info(id);
    final p = owner == null ? null : next ?? active(owner);
    if (p != null && !p.hasKey) {
      await edit(p);
      return;
    }
    if (!await leave()) return;
    final pid = state['pid'] ?? 0;
    if (p != null) {
      final restart =
          pid != 0 && (p.id != state['active'] || state['stale'] == true);
      if (restart || pid == 0 && (p.url != state['last'] || p.id != id)) {
        final detail = [
          if (restart) '${await taskNotice(id)}仅重启「${owner!.name}」客户端。',
          if (p.id != id) '此窗口里的所有对话都会使用「${p.name}」，聊天目录保持不变。',
          '目标端点\n${p.url}\n\n继续聊天时，对话、代码、图片和工具结果可能发送给该服务商。请确认你信任这个地址。',
        ].join('\n\n');
        if (!await confirm(
          '使用「${p.name}」打开 Codex？',
          detail,
          restart ? '切换并重启' : '信任并打开',
        )) {
          return;
        }
      }
    }
    await perform('正在打开${p?.name ?? "官方订阅"}…', () async {
      await call('launch', {'id': id, 'active': p?.id, 'pid': pid});
      await close(immediate: true);
      await refresh();
      await call('hide');
    });
  }

  Future<void> quit(Profile p) async {
    final pid = info(p.id)['pid'];
    if (!await confirm(
      '退出「${p.name}」客户端？',
      '${await taskNotice(p.id)}其他窗口继续运行，保留本地聊天。',
      '退出此客户端',
      danger: true,
    )) {
      return;
    }
    await perform('正在退出客户端…', () async {
      await call('quit', {'id': p.id, 'pid': pid});
      await refresh();
      flash('已退出「${p.name}」');
    });
  }

  Widget menu(Profile p) {
    final state = info(p.id), current = active(p);
    final others = profiles.where(
      (v) => v.hasKey && v.id != current.id && v.id != p.id,
    );
    PopupMenuEntry<String> item(
      String id,
      String title,
      IconData icon, {
      bool danger = false,
    }) => PopupMenuItem(
      value: id,
      height: 34,
      child: Row(
        children: [
          Icon(icon, size: 16, color: danger ? Colors.red : muted),
          gap,
          Expanded(
            child: Text(
              title,
              style: label.copyWith(color: danger ? Colors.red : fg),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    return PopupMenuButton<String>(
      constraints: const BoxConstraints.tightFor(width: 212),
      tooltip: '管理${p.name}',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      itemBuilder: (_) => [
        if (state['pid'] != null) ...[
          item(
            'open',
            state['stale'] == true ? '重启此客户端…' : '回到此窗口',
            Icons.open_in_new,
          ),
          item('quit', '退出此客户端…', Icons.power_settings_new),
          const PopupMenuDivider(),
        ],
        if (current.id != p.id) item('own', '切回本配置…', Icons.undo),
        if (others.isNotEmpty) item('switch', '换 API 续聊', Icons.swap_horiz),
        item('copy', '导入聊天到此窗口…', Icons.save_alt),
        const PopupMenuDivider(),
        item('edit', '编辑配置', Icons.edit_outlined),
        const PopupMenuDivider(),
        item('clear', '删除所有聊天记录…', Icons.delete_outline, danger: true),
        item('remove', '删除配置…', Icons.delete_outline, danger: true),
      ],
      onSelected: (id) async {
        switch (id) {
          case 'open':
            await open(p);
          case 'own':
            await open(p, p);
          case 'switch':
            final choice = await showDialog<Profile>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('换 API 续聊', style: heading),
                children: [
                  for (final v in others)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, v),
                      child: Text(v.name),
                    ),
                ],
              ),
            );
            if (choice != null) await open(p, choice);
          case 'quit':
            await quit(p);
          case 'edit':
            await edit(p);
          case 'remove':
            await remove(p);
          case 'copy':
            await history(false, p);
          case 'clear':
            await history(true, p);
        }
      },
      child: const SizedBox.square(
        dimension: 30,
        child: Icon(Icons.more_horiz, size: 20),
      ),
    );
  }

  Widget button(
    String text,
    VoidCallback? tap, {
    bool primary = false,
    bool link = false,
    bool danger = false,
    IconData? icon,
    Color? tint,
  }) {
    final color = danger
        ? Colors.red
        : tint ??
              (primary
                  ? blue
                  : link
                  ? accent
                  : fg);
    return TextButton(
      onPressed: tap,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.standard,
        padding: EdgeInsets.symmetric(horizontal: link ? 0 : 14),
        minimumSize: Size(link ? 0 : 66, 32),
        maximumSize: const Size(double.infinity, 32),
        foregroundColor: primary ? Colors.white : color,
        disabledForegroundColor: primary ? Colors.white70 : muted,
        disabledBackgroundColor: primary ? color.withValues(alpha: .4) : null,
        backgroundColor: primary
            ? color
            : link
            ? Colors.transparent
            : fg.withValues(alpha: dark ? .09 : .045),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
          side: primary || link
              ? BorderSide.none
              : BorderSide(color: edge, width: .7),
        ),
        textStyle: label,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 5,
        children: [
          if (icon != null) Icon(icon, size: 16),
          Text(text, maxLines: 1),
        ],
      ),
    );
  }

  Widget bar(List<Widget> children, {bool bottom = false}) => Container(
    height: bottom ? 62 : 64,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(
        bottom: bottom ? BorderSide.none : BorderSide(color: edge, width: 0),
        top: bottom ? BorderSide(color: edge, width: 0) : BorderSide.none,
      ),
    ),
    child: Row(spacing: 10, children: children),
  );
  Widget section(List<Widget> children) => Material(
    color: dark ? Colors.white.withValues(alpha: .065) : Colors.white,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: edge, width: .7),
    ),
    child: Column(children: children),
  );
  Widget title(String text, [int count = 0]) => Padding(
    padding: const EdgeInsets.only(bottom: 9),
    child: SizedBox(
      height: 18,
      child: Row(
        spacing: 6,
        children: [
          Text(text, style: label.copyWith(fontWeight: FontWeight.w600)),
          if (count > 0) Text('$count', style: small.copyWith(color: muted)),
        ],
      ),
    ),
  );
  String memory(int bytes) => bytes >= 1073741824
      ? '${(bytes / 1073741824).toStringAsFixed(2)} GiB'
      : '${(bytes / 1048576).round()} MiB';
  Widget row({Profile? p, bool add = false}) {
    final s = info(p?.id ?? official);
    final running = s['pid'] != null, stale = s['stale'] == true;
    final activeP = p == null ? null : active(p);
    final text = add ? '添加 API 配置' : p?.name ?? '官方订阅';
    final sub = add
        ? '使用自己的密钥和模型开启独立窗口'
        : p == null
        ? '使用原版账号和聊天记录'
        : activeP!.id != p.id
        ? '正使用 ${activeP.name} · ${activeP.effective}'
        : '${Uri.parse(p.url).host}  ·  ${p.effective}';
    final missing = p != null && !p.hasKey;
    final selected =
        panel == Panel.edit &&
        !closing &&
        (add ? original == null : p?.id == base.id);
    final highlight = accent.withValues(alpha: dark ? .15 : .075);
    return Ink(
      color: selected ? highlight : null,
      height: 70,
      child: InkWell(
        onTap: () => add ? edit() : open(p),
        hoverColor: selected ? Colors.transparent : highlight,
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: add
                    ? ''
                    : '$text\n$sub${p == null ? "" : "\n${p.url}"}',
                waitDuration: const Duration(milliseconds: 750),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    spacing: 12,
                    children: [
                      if (add)
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: blue.withValues(alpha: .09),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.add, color: accent, size: 20),
                        )
                      else
                        avatar(p),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            Text(
                              text,
                              style: label.copyWith(fontSize: 14, height: 1.29),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              sub,
                              style: small.copyWith(color: muted, height: 1.33),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (add)
                        Icon(Icons.chevron_right, size: 18, color: muted)
                      else if (!running)
                        Text(
                          missing ? '设置密钥' : '打开',
                          style: small.copyWith(
                            color: missing ? accent : muted,
                          ),
                        )
                      else
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          spacing: 4,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 5,
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 6,
                                  color: stale ? Colors.orange : green,
                                ),
                                Text(stale ? '待重启' : '运行中', style: small),
                              ],
                            ),
                            if ((s['bytes'] ?? 0) > 0)
                              Text(
                                memory(s['bytes']),
                                style: TextStyle(fontSize: 11, color: muted),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (p != null) ...[
              Semantics(
                container: true,
                button: true,
                label: '管理${p.name}',
                child: menu(p),
              ),
              gap,
            ],
          ],
        ),
      ),
    );
  }

  Widget list() {
    final q = query.text.toLowerCase();
    final visible = profiles
        .where(
          (p) => [
            p.name,
            p.url,
            p.effective,
          ].any((v) => v.toLowerCase().contains(q)),
        )
        .toList();
    final running = status.values.where((s) => s['pid'] != null);
    final total = running.fold<int>(
      0,
      (sum, s) => sum + (s['bytes'] as int? ?? 0),
    );
    final summary = notice.isNotEmpty
        ? notice
        : preview
        ? previewSummary
        : running.isEmpty
        ? '密钥保存在切换器的本地配置目录'
        : '${running.length} 个客户端运行中${total > 0 ? " · 约 ${memory(total)}" : ""}';
    return Column(
      children: [
        bar([
          SizedBox.square(
            dimension: 32,
            child: OverflowBox(
              maxWidth: 38,
              maxHeight: 38,
              child: Image.asset('assets/switcher.png'),
            ),
          ),
          const Expanded(
            child: Text(
              'MDCSwitcher',
              style: heading,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          button(
            '新增配置',
            loaded ? () => edit() : null,
            primary: true,
            icon: Icons.add,
          ),
        ]),
        Expanded(
          child: ListView(
            padding: inset,
            children: [
              title('本机客户端'),
              section([row()]),
              const SizedBox(height: 22),
              title('API 配置', profiles.length),
              if (profiles.length >= 5 || q.isNotEmpty)
                Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: .05),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    spacing: 7,
                    children: [
                      Icon(Icons.search, color: muted, size: 17),
                      Expanded(
                        child: TextField(
                          controller: query,
                          onChanged: (_) => update(),
                          style: label,
                          decoration: const InputDecoration(
                            hintText: '搜索名称、端点或模型',
                          ),
                        ),
                      ),
                      if (q.isNotEmpty)
                        InkWell(
                          onTap: () => update(query.clear),
                          child: Icon(Icons.cancel, size: 16, color: muted),
                        ),
                    ],
                  ),
                ),
              if (!loaded)
                Center(child: button('重新加载', () => load(first: true)))
              else if (profiles.isEmpty)
                section([row(add: true)])
              else if (visible.isEmpty)
                const Center(child: Text('没有匹配的配置', style: small))
              else
                section([
                  for (final p in visible) ...[
                    if (p != visible.first)
                      Divider(
                        height: 1,
                        thickness: .6,
                        indent: 62,
                        color: edge,
                      ),
                    row(p: p),
                  ],
                ]),
              if (profiles.length < 2)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '各窗口可同时运行，聊天记录分开保存。',
                    style: small.copyWith(color: muted),
                  ),
                ),
            ],
          ),
        ),
        if (error.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 0, 24, 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              spacing: 8,
              children: [
                const Icon(
                  Icons.warning_rounded,
                  color: Colors.orange,
                  size: 16,
                ),
                Expanded(
                  child: SelectableText(error, style: small, maxLines: 4),
                ),
                InkWell(
                  onTap: () => update(() => error = ''),
                  child: const Icon(Icons.close, size: 16),
                ),
              ],
            ),
          ),
        bar([
          button(
            '导入聊天',
            () => history(false),
            link: true,
            tint: fg,
            icon: Icons.save_alt,
          ),
          button(
            '删除聊天',
            () => history(true),
            link: true,
            tint: fg,
            icon: Icons.delete_outline,
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: 5,
              children: [
                Icon(
                  notice.isNotEmpty
                      ? Icons.check_circle
                      : running.isEmpty
                      ? Icons.lock_outline
                      : Icons.memory,
                  size: 15,
                  color: notice.isEmpty ? muted : green,
                ),
                Flexible(
                  child: Tooltip(
                    message: summary,
                    child: Text(
                      summary,
                      style: small.copyWith(color: muted),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ], bottom: true),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        SingleActivator(
          LogicalKeyboardKey.keyN,
          meta: Platform.isMacOS,
          control: !Platform.isMacOS,
        ): () {
          if (!testing && busy.isEmpty && loaded) edit();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (panel != null && busy.isEmpty) cancel();
        },
        SingleActivator(
          LogicalKeyboardKey.keyS,
          meta: Platform.isMacOS,
          control: !Platform.isMacOS,
        ): () {
          if (!closing && panel == Panel.edit && !testing && busy.isEmpty) {
            save();
          }
        },
      },
      child: Focus(
        focusNode: shortcutsFocus,
        autofocus: true,
        child: Scaffold(
          body: DefaultTextStyle.merge(
            style: label.copyWith(fontWeight: FontWeight.normal, color: fg),
            child: Stack(
              children: [
                ExcludeFocus(
                  excluding: busy.isNotEmpty,
                  child: AbsorbPointer(
                    absorbing: busy.isNotEmpty,
                    child: LayoutBuilder(
                      builder: (_, size) {
                        final split = panel != null && size.maxWidth >= 795;
                        // Fractional Windows DPI can round the native stage by a pixel.
                        final drawerWidth = split && widget.setWide != null
                            ? size.maxWidth - 516
                            : 397.0;
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            Positioned(
                              left: 0,
                              top: 0,
                              bottom: 0,
                              right: split ? drawerWidth : 0,
                              child: Offstage(
                                offstage: panel != null && !split,
                                child: Semantics(
                                  container: true,
                                  explicitChildNodes: true,
                                  child: IgnorePointer(
                                    ignoring: testing,
                                    child: list(),
                                  ),
                                ),
                              ),
                            ),
                            if (panel != null || preparedEditor != null)
                              Positioned(
                                right: 0,
                                top: 0,
                                bottom: 0,
                                width: split || preparedEditor != null
                                    ? drawerWidth
                                    : size.maxWidth,
                                child: Offstage(
                                  offstage: panel == null,
                                  child: TickerMode(
                                    enabled: panel != null,
                                    child: Semantics(
                                      container: true,
                                      explicitChildNodes: true,
                                      key: ValueKey(panel ?? Panel.edit),
                                      child: ExcludeFocus(
                                        excluding: closing || panel == null,
                                        child: IgnorePointer(
                                          ignoring: closing,
                                          child: Container(
                                            decoration: BoxDecoration(
                                              color: surface,
                                              border: Border(
                                                left: BorderSide(
                                                  color: edge,
                                                  width: 1,
                                                ),
                                              ),
                                            ),
                                            child: Material(
                                              color: Colors.transparent,
                                              child:
                                                  preparedEditor ??
                                                  (panel == Panel.edit
                                                      ? editor()
                                                      : historyPanel()),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                if (busy.isNotEmpty) ...[
                  const Positioned.fill(
                    child: ColoredBox(color: Color(0x18000000)),
                  ),
                  Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(22),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 12,
                          children: [
                            const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            Flexible(
                              child: Semantics(
                                liveRegion: true,
                                child: Text(busy, style: label),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
