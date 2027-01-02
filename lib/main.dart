import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show HitTestResult, RenderMetaData;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'compatibility.dart';
import 'shared.dart';
import 'connection.dart';
import 'compression.dart';
import 'model.dart';
import 'desktop_features.dart';
import 'model_cache.dart';
import 'windows.dart';
import 'profile_backup.dart';
import 'usage.dart';
import 'official_quota.dart';
import 'speed_test.dart';
import 'diagnostics.dart' as diagnostic;

part 'editor.dart';
part 'model_panel.dart';
part 'compression_panel.dart';
part 'shared_panel.dart';
part 'history_panel.dart';
part 'tools_panel.dart';
part 'tray.dart';
part 'desktop_panel.dart';
part 'backup_panel.dart';
part 'metrics_panel.dart';
part 'settings_workspace.dart';
part 'home_workspace.dart';
part 'diagnostics_panel.dart';

const blue = Color(0xff2d5ef0);
const green = Color(0xff1fb378);
const heading = TextStyle(
  fontSize: 18,
  fontWeight: FontWeight.w600,
  letterSpacing: -.35,
  height: 24 / 18,
  leadingDistribution: TextLeadingDistribution.even,
);
const gap = SizedBox(width: 10);
const space = SizedBox(height: 15);
const small = TextStyle(
  fontSize: 12,
  height: 16 / 12,
  leadingDistribution: TextLeadingDistribution.even,
  letterSpacing: 0,
  fontFeatures: [ui.FontFeature.tabularFigures()],
);
const label = TextStyle(
  fontSize: 13,
  height: 18 / 13,
  leadingDistribution: TextLeadingDistribution.even,
  letterSpacing: 0,
  fontWeight: FontWeight.w500,
);
const _rowHeight = 36.0;
const _iconSize = 24.0;
const _nameInset = 12 + _iconSize + 10;
const _actionWidth = 42.0;
const inset = EdgeInsets.fromLTRB(24, 19, 24, 18);

// Keep the entire row tappable while the desktop check mark stays compact.
Widget _selectionBox(bool checked, VoidCallback? toggle) => SizedBox.square(
  dimension: Checkbox.width,
  child: Transform.scale(
    scale: 16 / Checkbox.width,
    transformHitTests: false,
    child: Checkbox(
      value: checked,
      onChanged: toggle == null ? null : (_) => toggle(),
    ),
  ),
);

void main(List<String> args) {
  final diagnostics = diagnostic.DiagnosticsLog.shared;
  diagnostics.setVersion(appVersion);
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      final present = FlutterError.onError;
      FlutterError.onError = (details) {
        diagnostics.record(
          'flutter.framework',
          error: details.exception,
          stackTrace: details.stack,
        );
        present?.call(details);
      };
      ui.PlatformDispatcher.instance.onError = (error, stack) {
        diagnostics.record('dart.platform', error: error, stackTrace: stack);
        return true;
      };
      final Backend host = Platform.isWindows
          ? WindowsHost(args).call
          : (method, args) => channel.invokeMethod(method, args);
      try {
        final root = await host('diagnosticsRoot', {});
        if (root is String && root.isNotEmpty) {
          await diagnostics.initialize(root, version: appVersion);
        }
      } catch (error, stack) {
        diagnostics.record(
          'app.initializeDiagnostics',
          error: error,
          stackTrace: stack,
        );
      }
      diagnostics.record('app.start', level: diagnostic.DiagnosticLevel.info);
      runApp(
        MuxWing(
          (method, args) {
            if (method == 'sharedQuota') {
              return readSharedQuota(
                args['root'] as String,
                () async => await host('catalogCli', {}) as String,
              );
            }
            return host(method, args);
          },
          nativeDesktop: true,
          fixedStage: Platform.isMacOS || Platform.isWindows,
        ),
      );
    },
    (error, stack) =>
        diagnostics.record('dart.uncaught', error: error, stackTrace: stack),
  );
}

class MuxWing extends StatefulWidget {
  final Backend backend;
  final bool fixedStage, nativeDesktop;
  const MuxWing(
    this.backend, {
    super.key,
    this.fixedStage = false,
    this.nativeDesktop = false,
  });
  @override
  State<MuxWing> createState() => _MuxWingState();
}

class _MuxWingState extends State<MuxWing> {
  final wide = ValueNotifier(true);
  ThemeMode mode = ThemeMode.system;

  @override
  void dispose() {
    wide.dispose();
    super.dispose();
  }

  // The launcher and settings both use the current native client area.
  Widget viewport(BuildContext context, Widget? child) {
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: ValueListenableBuilder<bool>(
        valueListenable: wide,
        child: child,
        builder: (context, expanded, navigator) {
          final width = media.size.width;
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
      ),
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
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return BorderSide.none;
          final highlight =
              states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused);
          return BorderSide(
            color: highlight
                ? scheme.primary
                : dark
                ? const Color(0xff81858f)
                : const Color(0xffa6abb6),
            width: 1.25,
          );
        }),
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (!states.contains(WidgetState.selected)) {
            return dark ? const Color(0xff32343a) : Colors.white;
          }
          return dark ? const Color(0xff4778f5) : blue;
        }),
        checkColor: const WidgetStatePropertyAll(Colors.white),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? scheme.primary.withValues(alpha: .18)
              : Colors.transparent,
        ),
        splashRadius: 15,
      ),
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
    title: 'MuxWing',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    themeMode: mode,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    builder: widget.fixedStage ? viewport : null,
    home: Home(
      widget.backend,
      nativeDesktop: widget.nativeDesktop,
      onTheme: (next) {
        if (mode != next) setState(() => mode = next);
      },
      setWide: widget.fixedStage ? (value) => wide.value = value : null,
    ),
  );
}

enum Panel {
  edit,
  models,
  copy,
  batchDelete,
  groups,
  backup,
  speed,
  usage,
  settings,
  health,
}

class Home extends StatefulWidget {
  final Backend backend;
  final ValueChanged<bool>? setWide;
  final bool nativeDesktop;
  final ValueChanged<ThemeMode>? onTheme;
  const Home(
    this.backend, {
    super.key,
    this.setWide,
    this.onTheme,
    this.nativeDesktop = false,
  });
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final query = TextEditingController(),
      name = TextEditingController(),
      secret = TextEditingController(),
      url = TextEditingController();
  final keyFocus = FocusNode(), nameFocus = FocusNode();
  final shortcutsFocus = FocusNode();
  final scroll = ScrollController();
  bool fitsWindow = true, homeModelsOnly = false;
  _SettingsPage settingsPage = _SettingsPage.general;
  bool exportingDiagnostics = false;
  String diagnosticsNote = '';
  bool diagnosticsFailed = false;
  final reportedCompressionErrors = <String, String>{};
  String? compressionRoot, selectedProgress;
  final organizer = Organizer();
  DesktopStore? desktopStore;
  DesktopSettings prefs = const DesktopSettings();
  final health = HealthMonitor();
  Timer? healthTimer;
  HttpClient? updateClient;
  ReleaseInfo? release;
  String settingsError = '', updateStatus = '', loginState = '';
  bool changingLogin = false;
  String groupFilter = '';
  EdgeDraggingAutoScroller? groupScroller;
  DragTargetDetails<Object>? groupPointer;
  final groupDrop = ValueNotifier<_GroupDrop?>(null);
  bool showAllGroups = false;
  final toolSelection = <String>{};
  ProfileBackup? incoming;
  bool fromRestorePoint = false;
  bool restoreEmptyGroups = false;
  bool backupWithKeys = true;
  String toolNote = '';
  bool toolFailed = false;
  final speedResults = <String, SpeedResult>{};
  final speedChoices = <String, List<String>>{};
  final speedErrors = <String, String>{}, speedModels = <String, String>{};
  String? measuring;
  SpeedTest? speedProbe;
  int speedRun = 0;
  UsageReport? report;
  Pricing pricing = Pricing();
  int period = 0;
  bool scanning = false;
  CompressionPolicy? compression;
  Future<void> compressionSave = Future<void>.value();
  bool compressionDetails = false, compressionCustom = false;
  int compressionFieldsRevision = 0,
      compressionInputRevision = 0,
      compressionSelectionRevision = 0;
  List<ProgressRow> progress = [];
  String compressionHint = '等待 API 会话';
  final pendingCompression = <String, int>{};
  SharedHub? hub;
  OfficialQuota? quota;
  Future<void>? quotaPending;
  DateTime? quotaChecked;
  bool preferredApiOnly = false;
  Timer? timer, toast;
  Panel? panel;
  int transition = 0;
  bool opening = false, closing = false;
  bool openedFromSettings = false;
  bool traceMotion = false;
  String? traySnapshot;
  bool trayBusy = false, trayNeedsWindow = false;
  String previewSummary = '隔离预览';
  List<Profile> profiles = [];
  // Reordering the UI must not change the provider order used for routing.
  List<Profile> displayProfiles = [];
  Map status = {};
  Map<String, String> extras = {};
  bool? desktopAvailable;
  Future<void>? desktopProbe;
  Profile base = Profile.blank();
  String? icon;
  bool responses = true,
      fastMode = false,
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
  ConnectionCheck? probe, modelProbe;
  ModelCache? get modelCache =>
      compressionRoot == null ? null : ModelCache(compressionRoot!);
  ModelList? modelList;
  final modelCounts = <String, ModelCount?>{};
  final modelQuery = TextEditingController();
  String modelError = '';
  bool loadingModels = false;
  final previewModels = <String, ModelList>{};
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
    model: base.model,
    responses: responses,
    fastMode: fastMode,
    compact: base.compact,
    icon: icon,
    keyID: base.keyID,
  );
  bool get dirty =>
      !closing &&
      panel == Panel.edit &&
      (jsonEncode(base) != jsonEncode(draft) || entered.isNotEmpty);
  String get entered => secret.text == stored ? '' : secret.text;
  Future<dynamic> call(String method, [Json args = const {}]) async {
    final diagnostics = diagnostic.DiagnosticsLog.shared;
    if (args['key'] case String key when key.isNotEmpty) {
      diagnostics.registerSecrets([key]);
    }
    try {
      final value = await widget.backend(method, args);
      if (method == 'resolve' && value is String) {
        diagnostics.registerSecrets([value]);
      }
      return value;
    } catch (error, stack) {
      recordFailure('backend.$method', error, stack);
      rethrow;
    }
  }

  void recordFailure(String operation, Object error, StackTrace stack) =>
      diagnostic.DiagnosticsLog.shared.record(
        operation,
        error: error,
        stackTrace: stack,
        context: {'panel': panel?.name ?? 'home'},
      );
  void update([VoidCallback? change]) {
    if (mounted) setState(change ?? () {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    keyFocus.addListener(() => update());
    channel.setMethodCallHandler((call) async {
      if (!mounted) return false;
      // Resize events also apply while a modal route or progress overlay is up.
      if (call.method == 'fitWindow') {
        update(() => fitsWindow = call.arguments == true);
        widget.setWide?.call(fitsWindow || panel != null);
        return true;
      }
      // AppKit owns the quit prompt, including when Flutter is offscreen.
      if (call.method == 'quitStatus') {
        return {
          'busy': busy,
          'dirty': dirty,
          'dialog': ModalRoute.of(context)?.isCurrent != true,
        };
      }
      if (busy.isNotEmpty || ModalRoute.of(context)?.isCurrent != true) {
        if (call.method == 'trayAction') await this.call('reveal');
        return false;
      }
      if (call.method == 'trayAction' && call.arguments is String) {
        await runTray(call.arguments as String);
        return true;
      }
      final quitOnClose = call.method == 'close' && !prefs.background;
      if (quitOnClose && Platform.isMacOS) {
        await this.call('requestQuit');
        return true;
      }
      if (call.method == 'close' && !quitOnClose && await leave()) {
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
      if ((call.method == 'exit' || quitOnClose) && await leave()) {
        if ((hub != null ||
                profiles.any(
                  (p) => info(p.id)['pid'] != null && active(p).bridge,
                )) &&
            !await confirm('退出兼容服务？', '转接中的窗口将停止响应。可在设置中开启关闭窗口后继续运行。', '退出')) {
          return false;
        }
        await this.call('exit');
      }
    });
    load(first: true);
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (loaded && busy.isEmpty) {
        refresh();
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          refreshQuota();
        }
      }
    });
  }

  @override
  void dispose() {
    healthTimer?.cancel();
    health.dispose();
    updateClient?.close(force: true);
    hub?.stop();
    speedProbe?.stop();
    timer?.cancel();
    toast?.cancel();
    probe?.stop();
    modelProbe?.stop();
    channel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    for (final c in [name, secret, url, query, modelQuery]) {
      c.dispose();
    }
    stopGroupScroll();
    groupDrop.dispose();
    scroll.dispose();
    keyFocus.dispose();
    nameFocus.dispose();
    shortcutsFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      hideKey();
    } else if (loaded && busy.isEmpty) {
      refresh();
      if (desktopAvailable != true) checkDesktop();
      refreshQuota(maxAge: const Duration(seconds: 30));
      if (panel == Panel.settings) readLogin();
    }
  }

  Future<void> checkDesktop() =>
      desktopProbe ??= detectDesktop().whenComplete(() => desktopProbe = null);

  Future<void> detectDesktop() async {
    final wasMissing = desktopAvailable == false;
    try {
      final found = preview || await call('desktopAvailable') != false;
      update(() => desktopAvailable = found);
      if (mounted && found) refreshQuota();
      if (found && wasMissing && mounted) {
        final icon = await call('officialIcon');
        update(() => originalIcon = icon);
      }
    } on PlatformException {
      // An unavailable platform channel does not establish that Codex is missing.
      update(() => desktopAvailable ??= true);
    }
  }

  Future<void> openSubscription(bool shared, {bool? apiOnly}) async {
    if (busy.isNotEmpty || !loaded) return;
    final id = shared ? sharedWindow : official;
    if (info(id)['pid'] == null && desktopAvailable != true) {
      await perform('正在检测 Codex…', checkDesktop);
      if (!mounted || busy.isNotEmpty) return;
      if (desktopAvailable == false) {
        if (trayNeedsWindow) await revealForTray();
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('未检测到 Codex'),
            content: Text(
              Platform.isMacOS
                  ? '请先将 Codex 桌面客户端安装到「应用程序」，再点击订阅入口重新检测。'
                  : '请先安装官方 Codex 桌面客户端，再点击订阅入口重新检测。已安装时，请检查安装位置和数字签名。',
            ),
            actions: [button('知道了', () => Navigator.pop(ctx), primary: true)],
          ),
        );
        return;
      }
    }
    if (shared) {
      await openShared(apiOnly: apiOnly);
    } else {
      await open(null);
    }
  }

  Future<void> load({bool first = false}) async {
    try {
      final data = await call('load');
      if (first && mounted && data['fitWindow'] == true) {
        fitsWindow = true;
        widget.setWide?.call(true);
      }
      profiles = [for (final p in data['profiles']) Profile.from(p)];
      compressionRoot = data['compressionRoot'];
      displayProfiles = compressionRoot == null
          ? profiles
          : organizer.orderedProfiles(compressionRoot!, profiles);
      String? groupError;
      if (compressionRoot != null) {
        try {
          organizer.load(compressionRoot!);
        } catch (error, stack) {
          recordFailure('profiles.loadGroups', error, stack);
          groupError =
              '无法读取分组，已暂停 API 启动、聚合接入和测速。请检查 profile-groups.json 并重开应用，原文件已保留。';
        }
      }
      if (!groups.contains(groupFilter)) groupFilter = '';
      String? compressionError;
      if (compressionRoot != null) {
        try {
          compression = CompressionPolicy.load(compressionRoot!);
        } catch (error, stack) {
          recordFailure('compression.loadSettings', error, stack);
          compression = const CompressionPolicy(false);
          compressionError = '压缩设置无法读取，已暂停自动压缩。请重新保存压缩设置。';
        }
      }
      pruneImages();
      preview = data['preview'] == true;
      final cache = modelCache;
      modelCounts.clear();
      for (final p in profiles) {
        modelCounts[p.id] = preview
            ? previewModels[p.id]?.count
            : cache?.countHint(p);
      }
      traceMotion = preview && data['traceMotion'] == true;
      extras = Map<String, String>.from(data['sources'] ?? {});
      error = compressionError ?? groupError ?? data['warning'] ?? '';
      loaded = true;
      if (first && mounted) {
        setupDesktop();
        checkDesktop();
      }
      syncHealth();
      await refresh();
      if (first && mounted) {
        originalIcon = await call('officialIcon');
        if ((data['argument'] ?? '').isNotEmpty) {
          await edit();
          await choose(data['argument']);
        }
      }
      for (final p in profiles) {
        if (p.icon != null) loadSymbol(p.icon!);
      }
    } catch (e, stack) {
      recordFailure('profiles.load', e, stack);
      error = message(e);
    }
    update();
  }

  Future<void> refresh() async {
    if (refreshing) return;
    refreshing = true;
    try {
      status = await call('poll');
      if (hub != null && info(sharedWindow)['compactRun'] != hub!.run) {
        hub!.stop();
        hub = null;
      }
      if (!preview) {
        pendingCompression.removeWhere((key, pid) => info(key)['pid'] != pid);
        progress = await compressionProgress(status, {
          for (final p in profiles) p.id: p.name,
          for (final p in profiles) providerId(p): p.name,
        }, report: (v) => compressionHint = v);
      }
    } catch (e, stack) {
      recordFailure('runtime.refresh', e, stack);
      error = message(e);
    } finally {
      refreshing = false;
    }
    update();
    unawaited(syncTray());
  }

  void flash(String text) {
    if (trayNeedsWindow) unawaited(revealForTray());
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
    } catch (e, stack) {
      recordFailure('ui.perform', e, stack);
      if (inline && panel != null) {
        result(message(e));
      } else {
        error = message(e);
        await revealForTray();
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
  }) async {
    if (trayNeedsWindow) await revealForTray();
    if (!mounted) return null;
    return showDialog<String>(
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
  }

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
    stopGroupScroll();
    stopSpeed();
    speedChoices.clear();
    toolSelection.clear();
    incoming = null;
    fromRestorePoint = false;
    toolNote = '';
    toolFailed = false;
    restoreEmptyGroups = false;
    backupWithKeys = true;
    scanning = false;
    modelProbe?.stop();
    modelProbe = null;
    modelList = null;
    modelQuery.clear();
    modelError = '';
    loadingModels = false;
    probe?.stop();
    probe = null;
    icon = null;
    fastMode = false;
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

  Future<bool> show(Panel next, {bool keepSettingsParent = false}) async {
    if (trayNeedsWindow) await revealForTray();
    if (!mounted) return false;
    final serial = ++transition;
    final watch = traceMotion ? (Stopwatch()..start()) : null;
    final resize = panel == null || closing;
    opening = true;
    widget.setWide?.call(true);
    update(() {
      openedFromSettings = next != Panel.settings;
      if (next == Panel.edit || next == Panel.models) {
        settingsPage = _SettingsPage.profiles;
      }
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
    if (openedFromSettings && !immediate) {
      reset();
      if (await show(Panel.settings)) await readLogin();
      return;
    }
    final serial = ++transition;
    opening = false;
    hideKey();
    stopSpeed();
    modelProbe?.stop();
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
    widget.setWide?.call(fitsWindow);
    update(() {
      closing = false;
      openedFromSettings = false;
      panel = null;
    });
  }

  Future<void> cancel() async {
    if (await leave()) await close();
  }

  Future<void> returnHome() async {
    if (busy.isNotEmpty || !await leave() || !mounted) return;
    await close(immediate: true);
  }

  Future<String> taskNotice(String id) async {
    final int? count = await call('turns', {'id': id});
    return count != null && count > 0
        ? '检测到 $count 个可能仍在运行的任务，建议等任务完成后再操作。'
        : '请确认该窗口的任务已完成，以免中断。';
  }

  Profile active(Profile p) => find(info(p.id)['active'] ?? '') ?? p;
  bool groupsReady() {
    try {
      if (compressionRoot != null) organizer.requireCurrent(compressionRoot!);
      return true;
    } catch (e, stack) {
      recordFailure('profiles.verifyGroups', e, stack);
      flash(message(e));
      return false;
    }
  }

  Future<void> open(Profile? owner) async {
    final id = owner?.id ?? official;
    final state = info(id);
    final p = owner == null ? null : active(owner);
    final editing = panel == Panel.edit && !closing;
    if (p != null &&
        (state['pid'] == null || state['stale'] == true) &&
        !groupsReady()) {
      return;
    }
    if (p != null && !p.hasKey) {
      if (editing) {
        flash('请先为「${p.name}」保存 API Key');
        return;
      }
      await edit(p);
      return;
    }
    if (p != null &&
        (state['pid'] == null || state['stale'] == true) &&
        !(preview
            ? previewModels[p.id]?.picked != null
            : modelCache?.hasSelection(p) == true)) {
      if (editing) {
        flash('请先点击「${p.name}」勾选模型');
        return;
      }
      await showModels(p, loadMissing: false);
      return;
    }
    if (preview && p != null) {
      flash(
        '隔离预览 · 已选 ${previewModels[p.id]?.selected.length ?? 0} 个模型，不启动客户端',
      );
      return;
    }
    // Launch from the saved profile independently of any open draft.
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
      final args = <String, dynamic>{'id': id, 'active': p?.id, 'pid': pid};
      if (p != null &&
          (pid == 0 || p.id != state['active'] || state['stale'] == true)) {
        final key = await call('resolve', {'profile': p.toJson()}) as String;
        final models = modelCache?.selection(p, key);
        if (models == null) throw '请先点击「${p.name}」刷新并勾选模型。';
        final cli = await call('catalogCli') as String;
        final options = compression == null
            ? p.compact
            : compression!.effective;
        final compatibility = await Compatibility.check(cli);
        if (p.fastMode && !compatibility.speed) {
          throw '「${p.name}」已开启快速模式，但当前 Codex 的快速模式接口未通过检查。请更新 Codex，或在编辑配置中关闭快速模式后重试。';
        }
        if (options != null && !compatibility.compact) {
          if (!await confirm(
            '暂时关闭自动压缩？',
            '当前 Codex 的压缩接口未通过检查。仅本次停用自动压缩和续跑，保留原设置。',
            '继续打开',
          )) {
            return;
          }
          args['disableCompact'] = true;
        } else if (options == null) {
          args['disableCompact'] = true;
        } else {
          args['compact'] = options.toJson();
        }
        final catalog = await ModelCatalog.prepare(
          cli,
          models.ids,
          p.effective,
        );
        args.addAll({
          'catalog': catalog.json,
          'useV1': models.v1,
          'selectedModel': catalog.selected,
          if (catalog.hasFast && compatibility.speed)
            'speedProvider': providerId(p),
          'fastMode': p.fastMode,
          'revision': p.revision,
        });
      }
      await call('launch', args);
      if (!trayBusy && dirty && p?.id == base.id) {
        flash('已按保存的配置打开，草稿已保留');
      }
      await refresh();
    });
  }

  ButtonStyle get panelButtonStyle => IconButton.styleFrom(
    foregroundColor: fg.withValues(alpha: dark ? .82 : .72),
    backgroundColor: fg.withValues(alpha: dark ? .10 : .06),
    fixedSize: const Size.square(30),
    minimumSize: Size.zero,
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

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
        textStyle: label.copyWith(
          fontFamily: Theme.of(context).textTheme.labelLarge?.fontFamily,
        ),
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

  Widget noticeLine(
    IconData icon,
    String text, {
    required Color color,
    bool selectable = false,
    VoidCallback? dismiss,
  }) {
    final style = small.copyWith(height: 1.5, color: selectable ? fg : color);
    final fontSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final lineHeight = (fontSize * style.height!).roundToDouble();
    final scale = fontSize / small.fontSize!;
    // Material glyphs have different internal padding. Match the visible
    // outlines (~14 pt at default size), not their font em squares.
    final size = switch (icon) {
      Icons.delete_outline_rounded => 18.0,
      Icons.lock_outline_rounded => 15.5,
      Icons.copy_outlined || Icons.sync || Icons.privacy_tip_outlined => 15.0,
      _ => 16.5,
    };
    Widget firstLine(Widget child) => SizedBox(
      width: lineHeight,
      height: lineHeight,
      child: Center(child: child),
    );
    final symbol = Icon(
      icon,
      size: size * scale,
      color: color,
      applyTextScaling: false,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        firstLine(
          // The warning triangle's ink sits below the glyph centre.
          icon == Icons.warning_rounded
              ? Transform.translate(offset: Offset(0, -scale), child: symbol)
              : symbol,
        ),
        Expanded(
          child: selectable
              ? SelectableText(
                  text,
                  style: style,
                  minLines: 1,
                  maxLines: dismiss == null ? null : 4,
                )
              : Text(text, style: style),
        ),
        if (dismiss != null)
          InkWell(
            onTap: dismiss,
            child: firstLine(Icon(Icons.close, size: lineHeight)),
          ),
      ],
    );
  }

  Widget bar(
    List<Widget> children, {
    bool bottom = false,
    double spacing = 10,
    bool dense = false,
  }) => Container(
    height: (bottom ? 62.0 : 64.0) - (dense ? 11 : 0),
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(
        bottom: bottom ? BorderSide.none : BorderSide(color: edge, width: 0),
        top: bottom ? BorderSide(color: edge, width: 0) : BorderSide.none,
      ),
    ),
    child: Row(spacing: spacing, children: children),
  );
  Color get sectionColor =>
      dark ? Colors.white.withValues(alpha: .065) : Colors.white;
  Widget section(List<Widget> children) => Material(
    color: sectionColor,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: edge, width: .7),
    ),
    child: Column(children: children),
  );
  Widget searchField(TextEditingController controller, String hint) =>
      Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: fg.withValues(alpha: .05),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          spacing: 6,
          children: [
            Icon(Icons.search, color: muted, size: 15),
            Expanded(
              child: TextField(
                controller: controller,
                textAlignVertical: TextAlignVertical.center,
                onChanged: (_) => update(),
                style: small,
                decoration: InputDecoration(
                  // The 26 px search row already provides its own spacing.
                  isCollapsed: true,
                  visualDensity: VisualDensity.standard,
                  hintText: hint,
                  hintStyle: small.copyWith(color: muted),
                ),
              ),
            ),
            if (controller.text.isNotEmpty)
              InkWell(
                onTap: () => update(controller.clear),
                child: Icon(Icons.cancel, size: 15, color: muted),
              ),
          ],
        ),
      );

  Widget sectionHeading(String title) => Text(
    title,
    style: label.copyWith(color: fg, fontWeight: FontWeight.w600),
  );

  String memory(int bytes) => bytes >= 1073741824
      ? '${(bytes / 1073741824).toStringAsFixed(2)} GiB'
      : '${(bytes / 1048576).round()} MiB';
  Widget fastModeIndicator() => Tooltip(
    message: '快速模式已开启',
    excludeFromSemantics: true,
    child: Icon(
      Icons.bolt_rounded,
      size: 12,
      color: accent,
      semanticLabel: '快速模式已开启',
    ),
  );

  Widget row({
    Profile? p,
    bool add = false,
    bool shared = false,
    int? dragIndex,
    bool compact = false,
  }) {
    Widget dragArea(Widget child) => dragIndex == null
        ? child
        : ReorderableDragStartListener(
            index: dragIndex,
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: child),
          );

    final s = info(shared ? sharedWindow : p?.id ?? official);
    final running = s['pid'] != null, stale = s['stale'] == true;
    final warning = shared && running && hub?.warnings.isNotEmpty == true;
    final activeP = p == null ? null : active(p);
    final text = add
        ? '前往设置添加 API 配置'
        : shared
        ? '聚合订阅'
        : p?.name ?? '官方订阅';
    final count = modelCounts[p?.id];
    final switched = activeP != null && activeP.id != p?.id;
    final name = switched ? '$text → ${activeP.name}' : text;
    final bytes = s['bytes'] as int? ?? 0;
    final usage = bytes > 0 ? memory(bytes) : '—';
    Widget runningStatus() => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: compact ? 6 : 10,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Icon(
              Icons.circle,
              size: 6,
              color: stale || warning ? Colors.orange : green,
            ),
            Text(stale ? '待重启' : '运行中', style: small.copyWith(color: fg)),
          ],
        ),
        SizedBox(
          width: p == null
              ? 78
              : compact
              ? 56
              : 68,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              usage,
              maxLines: 1,
              style: small.copyWith(color: muted),
            ),
          ),
        ),
      ],
    );

    final selected =
        !closing &&
        (add
            ? panel == Panel.settings ||
                  (panel == Panel.edit && original == null)
            : (panel == Panel.edit || panel == Panel.models) &&
                  p?.id == base.id);
    final highlight = accent.withValues(alpha: dark ? .15 : .075);
    return Ink(
      color: selected ? highlight : null,
      // Keep the title aligned with the original row while bringing the
      // secondary line closer to it.
      height: shared ? _rowHeight - 5 : _rowHeight,
      padding: shared ? const EdgeInsets.only(top: 5) : null,
      child: InkWell(
        onSecondaryTap: shared && running
            ? () => openShared(manage: true)
            : null,
        onTap: p == null && !add && !loaded
            ? null
            : () {
                if (add) {
                  selectSettingsPage(_SettingsPage.profiles);
                } else if (p == null) {
                  openSubscription(shared);
                } else if (selected && panel == Panel.models) {
                  cancel();
                } else {
                  showModels(p);
                }
              },
        hoverColor: selected ? Colors.transparent : highlight,
        child: Row(
          children: [
            Expanded(
              child: dragArea(
                Tooltip(
                  message: add
                      ? ''
                      : p == null && !running && desktopAvailable == false
                      ? '点击重新检测 Codex 桌面客户端'
                      : shared
                      ? running
                            ? warning
                                  ? '${hub!.warnings.join("\n")}\n右键管理聚合订阅'
                                  : '点击切回窗口，右键管理聚合订阅'
                            : '按下方所选模式打开聚合订阅'
                      : p == null
                      ? '使用原版账号和聊天记录'
                      : '$name\n${activeP!.url}\n${count == null ? "点击查看可用模型" : "已选 ${count.selected} / ${count.total} 个模型，点击修改"}${dragIndex == null ? "" : "\n按住拖动排序"}',
                  waitDuration: const Duration(milliseconds: 750),
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: 12,
                      right: p == null ? 16 : 12,
                    ),
                    child: Row(
                      spacing: 10,
                      children: [
                        SizedBox.square(
                          dimension: _iconSize,
                          child: add
                              ? Icon(Icons.add, color: accent, size: 18)
                              : shared
                              ? DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: .1),
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Icon(
                                    Icons.layers_rounded,
                                    color: accent,
                                    size: 18,
                                  ),
                                )
                              : healthAvatar(p),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  name,
                                  style: label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (activeP?.fastMode == true) ...[
                                const SizedBox(width: 2),
                                fastModeIndicator(),
                              ],
                              if (p != null) ...[
                                const SizedBox(width: 8),
                                modelCountText(count, active: selected),
                              ],
                            ],
                          ),
                        ),
                        if (add)
                          Icon(Icons.chevron_right, size: 18, color: muted)
                        else if (running && p == null)
                          runningStatus(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (!add && !running && p == null && desktopAvailable != true)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(
                  desktopAvailable == null ? '检测中…' : '未检测到 Codex',
                  style: small.copyWith(color: muted),
                ),
              )
            else if (!add && !running && p == null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SizedBox(
                  width: _actionWidth,
                  child: Center(
                    child: Text('打开', style: label.copyWith(color: accent)),
                  ),
                ),
              )
            else if (p != null) ...[
              if (running)
                Tooltip(
                  message: stale ? '重新启动${p.name}' : '切回${p.name}',
                  child: InkWell(
                    onTap: () => open(p),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: SizedBox(height: 32, child: runningStatus()),
                    ),
                  ),
                )
              else
                Tooltip(
                  message: '打开${p.name}',
                  child: SizedBox(
                    width: _actionWidth,
                    child: button('打开', () => open(p), link: true),
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: '配置快捷操作',
                padding: EdgeInsets.zero,
                iconSize: 18,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onSelected: (action) => profileQuickAction(p, action),
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.edit_outlined),
                      title: Text('编辑配置'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'models',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.refresh_rounded),
                      title: Text('刷新模型列表'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'copy',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.copy_outlined),
                      title: Text('复制配置（不含密钥）'),
                    ),
                  ),
                  if (running)
                    const PopupMenuItem(
                      value: 'restart',
                      child: ListTile(
                        dense: true,
                        leading: Icon(Icons.restart_alt_rounded),
                        title: Text('重启此配置'),
                      ),
                    ),
                  if (running)
                    const PopupMenuItem(
                      value: 'quit',
                      child: ListTile(
                        dense: true,
                        leading: Icon(Icons.close_rounded),
                        title: Text('退出此窗口'),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> profileQuickAction(Profile p, String action) async {
    switch (action) {
      case 'edit':
        await edit(p);
        return;
      case 'copy':
        await copyProfile(p);
        return;
      case 'models':
        await showModels(p, loadMissing: false);
        if (panel == Panel.models && base.id == p.id && !closing) {
          await _readModels(p, refresh: true);
        }
        return;
      case 'restart':
      case 'quit':
        final id = p.id;
        final current = info(id);
        final pid = current['pid'];
        if (pid is! int) {
          if (action == 'restart') await open(p);
          return;
        }
        final detail =
            '${await taskNotice(id)}${action == 'restart' ? '将退出当前窗口，再按「${p.name}」配置重新启动。' : '将退出「${p.name}」窗口。'}';
        final approved = await confirm(
          action == 'restart' ? '重启「${p.name}」？' : '退出「${p.name}」？',
          detail,
          action == 'restart' ? '重启' : '退出窗口',
          danger: action == 'quit',
        );
        if (!approved || !mounted || info(id)['pid'] != pid) return;
        await perform(action == 'restart' ? '正在重启窗口…' : '正在退出窗口…', () async {
          await call('quit', {'id': id, 'pid': pid});
          await refresh();
        });
        if (action == 'restart' &&
            mounted &&
            busy.isEmpty &&
            info(id)['pid'] == null) {
          await open(p);
        }
    }
  }

  Future<void> reorderProfiles(
    List<int> slots,
    int from,
    int to, {
    String? destination,
  }) async {
    final moved = displayProfiles[slots[from]];
    final changes = <String, ProfileTag>{
      if (destination != null && destination != organizer[moved.id].group)
        moved.id: organizer[moved.id].change(group: destination),
    };
    if (from == to) {
      if (changes.isNotEmpty) await saveTags(changes);
      return;
    }
    // Only permute matching slots when the list is filtered.
    final visible = [for (final slot in slots) displayProfiles[slot]];
    visible.insert(to, visible.removeAt(from));
    final next = [...displayProfiles];
    for (var i = 0; i < slots.length; i++) {
      next[slots[i]] = visible[i];
    }
    try {
      final root = compressionRoot;
      if (root == null && destination != null) throw '配置目录不可用';
      if (root != null) {
        final previous = displayProfiles;
        final names = organizer.names;
        await call('checkWrite');
        if (!mounted ||
            previous != displayProfiles ||
            names != organizer.names) {
          return;
        }
        if (destination != null) organizer.requireCurrent(root);
        organizer.saveOrder(root, next, changes: changes, groups: groups);
      }
      update(() {
        displayProfiles = next;
        if (destination != null) toolNote = '';
      });
      unawaited(syncTray());
    } catch (e, stack) {
      recordFailure('profiles.reorder', e, stack);
      final detail = e is FileSystemException
          ? '未能保存排序，请检查本地目录权限。'
          : message(e);
      if (panel == Panel.groups) {
        toolMessage(detail, failed: true);
      } else {
        flash(detail);
      }
    }
  }

  Widget profileRows({required bool compact}) {
    final q = query.text.toLowerCase();
    final slots = [
      for (final (index, p) in displayProfiles.indexed)
        if (inGroup(p) &&
            (p.name.toLowerCase().contains(q) ||
                p.url.toLowerCase().contains(q)))
          index,
    ];
    if (loaded && profiles.isNotEmpty && slots.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Text(
            '没有匹配的配置',
            style: small.copyWith(color: muted),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (!loaded || profiles.isEmpty) {
      return SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!loaded)
              Center(child: button('重新加载', () => load(first: true)))
            else
              section([row(add: true)]),
            if (profiles.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '各窗口可同时运行，聊天记录分开保存。',
                  style: small.copyWith(color: muted),
                ),
              ),
          ],
        ),
      );
    }
    const radius = Radius.circular(14);
    final rows = DecoratedSliver(
      decoration: BoxDecoration(
        color: sectionColor,
        borderRadius: const BorderRadius.all(radius),
        border: Border.all(color: edge, width: .7),
      ),
      sliver: SliverReorderableList(
        key: ValueKey((q, groupFilter)),
        itemCount: slots.length,
        onReorderItem: (from, to) => reorderProfiles(slots, from, to),
        proxyDecorator: (child, index, animation) => Material(
          color: surface,
          elevation: 5,
          shadowColor: Colors.black38,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
        itemBuilder: (_, i) {
          final p = displayProfiles[slots[i]];
          return Material(
            key: ValueKey(p.id),
            type: MaterialType.transparency,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.vertical(
              top: i == 0 ? radius : Radius.zero,
              bottom: i == slots.length - 1 ? radius : Radius.zero,
            ),
            child: Column(
              children: [
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: .6,
                    indent: _nameInset,
                    color: edge,
                  ),
                row(
                  p: p,
                  compact: compact,
                  dragIndex: slots.length > 1 ? i : null,
                ),
              ],
            ),
          );
        },
      ),
    );
    return SliverPadding(
      padding: const EdgeInsets.only(bottom: 6),
      sliver: rows,
    );
  }

  Widget list(double width) {
    // Leave six API rows visible at the minimum desktop height.
    final dense = MediaQuery.sizeOf(context).height < 606;
    final clients = runningSummary;
    final summary = notice.isNotEmpty
        ? notice
        : preview
        ? previewSummary
        : clients.isEmpty
        ? '密钥保存在 MuxWing 的本地配置目录'
        : clients;
    return Column(
      children: [
        bar([
          SizedBox.square(
            dimension: 32,
            child: OverflowBox(
              maxWidth: 38,
              maxHeight: 38,
              child: Image.asset('assets/muxwing.png'),
            ),
          ),
          const Expanded(
            child: Text(
              'MuxWing',
              style: heading,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (loaded)
            desktopAction(
              '设置',
              Icons.settings_outlined,
              () => openTool(Panel.settings),
              badge: hasUpdate || settingsError.isNotEmpty,
            ),
        ], dense: dense),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 34,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: sectionHeading('订阅入口'),
                        ),
                      ),
                      section([
                        row(),
                        Divider(
                          height: 1,
                          thickness: .6,
                          indent: _nameInset,
                          color: edge,
                        ),
                        row(shared: true),
                        sharedDetails(),
                      ]),
                      const SizedBox(height: 4),
                      apiHeading(width - 48),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                sliver: profileRows(compact: width < 452),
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
            child: noticeLine(
              Icons.warning_rounded,
              error,
              color: Colors.orange,
              selectable: true,
              dismiss: () => update(() => error = ''),
            ),
          ),
        bar(
          [
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.start,
                spacing: 5,
                children: [
                  Icon(
                    notice.isNotEmpty
                        ? Icons.check_circle
                        : clients.isEmpty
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
          ],
          bottom: true,
          dense: dense,
          spacing: 16,
        ),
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
                        return panel == null
                            ? homeWorkspace(size.maxWidth)
                            : settingsWorkspace(size.maxWidth);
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
