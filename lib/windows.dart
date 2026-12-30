import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as path;
import 'bridge.dart';
import 'history.dart';
import 'model.dart';

void atomic(File target, Object data) {
  final tmp = File('${target.path}.${uuid()}.tmp');
  try {
    tmp.createSync(exclusive: true);
    tmp.writeAsStringSync(
      data is String ? data : jsonEncode(data),
      flush: true,
    );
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
  WindowsHost(this.args, {Backend? platform, String? directory})
    : native = platform ?? ((m, a) => channel.invokeMethod(m, a)),
      root =
          directory ??
          (args.contains('--preview')
              ? Directory.systemTemp.createTempSync().path
              : path.join(
                  Platform.environment['LOCALAPPDATA']!,
                  'ChatGPT Switcher',
                ));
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
  Future<Json> readKeys() async {
    if (!keys.existsSync()) return {};
    final Uint8List plain = await native('decrypt', {
      'data': keys.readAsBytesSync(),
    });
    return jsonDecode(utf8.decode(plain));
  }

  Future<void> writeKeys(Json values) async {
    final Uint8List encrypted = await native('encrypt', {
      'data': Uint8List.fromList(utf8.encode(jsonEncode(values))),
    });
    final tmp = File(path.join(root, '${uuid()}.tmp'));
    try {
      tmp.createSync(exclusive: true);
      tmp.writeAsBytesSync(encrypted, flush: true);
      tmp.renameSync(keys.path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }

  Future<String> resolve(Profile p, String typed) async {
    if (typed.isNotEmpty) return validKey(typed);
    final old = entries[p.id];
    if (old == null || !old.hasKey) throw '请填写 API Key。';
    if (p.url != old.url) throw '端点已变化，请为新地址重新输入 API Key。';
    return validKey((await readKeys())[reference(old)] ?? '');
  }

  Future<void> save(Profile? p, String id, String key) async {
    final old = entries[id];
    if (p != null &&
        entries.values.any(
          (q) => q.id != id && q.name.toLowerCase() == p!.name.toLowerCase(),
        )) {
      throw '这个名称已被使用，请换一个名称。';
    }
    final current = await readKeys();
    final updated = {...current};
    final next = {...entries};
    if (p != null) {
      final secret = await resolve(p, key);
      final change =
          key.isNotEmpty ||
          p.model != old?.model ||
          p.responses != old?.responses ||
          jsonEncode(p.compact) != jsonEncode(old?.compact) ||
          p.url != old?.url;
      p = Profile.from({
        ...p.toJson(),
        'revision': change ? uuid() : old!.revision,
        'keyID': key.isEmpty ? old!.keyID : uuid(),
      });
      next[id] = p;
      if (key.isNotEmpty) {
        updated[reference(p)] = secret;
        await writeKeys(updated);
      }
    } else {
      next.remove(id);
    }
    try {
      atomic(registry, next.values.toList());
    } catch (_) {
      if (key.isNotEmpty) await writeKeys(current);
      rethrow;
    }
    entries
      ..clear()
      ..addAll(next);
    if (old != null && old.keyID != p?.keyID) {
      updated.remove(reference(old));
      await writeKeys(updated);
    }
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
                p.bridge && !bridges.containsKey(id)),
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
    if (options != null) {
      final stock = stockCli(exe);
      final helper = path.join(
        path.dirname(Platform.resolvedExecutable),
        'SwitcherCompact.exe',
      );
      if (!File(helper).existsSync()) {
        throw '找不到自动压缩组件或内置 Codex CLI。请更新切换器，或关闭该配置的自动压缩。';
      }
      checkPath(home(id));
      overrides.addAll({
        'CODEX_CLI_PATH': helper,
        'CODEX_APP_RUNTIME_CLI_PATH': helper,
        'SWITCHER_STOCK_CLI': stock,
        'SWITCHER_COMPACT_RUN': shared ? p!.revision : uuid(),
        if (shared) ...{
          'MUXWING_TOKEN': args['token'],
          'MUXWING_PORT': args['port'].toString(),
        },
        'SWITCHER_COMPACT_LIMIT': options.threshold.toString(),
        'SWITCHER_COMPACT_RESUME': options.resume ? '1' : '0',
      });
    }
    var key = shared || p == null ? '' : await resolve(p, '');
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
          final catalog = File(path.join(work, 'switcher-models.json'));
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
          if (key.isNotEmpty) 'SWITCHER_PROVIDER_API_KEY': key,
          if (p != null) ...{
            ...overrides,
            'CODEX_APP_SERVER_FORCE_CLI': '1',
            'CODEX_APP_SERVER_USE_LOCAL_DAEMON': '0',
          },
        },
      );
      for (var i = 0; i < 60; i++) {
        await Future.delayed(const Duration(milliseconds: 200));
        final live = await native('inspect', {'pid': process.pid, 'dir': dir});
        if (live['pid'] != process.pid || live['verified'] != true) continue;
        if (p != null) {
          atomic(record(id), {
            'active': p.id,
            if (options != null)
              'compactRun': overrides['SWITCHER_COMPACT_RUN'],
            'revision': p.revision,
            'last': p.url,
            'pid': process.pid,
            'started': live['started'],
          });
          if (bridge != null) bridges[id] = bridge;
          bridge = null;
        }
        return;
      }
      throw '未能验证独立窗口。请检查客户端是否支持多开，已停止本地转接。';
    } finally {
      bridge?.stop();
    }
  }

  Future<dynamic> call(String method, Json a) async {
    final id = a['id'] as String? ?? '';
    if (['panel', 'hide', 'reveal', 'exit'].contains(method)) {
      return native(method, a);
    }
    if (method == 'officialIcon' || method == 'symbol') return null;
    if (method == 'load') {
      checkPath(root);
      Directory(root).createSync(recursive: true);
      checkPath(registry.path);
      checkPath(keys.path);
      if (!loaded && registry.existsSync()) {
        final items = <String, Profile>{};
        for (final row in jsonDecode(registry.readAsStringSync()) as List) {
          final p = Profile.from(row).checked();
          if (items.containsKey(p.id)) throw '重复配置，请检查 profiles.json。';
          items[p.id] = p;
        }
        entries.addAll(items);
      }
      loaded = true;
      final icon = args.indexOf('--icon');
      return {
        'compressionRoot': root,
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
          await save(null, id, '');
        } catch (e) {
          if (backup == null) rethrow;
          final reason = entries.containsKey(id) ? '配置删除失败' : '本地密钥清理失败';
          throw '已清理聊天记录，但$reason。恢复目录 $backup';
        }
        return backup;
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
    if (skip || line == '# ChatGPT Switcher' || line.isEmpty) continue;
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
    '# ChatGPT Switcher',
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
    'env_key = "SWITCHER_PROVIDER_API_KEY"',
    'supports_websockets = false',
    '',
    ...sections,
    '',
  ].join('\n');
}
