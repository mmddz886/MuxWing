import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as path;
import 'bridge.dart';
import 'history.dart';
import 'model.dart';

// Older releases used the same name for the data directory and TOML header.
const _legacyDataDirectory = 'ChatGPT Switcher';

void atomic(
  File target,
  Object data, {
  void Function()? beforeReplace,
  bool privateFile = false,
}) {
  final tmp = File('${target.path}.${uuid()}.tmp');
  try {
    tmp.createSync(exclusive: true);
    if (privateFile && Platform.isMacOS) {
      final result = Process.runSync('/bin/chmod', ['600', tmp.absolute.path]);
      if (result.exitCode != 0 || tmp.statSync().mode & 0x3f != 0) {
        throw '无法限制文件访问权限，请更换保存位置或设置备份密码。';
      }
    }
    if (data is Uint8List) {
      tmp.writeAsBytesSync(data, flush: true);
    } else {
      tmp.writeAsStringSync(
        data is String ? data : jsonEncode(data),
        flush: true,
      );
    }
    beforeReplace?.call();
    tmp.renameSync(target.path);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync();
  }
}

class WindowsHost {
  final List<String> args;
  final Backend native;
  final String root;
  final entries = <String, Profile>{};
  final bridges = <String, LocalBridge>{};
  List<HistoryPlan> _plans = [];
  ({String token, Map<String, HistoryPlan> plans})? _deletion;
  bool loaded = false;
  Uint8List? _registryBytes, _keyBytes;
  String? _warning;
  static final _writers = <String>{};
  WindowsHost(this.args, {Backend? platform, String? directory})
    : native = platform ?? ((m, a) => channel.invokeMethod(m, a)),
      root =
          directory ??
          (args.contains('--preview')
              ? Directory.systemTemp.createTempSync().path
              : dataRoot(Platform.environment['LOCALAPPDATA']!));

  // Keep existing homes in place. Their databases can contain absolute paths.
  static String dataRoot(String localAppData) {
    final current = path.join(localAppData, 'MuxWing');
    final legacy = path.join(localAppData, _legacyDataDirectory);
    // An explicitly emptied registry is authoritative too.
    bool has(String dir, String name) =>
        FileSystemEntity.typeSync(path.join(dir, name), followLinks: false) ==
        FileSystemEntityType.file;
    for (final dir in [current, legacy]) {
      if (has(dir, 'profiles.json')) return dir;
    }
    // A prepared window may contain just empty home and desktop folders.
    bool populated(Directory dir, int depth) {
      if (FileSystemEntity.typeSync(dir.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      return dir
          .listSync(followLinks: false)
          .any(
            (entry) =>
                entry is File ||
                (entry is Directory &&
                    (depth == 0 || populated(entry, depth - 1))),
          );
    }

    for (final dir in [current, legacy]) {
      if (populated(Directory(path.join(dir, 'Windows')), 2) ||
          populated(Directory(path.join(dir, 'MuxWingShared')), 1)) {
        return dir;
      }
    }
    const settings = ['compression.json', 'profile-order.json', 'keys.dat'];
    for (final dir in [current, legacy]) {
      if (settings.any((name) => has(dir, name))) return dir;
    }
    return current;
  }

  File get registry => File(path.join(root, 'profiles.json'));
  File get keys => File(path.join(root, 'keys.dat'));
  String folder(String id) {
    if (id == sharedWindow) return path.join(root, 'MuxWingShared');
    if (!entries.containsKey(id) || !uuidPattern.hasMatch(id)) throw '未知配置。';
    return path.join(root, 'Windows', id);
  }

  String home(String id) => id == official
      ? path.join(Platform.environment['USERPROFILE']!, '.codex')
      : path.join(folder(id), 'CodexHome');
  String data(String id) => id == official
      ? path.join(Platform.environment['APPDATA']!, 'Codex')
      : path.join(folder(id), 'DesktopData');
  File record(String id) => File(path.join(folder(id), 'instance.json'));
  Json instance(String id) {
    if (id == official || !record(id).existsSync()) return {};
    return jsonDecode(record(id).readAsStringSync());
  }

  String reference(Profile p) =>
      '${p.id}.${p.keyID}.${sha256.convert(utf8.encode(p.url))}';
  Uint8List? _snapshot(File file) {
    checkPath(file.path);
    try {
      return file.readAsBytesSync();
    } on PathNotFoundException {
      return null;
    }
  }

  // Older releases don't take our file lock. Compare both files before and
  // after asynchronous calls, including the transition from missing to present.
  void _requireCurrent() {
    if (!loaded) throw '配置尚未加载。';
    if (!listEquals(_registryBytes, _snapshot(registry)) ||
        !listEquals(_keyBytes, _snapshot(keys))) {
      throw '配置或密钥文件已变化。请重新打开 MuxWing，以免覆盖其他更改。';
    }
  }

  Future<T> _withWriter<T>(Future<T> Function() action) async {
    const busy = '正在更新配置，请稍后重试。';
    final lock = File(path.join(root, '.muxwing.lock'));
    checkPath(lock.path);
    if (!_writers.add(root)) throw busy;
    RandomAccessFile? handle;
    try {
      handle = lock.openSync(mode: FileMode.append);
      try {
        handle.lockSync(FileLock.exclusive);
      } on FileSystemException {
        throw busy;
      }
      _requireCurrent();
      return await action();
    } finally {
      _writers.remove(root);
      handle?.closeSync();
    }
  }

  Future<Json> readKeys() async {
    _requireCurrent();
    final bytes = _keyBytes;
    if (bytes == null) return {};
    final Uint8List plain = await native('decrypt', {'data': bytes});
    _requireCurrent();
    return jsonDecode(utf8.decode(plain));
  }

  Future<Uint8List> _encrypt(Json values) async {
    final Uint8List bytes = await native('encrypt', {
      'data': Uint8List.fromList(utf8.encode(jsonEncode(values))),
    });
    _requireCurrent();
    return bytes;
  }

  String _storedKey(Profile p, Json values) {
    final old = entries[p.id];
    if (old == null || !old.hasKey) throw '请填写 API Key。';
    if (p.url != old.url) throw '端点已变化，请为新地址重新输入 API Key。';
    return validKey(values[reference(old)] ?? '');
  }

  Future<String> resolve(Profile p, String typed) async {
    if (typed.isNotEmpty) return validKey(typed);
    return _storedKey(p, await readKeys());
  }

  // 1.0.0 requires a boolean overlay on every per-profile compact object.
  Json _diskRow(Profile p) {
    final row = p.toJson();
    if (p.compact != null) {
      row['compact']['overlay'] =
          p.compact!.overlay ?? entries[p.id]?.compact?.overlay ?? true;
    }
    return row;
  }

  Future<void> save(Profile? p, String id, String key) =>
      _withWriter(() => _save(p, id, key));

  Future<void> _save(Profile? p, String id, String key) async {
    final old = entries[id];
    if (p != null &&
        entries.values.any(
          (q) => q.id != id && q.name.toLowerCase() == p!.name.toLowerCase(),
        )) {
      throw '这个名称已被使用，请换一个名称。';
    }
    final updated = await readKeys();
    final next = {...entries};
    Uint8List? staged, cleaned;
    if (p != null) {
      final secret = key.isEmpty ? _storedKey(p, updated) : validKey(key);
      final change =
          key.isNotEmpty ||
          p.model != old?.model ||
          p.responses != old?.responses ||
          p.fastMode != old?.fastMode ||
          p.compact?.threshold != old?.compact?.threshold ||
          p.compact?.resume != old?.compact?.resume ||
          p.compact?.midTaskEnabled != old?.compact?.midTaskEnabled ||
          p.compact?.mode != old?.compact?.mode ||
          p.compact?.percent != old?.compact?.percent ||
          p.url != old?.url;
      p = Profile.from({
        ...p.toJson(),
        if (p.compact != null && old?.compact?.overlay != null)
          'compact': {...p.compact!.toJson(), 'overlay': old!.compact!.overlay},
        'revision': change ? uuid() : old!.revision,
        'keyID': key.isEmpty ? old!.keyID : uuid(),
      });
      next[id] = p;
      if (key.isNotEmpty) {
        updated[reference(p)] = secret;
        staged = await _encrypt(updated);
      }
    } else {
      next.remove(id);
    }
    // Encrypt both versions before touching disk. The intermediate vault
    // works with either registry, even if the process exits during replacement.
    if (old != null &&
        old.keyID != null &&
        old.keyID != p?.keyID &&
        updated.remove(reference(old)) != null) {
      cleaned = await _encrypt(updated);
    }
    await _commit(next, staged, cleaned);
  }

  // Restore only new, independent windows. Input IDs never identify existing
  // data directories or credentials.
  Future<void> _restore(List rows, Map settings) => _withWriter(() async {
    if (rows.isEmpty || rows.length > 500) throw '备份配置数无效。';
    final next = {...entries};
    final names = entries.values.map((p) => p.name.toLowerCase()).toSet();
    final secrets = <String, String>{};
    for (final row in rows) {
      final key = row['key'] as String?;
      final p = Profile.from({
        ...Map<String, dynamic>.from(row['profile']),
        'compact': null,
        'revision': uuid(),
        'keyID': key == null ? null : uuid(),
      }).checked();
      if (key != null && p.url != row['profile']['endpoint']) {
        throw '端点已变化，无法导入密钥。请在原设备核对地址后重新导出。';
      }
      if (next.containsKey(p.id) ||
          !names.add(p.name.toLowerCase()) ||
          FileSystemEntity.typeSync(
                path.join(root, 'Windows', p.id),
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound) {
        throw '配置已存在，请重新选择。';
      }
      next[p.id] = p;
      if (key != null) secrets[reference(p)] = validKey(key);
    }
    final staged = secrets.isEmpty
        ? null
        : await _encrypt({...await readKeys(), ...secrets});
    await _commit(
      next,
      staged,
      null,
      verifySettings: () {
        for (final e in settings.entries) {
          if (e.key != 'profile-groups.json' ||
              !listEquals(
                _snapshot(File(path.join(root, e.key))),
                utf8.encode(e.value),
              )) {
            throw '导入设置已变化，已停止导入。';
          }
        }
      },
    );
  });

  Future<void> _commit(
    Map<String, Profile> next,
    Uint8List? staged,
    Uint8List? cleaned, {
    void Function()? verifySettings,
  }) async {
    final data = utf8.encode(jsonEncode(next.values.map(_diskRow).toList()));
    _requireCurrent();
    final original = _keyBytes;
    if (staged != null) {
      atomic(keys, staged, beforeReplace: _requireCurrent);
      _keyBytes = staged;
    }
    try {
      atomic(
        registry,
        data,
        beforeReplace: () {
          _requireCurrent();
          verifySettings?.call();
        },
      );
    } catch (_) {
      // Never roll back over a vault or registry changed by another program.
      if (staged != null) {
        _requireCurrent();
        if (original == null) {
          keys.deleteSync();
        } else {
          atomic(keys, original, beforeReplace: _requireCurrent);
        }
        _keyBytes = original;
      }
      rethrow;
    }
    _registryBytes = data;
    entries
      ..clear()
      ..addAll(next);

    if (cleaned != null) {
      try {
        try {
          atomic(keys, cleaned, beforeReplace: _requireCurrent);
        } on FileSystemException {
          // Antivirus and indexing can briefly keep the destination open.
          await Future<void>.delayed(const Duration(milliseconds: 80));
          atomic(keys, cleaned, beforeReplace: _requireCurrent);
        }
        _keyBytes = cleaned;
      } catch (_) {
        _warning = '配置已更新，但旧密钥尚未清理。请检查 keys.dat 的权限和占用情况。';
      }
    }
  }

  // 1.0.0 used a local bridge even for Responses when a model was set.
  // Later direct connections can also have a model, so check the managed URL.
  bool _needsBridge(String id, Profile p, Json rec) {
    if (p.bridge || rec['bridge'] == true) return true;
    if (rec['bridge'] == false || p.model.isEmpty) return false;
    final file = File(path.join(home(id), 'config.toml'));
    final List<String> lines;
    try {
      checkPath(file.path);
      lines = file.readAsLinesSync();
    } on FileSystemException {
      return true;
    } on FormatException {
      return true;
    }
    var provider = false;
    for (final raw in lines) {
      final line = raw.trim();
      if (line.startsWith('[')) provider = line == '[model_providers.OpenAI]';
      if (!provider) continue;
      final url = RegExp(r'^base_url\s*=\s*"([^"]+)"').firstMatch(line)?[1];
      if (url != null) {
        return url != p.url &&
            url != '${p.url}/v1' &&
            RegExp(r'^http://127\.0\.0\.1:\d+/v1$').hasMatch(url);
      }
    }
    return true;
  }

  Future<Json> state(String id) async {
    if (id != official) checkPath(record(id).path);
    final rec = instance(id);
    final live = Map<String, dynamic>.from(
      await native('inspect', {'dir': data(id), 'pid': rec['pid'] ?? 0}),
    );
    final match =
        live['pid'] != null &&
        live['pid'] == rec['pid'] &&
        live['started'] == rec['started'];
    if (!match) bridges.remove(id)?.stop();
    if (id == official) return live;
    final p = entries[rec['active']];
    return {
      'last': rec['last'],
      if (match) ...{
        ...live,
        'active': rec['active'],
        if (rec['compactRun'] != null) ...{
          'compactRun': rec['compactRun'],
          'home': home(id),
        },
        'stale':
            id != sharedWindow &&
            (p == null ||
                p.revision != rec['revision'] ||
                !bridges.containsKey(id) && _needsBridge(id, p, rec)),
      } else
        'occupied': live['pid'] != null || live['occupied'] == true,
    };
  }

  Profile apiTarget(String id) {
    final profile = entries[id];
    if (profile == null || !uuidPattern.hasMatch(id)) throw '请选择有效的 API 配置。';
    return profile;
  }

  Future<void> idle(String id) async {
    final s = await state(id);
    if (s['pid'] != null || s['occupied'] == true) throw '请先完全退出目标客户端。';
    _requireCurrent();
  }

  Future<void> stop(String id, Json s) async {
    if (id == official || s['pid'] == null) throw '客户端状态已变化。';
    await native('quit', {...s, 'dir': data(id)});
    for (var i = 0; i < 100; i++) {
      await Future.delayed(const Duration(milliseconds: 200));
      final now = await state(id);
      if (now['pid'] == null && now['occupied'] != true) return;
    }
    throw '客户端仍在运行，请检查未完成的任务或手动退出。';
  }

  // Windows variable names are case-insensitive. Only forward known settings,
  // then add credentials and helper paths for this launch at the call site.
  static Map<String, String> processEnvironment(
    Map<String, String> parent, {
    bool forClient = false,
  }) {
    const system = {
      'SYSTEMROOT',
      'SYSTEMDRIVE',
      'WINDIR',
      'COMSPEC',
      'PATH',
      'PATHEXT',
      'TEMP',
      'TMP',
      'TMPDIR',
      'OS',
      'COMPUTERNAME',
      'NUMBER_OF_PROCESSORS',
      'PROCESSOR_ARCHITECTURE',
      'PROCESSOR_ARCHITEW6432',
      'PROCESSOR_IDENTIFIER',
      'PROGRAMDATA',
      'PROGRAMFILES',
      'PROGRAMFILES(X86)',
      'PROGRAMW6432',
      'COMMONPROGRAMFILES',
      'COMMONPROGRAMFILES(X86)',
      'COMMONPROGRAMW6432',
      'ALLUSERSPROFILE',
      'PUBLIC',
      'USERPROFILE',
      'USERNAME',
      'USERDOMAIN',
      'HOME',
      'HOMEDRIVE',
      'HOMEPATH',
      'APPDATA',
      'LOCALAPPDATA',
      'LANG',
      'LC_ALL',
      'TZ',
    };
    const network = {
      'HTTP_PROXY',
      'HTTPS_PROXY',
      'ALL_PROXY',
      'NO_PROXY',
      'SSL_CERT_FILE',
      'SSL_CERT_DIR',
      'NODE_EXTRA_CA_CERTS',
    };
    final result = <String, String>{};
    for (final entry in parent.entries) {
      final name = entry.key.toUpperCase();
      if (system.contains(name) || forClient && network.contains(name)) {
        result[name] = entry.value;
      }
    }
    return result;
  }

  Future<String> executable() async {
    // Only accept a signed desktop application, never a CLI shim on PATH.
    final result = await Process.run(
      path.join(
        Platform.environment['SystemRoot']!,
        'System32',
        'WindowsPowerShell',
        'v1.0',
        'powershell.exe',
      ),
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'''
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$paths = @(Get-AppxPackage -Name OpenAI.Codex | ForEach-Object { Join-Path $_.InstallLocation 'app\Codex.exe'; Join-Path $_.InstallLocation 'app\ChatGPT.exe' })
$paths += "$env:LOCALAPPDATA\Programs\Codex\Codex.exe","$env:ProgramFiles\Codex\Codex.exe"
foreach ($file in $paths) {
 if (Test-Path -LiteralPath $file -PathType Leaf) {
  $sig = Get-AuthenticodeSignature -LiteralPath $file
  if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match '(?:CN|O)="?OpenAI\b') { Write-Output $file; break }
 }
}
''',
      ],
      includeParentEnvironment: false,
      environment: processEnvironment(Platform.environment),
      stdoutEncoding: utf8,
    );
    final exe = (result.stdout as String).trim();
    if (!path.isAbsolute(exe) ||
        ![
          'codex.exe',
          'chatgpt.exe',
        ].contains(path.basename(exe).toLowerCase()) ||
        !File(exe).existsSync()) {
      throw '找不到可验证的 Codex 桌面客户端，请检查安装位置及数字签名。';
    }
    return exe;
  }

  String stockCli(String exe) {
    final resources = path.join(path.dirname(exe), 'resources');
    return [
          path.join(resources, 'codex-cli', 'bin', 'codex.exe'),
          path.join(resources, 'codex.exe'),
          path.join(resources, 'codex-cli', 'codex.exe'),
        ].where((f) => File(f).existsSync()).firstOrNull ??
        (throw '找不到内置 Codex CLI，请更新客户端。');
  }

  Future<void> launch(String id, Json args) async {
    final s = await state(id);
    if ((s['pid'] ?? 0) != args['pid'] || s['occupied'] == true) {
      throw '客户端状态已变化或目录已被占用，请重试。';
    }
    final shared = id == sharedWindow;
    final p = shared
        ? Profile(
            id: id,
            revision: args['run'] ?? '',
            name: 'MuxWing',
            url: 'http://127.0.0.1:${args['port']}/v1',
            compact: const CompactOptions(),
          )
        : id == official
        ? null
        : entries[args['active']]!;
    if (s['pid'] != null &&
        (p == null || p.id == s['active'] && s['stale'] != true)) {
      await native('focus', {...s, 'dir': data(id)});
      return;
    }
    if (shared &&
        (args['port'] is! int ||
            args['token'] is! String ||
            !uuidPattern.hasMatch(p!.revision))) {
      throw '聚合订阅启动参数无效。';
    }
    if (!shared &&
        p != null &&
        (p.revision != args['revision'] ||
            args['catalog'] is! String ||
            args['selectedModel'] is! String)) {
      throw '配置已变化，请重新打开以获取模型。';
    }
    final exe = await executable();
    final overrides = <String, String>{};
    final options = shared
        ? p!.compact
        : p == null || args['disableCompact'] == true
        ? null
        : args['compact'] == null
        ? p.compact
        : CompactOptions.from(args['compact']);
    if (options != null && (options.threshold < 2 || options.threshold > 95)) {
      throw '压缩阈值应为 2 到 95。';
    }
    final speed = !shared && p != null
        ? args['speedProvider'] as String?
        : null;
    if (options != null || speed != null) {
      final stock = stockCli(exe);
      final helper = path.join(
        path.dirname(Platform.resolvedExecutable),
        'MuxWingCompact.exe',
      );
      if (!File(helper).existsSync()) {
        throw '找不到 MuxWing 辅助组件或内置 Codex CLI，请更新客户端。';
      }
      checkPath(home(id));
      overrides.addAll({
        'CODEX_CLI_PATH': helper,
        'CODEX_APP_RUNTIME_CLI_PATH': helper,
        'MUXWING_STOCK_CLI': stock,
        'MUXWING_SPEED_PROVIDER': ?speed,
        if (speed != null) 'MUXWING_SPEED_FAST': p!.fastMode ? '1' : '0',
        if (options != null) ...{
          'MUXWING_COMPACT_RUN': shared ? p!.revision : uuid(),
          'MUXWING_COMPACT_LIMIT': options.threshold.toString(),
          'MUXWING_COMPACT_MODE': options.mode.name,
          'MUXWING_COMPACT_PERCENT': options.percent.toString(),
          'MUXWING_COMPACT_RESUME': options.resume ? '1' : '0',
          'MUXWING_COMPACT_MID_TASK': options.midTaskEnabled ? '1' : '0',
        },
        if (shared) ...{
          'MUXWING_TOKEN': args['token'],
          'MUXWING_PORT': args['port'].toString(),
        },
      });
    }
    var key = shared || p == null ? '' : await resolve(p, '');
    _requireCurrent();
    if (s['pid'] != null) await stop(id, s);
    await idle(id);
    final dir = data(id), work = home(id);
    LocalBridge? bridge;
    try {
      if (p != null) {
        checkPath(work);
        checkPath(dir);
        Directory(work).createSync(recursive: true);
        Directory(dir).createSync(recursive: true);
        final runtime = args['useV1'] == true && Uri.parse(p.url).path.isEmpty
            ? Profile.from({...p.toJson(), 'endpoint': '${p.url}/v1'})
            : p;
        if (p.bridge) {
          final rows = jsonDecode(args['catalog'])['models'] as List;
          final allowed = rows.map((row) => row['slug'] as String).toSet();
          bridge = await LocalBridge.start(runtime, key, allowed: allowed);
          key = bridge.token;
        }
        final config = File(path.join(work, 'config.toml'));
        checkPath(config.path);
        if (shared) {
          if (!config.existsSync()) {
            atomic(config, '''cli_auth_credentials_store = "file"
model_provider = "muxwing_offline"
[model_providers.muxwing_offline]
name = "MuxWing offline"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
''');
          }
        } else {
          final existing = config.existsSync() ? config.readAsStringSync() : '';
          final catalog = File(path.join(work, 'muxwing-models.json'));
          checkPath(catalog.path);
          final text = renderConfig(
            runtime,
            bridge?.url ?? runtime.url,
            existing,
            model: args['selectedModel'],
            catalogPath: catalog.path,
          );
          atomic(catalog, args['catalog'] as String);
          if (existing.isNotEmpty && existing != text) {
            atomic(
              File(path.join(folder(id), 'previous-config.toml')),
              existing,
            );
          }
          atomic(config, text);
        }
      }
      final process = await Process.start(
        exe,
        ['--user-data-dir=$dir'],
        mode: ProcessStartMode.detached,
        includeParentEnvironment: false,
        environment: {
          ...processEnvironment(Platform.environment, forClient: true),
          'CODEX_HOME': work,
          'CODEX_ELECTRON_USER_DATA_PATH': dir,
          if (key.isNotEmpty) 'MUXWING_PROVIDER_API_KEY': key,
          if (p != null) ...{
            ...overrides,
            'CODEX_APP_SERVER_FORCE_CLI': '1',
            'CODEX_APP_SERVER_USE_LOCAL_DAEMON': '0',
          },
        },
      );
      var exited = false;
      unawaited(process.exitCode.then((_) => exited = true));
      Json last = const {};
      for (var i = 0; i < 60; i++) {
        await Future.delayed(const Duration(milliseconds: 200));
        last = Map<String, dynamic>.from(
          await native('inspect', {'pid': process.pid, 'dir': dir}),
        );
        // Electron may use a short-lived launcher process and create the
        // Chromium singleton window from a child process. The native side
        // verifies that the lock belongs to this unique data directory and
        // that its executable is Codex/ChatGPT, so the lock owner's PID is
        // the trustworthy identity to retain here. Requiring the launcher
        // PID made valid Windows launches fail with a false timeout.
        final livePid = last['pid'];
        if (last['verified'] != true || livePid is! int) continue;
        if (p != null) {
          atomic(record(id), {
            'active': p.id,
            'bridge': bridge != null,
            if (options != null) 'compactRun': overrides['MUXWING_COMPACT_RUN'],
            'revision': p.revision,
            'last': p.url,
            'pid': livePid,
            'started': last['started'],
          });
          if (bridge != null) bridges[id] = bridge;
          bridge = null;
        }
        return;
      }
      if (last['occupied'] == true) {
        throw 'Codex 进程仍在运行，但没有创建可验证的独立窗口。请关闭已有 Codex 实例，并确保 MuxWing 与 Codex 使用相同权限后重试。';
      }
      if (exited) {
        throw 'Codex 启动后立即退出，无法创建独立窗口。请更新或重装 Codex 后重试。';
      }
      throw '未能验证独立窗口。请检查客户端是否支持多开，已停止本地转接。';
    } finally {
      bridge?.stop();
    }
  }

  Future<dynamic> call(String method, Json a) async {
    if (method == 'diagnosticsRoot') return root;
    final id = a['id'] as String? ?? '';
    if ([
      'panel',
      'hide',
      'reveal',
      'exit',
      'login',
      'openRelease',
      'appearance',
    ].contains(method)) {
      return native(method, a);
    }
    if (method == 'officialIcon' || method == 'symbol') return null;
    if (method == 'load') {
      checkPath(root);
      Directory(root).createSync(recursive: true);
      checkPath(registry.path);
      checkPath(keys.path);
      if (!loaded) {
        final bytes = _snapshot(registry);
        final items = <String, Profile>{};
        for (final row
            in bytes == null ? [] : jsonDecode(utf8.decode(bytes)) as List) {
          final p = Profile.from(row).checked();
          if (items.containsKey(p.id)) throw '重复配置，请检查 profiles.json。';
          items[p.id] = p;
        }
        _registryBytes = bytes;
        _keyBytes = _snapshot(keys);
        entries.addAll(items);
        loaded = true;
      } else {
        _requireCurrent();
      }
      final warning = _warning;
      _warning = null;
      final icon = args.indexOf('--icon');
      return {
        'compressionRoot': root,
        'warning': ?warning,
        'profiles': entries.values.map((p) => p.toJson()).toList(),
        'preview': args.contains('--preview'),
        'traceMotion':
            args.contains('--preview') && args.contains('--trace-motion'),
        'argument': icon >= 0 && icon + 1 < args.length
            ? args[icon + 1]
            : args
                  .where((s) => s.startsWith('--icon='))
                  .firstOrNull
                  ?.substring(7),
      };
    }
    if (!loaded) throw '配置尚未加载。';
    if (method == 'checkWrite') {
      _requireCurrent();
      return null;
    }
    if (args.contains('--preview')) {
      if (method == 'poll') return {};
      if (!['resolve', 'save', 'delete'].contains(method)) {
        throw '预览模式不访问真实客户端。';
      }
    }
    switch (method) {
      case 'desktopAvailable':
        try {
          await executable();
          return true;
        } catch (_) {
          return false;
        }
      case 'catalogCli':
        return stockCli(await executable());
      case 'turns':
        final file = path.join(home(id), 'thread_history_1.sqlite');
        checkPath(file);
        if (!File(file).existsSync()) return null;
        final db = sqlite3.open(file, mode: OpenMode.readOnly);
        try {
          return db
              .select(
                "SELECT count(*) AS n FROM thread_turns t WHERE completed_at IS NULL AND lower(status) IN ('inprogress','in_progress','running','started','pending') AND NOT EXISTS (SELECT 1 FROM thread_turns x WHERE x.thread_id=t.thread_id AND x.rollout_ordinal>t.rollout_ordinal)",
              )
              .first['n'];
        } on SqliteException {
          return null;
        } finally {
          db.dispose();
        }
      case 'poll':
        return {
          for (final key in [official, sharedWindow, ...entries.keys])
            key: await state(key),
        };
      case 'resolve':
        return resolve(Profile.from(a['profile']).checked(), a['key'] ?? '');
      case 'restore':
        await _restore(a['rows'] as List, a['settings'] ?? const {});
      case 'save':
        final p = Profile.from(a['profile']).checked();
        await save(p, p.id, a['key']);
      case 'previewDelete':
        _deletion = null;
        final ids = a.containsKey('ids') ? List<String>.from(a['ids']) : [id];
        if (ids.isEmpty ||
            ids.toSet().length != ids.length ||
            !ids.every(entries.containsKey)) {
          throw '配置已变化。';
        }
        final token = uuid();
        final plans = <String, HistoryPlan>{};
        _deletion = (token: token, plans: {});
        var count = 0;
        for (final target in ids) {
          await idle(target);
          final plan = HistoryPlan.preview(target, home(target));
          plans[target] = plan;
          count += plan.count;
        }
        if (_deletion?.token != token) throw '请重新核对聊天记录。';
        _deletion = (token: token, plans: plans);
        return {'token': token, 'count': count};
      case 'delete':
        return _withWriter(() async {
          final approved = _deletion;
          final plan = approved?.plans.remove(id);
          if (plan == null ||
              approved!.plans.isEmpty ||
              approved.token != a['chatToken']) {
            _deletion = null;
          }
          if (!entries.containsKey(id)) throw '配置已变化。';
          await idle(id);
          for (final key in entries.keys) {
            if ((await state(key))['active'] == id) throw '请先退出使用该配置的客户端。';
          }
          String? backup;
          if (a.containsKey('chatToken')) {
            if (approved == null ||
                approved.token != a['chatToken'] ||
                plan == null ||
                plan.id != id ||
                plan.home != home(id)) {
              throw '请重新核对该配置的聊天记录。';
            }
            backup = await plan.clear(() => idle(id));
          }
          try {
            await _save(null, id, '');
          } catch (e) {
            if (backup == null) rethrow;
            throw '已清理聊天记录，但配置删除失败。恢复目录 $backup';
          }
          return backup;
        });
      case 'shared':
        if (a['quit'] == true) {
          final s = await state(sharedWindow);
          if (s['pid'] == null || s['pid'] != a['pid']) throw '聚合订阅状态已变化，请重试。';
          await stop(sharedWindow, s);
        } else {
          await launch(sharedWindow, a);
        }
      case 'launch':
        await launch(id, a);
      case 'quit':
        final s = await state(id);
        if (s['pid'] != a['pid']) throw '客户端已变化。';
        await stop(id, s);
      case 'import':
        apiTarget(id);
        await idle(id);
        return importSessions(home(a['from']), home(id), () => idle(id));
      case 'preview':
        _plans = [];
        final targets = List<String>.from(
          a['ids'],
        ).toSet().map(apiTarget).toList();
        final pending = <HistoryPlan>[];
        for (final p in targets) {
          await idle(p.id);
          pending.add(HistoryPlan.preview(p.id, home(p.id)));
        }
        _plans = pending;
        return pending
            .map((p) => '${apiTarget(p.id).name} · ${p.count} 条会话')
            .join('\n');
      case 'clear':
        final approved = _plans;
        _plans = [];
        for (final plan in approved) {
          apiTarget(plan.id);
          if (plan.home != home(plan.id)) throw '窗口目录已变化，请重新核对聊天记录。';
        }
        final report = <String>[];
        for (final plan in approved) {
          final name = apiTarget(plan.id).name;
          try {
            final folder = await plan.clear(() => idle(plan.id));
            report.add(
              '$name：已清理 ${plan.count} 条会话${folder == null ? "" : "，恢复目录 $folder"}',
            );
          } catch (e) {
            report.add('$name：${message(e)}');
          }
        }
        return report.join('\n');
      default:
        throw '不支持的操作。';
    }
  }
}

String renderConfig(
  Profile p,
  String url,
  String existing, {
  required String model,
  required String catalogPath,
}) {
  if (p.bridge
      ? !RegExp(r'^http://127\.0\.0\.1:\d+/v1$').hasMatch(url)
      : url != p.checked().url) {
    throw '无法验证配置地址。';
  }
  final header = <String>[], sections = <String>[];
  bool root = true, skip = false;
  for (final raw in const LineSplitter().convert(existing)) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      skip = RegExp(r'^\[model_providers\.OpenAI[.\]]').hasMatch(line);
      root = false;
    }
    if (skip ||
        line.isEmpty ||
        line == '# MuxWing' ||
        line == '# $_legacyDataDirectory') {
      continue;
    }
    if (root &&
        [
          'model',
          'model_provider',
          'model_reasoning_effort',
          'model_catalog_json',
        ].contains(line.split('=').first.trim())) {
      continue;
    }
    (root ? header : sections).add(raw);
  }
  return [
    '# MuxWing',
    'model_provider = "OpenAI"',
    'model = ${jsonEncode(model)}',
    'model_catalog_json = ${jsonEncode(catalogPath)}',
    ...header,
    '',
    '[model_providers.OpenAI]',
    'name = "OpenAI"',
    'base_url = "$url"',
    'wire_api = "responses"',
    'requires_openai_auth = false',
    'env_key = "MUXWING_PROVIDER_API_KEY"',
    'supports_websockets = false',
    '',
    ...sections,
    '',
  ].join('\n');
}
