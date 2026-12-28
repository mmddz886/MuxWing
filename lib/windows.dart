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
  final plans = <HistoryPlan>[];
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
            p == null ||
            p.revision != rec['revision'] ||
            p.bridge && !bridges.containsKey(id),
      } else
        'occupied': live['pid'] != null || live['occupied'] == true,
    };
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

  Future<void> launch(String id, Json args) async {
    final s = await state(id);
    if ((s['pid'] ?? 0) != args['pid'] || s['occupied'] == true) {
      throw '客户端状态已变化或目录已被占用，请重试。';
    }
    final p = id == official ? null : entries[args['active']]!;
    if (s['pid'] != null &&
        (p == null || p.id == s['active'] && s['stale'] != true)) {
      await native('focus', {...s, 'dir': data(id)});
      return;
    }
    final exe = await executable();
    final overrides = <String, String>{};
    final options = p?.compact;
    if (options != null) {
      final resources = path.join(path.dirname(exe), 'resources');
      final helper = path.join(
        path.dirname(Platform.resolvedExecutable),
        'SwitcherCompact.exe',
      );
      final stock = [
        path.join(resources, 'codex-cli', 'bin', 'codex.exe'),
        path.join(resources, 'codex.exe'),
        path.join(resources, 'codex-cli', 'codex.exe'),
      ].where((f) => File(f).existsSync()).firstOrNull;
      if (stock == null || !File(helper).existsSync()) {
        throw '找不到自动压缩组件或内置 Codex CLI。请更新切换器，或关闭该配置的自动压缩。';
      }
      checkPath(home(id));
      overrides.addAll({
        'CODEX_CLI_PATH': helper,
        'CODEX_APP_RUNTIME_CLI_PATH': helper,
        'SWITCHER_STOCK_CLI': stock,
        'SWITCHER_COMPACT_RUN': uuid(),
        'SWITCHER_COMPACT_LIMIT': options.threshold.toString(),
        'SWITCHER_COMPACT_RESUME': options.resume ? '1' : '0',
      });
    }
    var key = p == null ? '' : await resolve(p, '');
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
        if (p.bridge) {
          bridge = await LocalBridge.start(p, key);
          key = bridge.token;
        }
        final config = File(path.join(work, 'config.toml'));
        checkPath(config.path);
        final existing = config.existsSync() ? config.readAsStringSync() : '';
        final text = renderConfig(p, bridge?.url ?? p.url, existing);
        if (existing.isNotEmpty && existing != text) {
          atomic(File(path.join(folder(id), 'previous-config.toml')), existing);
        }
        atomic(config, text);
      }
      final process = await Process.start(
        exe,
        ['--user-data-dir=$dir'],
        mode: ProcessStartMode.detached,
        environment: {
          'CODEX_HOME': work,
          'CODEX_ELECTRON_USER_DATA_PATH': dir,
          'SWITCHER_PROVIDER_API_KEY': key,
          'XINGCHI_API_KEY': '',
          'OPENAI_API_KEY': '',
          'OPENAI_BASE_URL': '',
          'CODEX_API_KEY': '',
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
    if ([
      'panel',
      'hide',
      'exit',
      'compactFront',
      'compactStrip',
    ].contains(method)) {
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
          for (final key in [official, ...entries.keys]) key: await state(key),
        };
      case 'resolve':
        return resolve(Profile.from(a['profile']).checked(), a['key'] ?? '');
      case 'save':
        final p = Profile.from(a['profile']).checked();
        await save(p, p.id, a['key']);
      case 'delete':
        await idle(id);
        for (final key in entries.keys) {
          if ((await state(key))['active'] == id) throw '请先退出使用该配置的客户端。';
        }
        await save(null, id, '');
      case 'launch':
        await launch(id, a);
      case 'quit':
        final s = await state(id);
        if (s['pid'] != a['pid']) throw '客户端已变化。';
        await stop(id, s);
      case 'import':
        if (id == official) throw '请选择 API 窗口。';
        await idle(id);
        return importSessions(home(a['from']), home(id), () => idle(id));
      case 'preview':
        plans.clear();
        for (final key in a['ids']) {
          await idle(key);
          plans.add(HistoryPlan.preview(key, home(key)));
        }
        return plans
            .map((p) => '${entries[p.id]?.name ?? "官方订阅"} · ${p.count} 条会话')
            .join('\n');
      case 'clear':
        final approved = plans.toList();
        plans.clear();
        final report = <String>[];
        for (final plan in approved) {
          final name = entries[plan.id]?.name ?? '官方订阅';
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

String renderConfig(Profile p, String url, String existing) {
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
    'model = "${p.effective}"',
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
