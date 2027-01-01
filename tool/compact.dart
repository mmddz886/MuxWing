// Standalone CLI sidecar. No Flutter engine, Python installation or global plugin.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:muxwing/compact_storage.dart';
import 'compact_engine.dart';
import 'mux.dart';
import 'handoff.dart';
import 'gateway.dart';
import 'speed_picker.dart';

final env = Platform.environment;
final sep = Platform.pathSeparator;
const fields = [
  'hook_event_name',
  'kind',
  'status',
  'source',
  'thread_id',
  'session_id',
  'turn_id',
  'response_id',
  'transcript_path',
  'tool_use_id',
];

// Only a digest crosses the hook socket. Ignore JSON object key order, but
// keep list order, types, tool names and working directories distinct.
String? toolFingerprint(Packet input) {
  if (input['tool_name'] is! String || !input.containsKey('tool_input')) {
    return null;
  }
  Object? sorted(Object? value) {
    if (value is List) return value.map(sorted).toList();
    if (value is Packet) {
      return {for (final k in value.keys.toList()..sort()) k: sorted(value[k])};
    }
    return value;
  }

  final data = [input['cwd'], input['tool_name'], sorted(input['tool_input'])];
  return sha256.convert(utf8.encode(jsonEncode(data))).toString();
}

String hookCommand(String path) {
  final args = [Platform.resolvedExecutable, '--muxwing-hook', path];
  if (Platform.isWindows) {
    final quoted = args.map((a) => "'${a.replaceAll("'", "''")}'").join(' ');
    final script = '& $quoted; exit \$LASTEXITCODE';
    final encoded = base64Encode(
      script.codeUnits.expand((n) => [n & 255, n >> 8]).toList(),
    );
    return 'powershell.exe -NoProfile -NonInteractive -EncodedCommand $encoded';
  }
  return args.map((a) => "'${a.replaceAll("'", "'\\''")}'").join(' ');
}

Future<void> hook(String path) async {
  final info = readObject(File(path));
  final Packet input = jsonDecode(await stdin.transform(utf8.decoder).join());
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    info['port'],
    timeout: const Duration(seconds: 3),
  );
  try {
    socket.add(
      utf8.encode(
        '${jsonEncode({'key': info['key'], if (input['hook_event_name'] == 'PreToolUse') 'fingerprint': toolFingerprint(input), for (final k in fields)
          if (input.containsKey(k)) k: input[k]})}\n',
      ),
    );
    await socket.flush();
    final reply = await socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 40));
    if (reply == 'duplicate' && input['hook_event_name'] == 'PreToolUse') {
      stdout.writeln(
        jsonEncode({
          'hookSpecificOutput': {
            'hookEventName': 'PreToolUse',
            'permissionDecision': 'deny',
            'permissionDecisionReason':
                'This exact operation already succeeded before automatic compaction. Do not retry it. Use the checkpoint and summary to finish the original task.',
          },
        }),
      );
    } else {
      if (reply != 'ok') throw const FormatException();
      stdout.writeln('{}');
    }
  } finally {
    socket.destroy();
  }
}

Future<void> handle(Socket socket, String key, CompactEngine engine) async {
  var verified = false;
  try {
    final line = await socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 4));
    final Packet data = jsonDecode(line);
    if (data.remove('key') != key) return;
    verified = true;
    if (data['hook_event_name'] == 'PreToolUse') {
      socket.writeln(engine.isReplay(data) ? 'duplicate' : 'ok');
    } else {
      final done = Completer<void>();
      engine.hook(data, () {
        if (!done.isCompleted) done.complete();
      });
      await done.future.timeout(const Duration(seconds: 39));
      socket.writeln('ok');
    }
    await socket.flush();
  } catch (_) {
    if (verified) engine.disable();
  } finally {
    await socket.close();
  }
}

bool wraps(List<String> args) {
  final i = args.indexOf('app-server');
  if (i < 0 ||
      args.any(
        [
          'generate-json-schema',
          'generate-ts',
          '--print-startup-config',
          'daemon',
          'proxy',
          '--version',
          '--help',
        ].contains,
      )) {
    return false;
  }
  for (var j = i + 1; j < args.length; j++) {
    if (args[j] == '--listen' && args.elementAtOrNull(j + 1) != 'stdio://') {
      return false;
    }
    if (args[j].startsWith('--listen=') && args[j] != '--listen=stdio://') {
      return false;
    }
  }
  return true;
}

Map<String, String> cliEnvironment(Map<String, String> source, String stock) {
  final shared = source.containsKey('MUXWING_PORT');
  return {
    ...source,
    'CODEX_CLI_PATH': stock,
    'CODEX_APP_RUNTIME_CLI_PATH': stock,
  }..removeWhere((key, _) {
    final name = key.toUpperCase();
    if (name == 'MUXWING_PROVIDER_API_KEY') return shared;
    return name.startsWith('MUXWING_');
  });
}

Future<void> run(List<String> args) async {
  final stock = env['MUXWING_STOCK_CLI']!;
  final shared = env.containsKey('MUXWING_PORT');
  if (shared && args.contains('app-server') && !wraps(args)) {
    throw const FormatException();
  }
  if (FileSystemEntity.identicalSync(stock, Platform.resolvedExecutable)) {
    throw StateError('recursive CLI');
  }
  final childEnv = cliEnvironment(env, stock);
  Future<void> direct() async {
    if (shared && wraps(args)) throw const FormatException();
    final p = await Process.start(
      stock,
      args,
      mode: ProcessStartMode.inheritStdio,
      environment: childEnv,
      includeParentEnvironment: false,
    );
    exit(await p.exitCode);
  }

  final home = env['CODEX_HOME'];
  final run = env['MUXWING_COMPACT_RUN'];
  final limit = int.tryParse(env['MUXWING_COMPACT_LIMIT'] ?? '') ?? 0;
  final compact = run != null && limit >= 2 && limit <= 95;
  final provider = shared ? null : env['MUXWING_SPEED_PROVIDER'];
  final speed =
      provider != null && RegExp(r'^mw_[0-9a-f]{24}$').hasMatch(provider);
  if (!wraps(args) || home == null || (!compact && !speed)) {
    return direct();
  }
  final user = env[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  if (user != null &&
      Directory('$user$sep.codex').existsSync() &&
      FileSystemEntity.identicalSync(home, '$user$sep.codex')) {
    return direct();
  }
  late final Directory root;
  final instance = nonce();
  File? status;
  File file(String t) => compactFile(root, '$t.json');
  try {
    root = compactDirectory(home);
    root.createSync(recursive: true);
    if (FileSystemEntity.isLinkSync(root.path)) {
      throw const FileSystemException('压缩数据目录异常。');
    }
  } catch (_) {
    return direct();
  }
  MuxRouter? router;
  ThreadGateway? gateway;
  late CompactEngine engine;
  void write(IOSink sink, Packet msg) =>
      sink.add(utf8.encode('${jsonEncode(msg)}\n'));
  void output(Packet msg) => write(stdout, msg);
  // Speed comes from the API profile. Desktop keeps one real model entry.
  final fast = env['MUXWING_SPEED_FAST'] == '1';
  SpeedPicker? picker = speed
      ? SpeedPicker(
          output,
          standalone: provider,
          enabled: (_) => fast,
          hasFast: fast,
        )
      : null;
  void toDesktop(Packet msg) => (picker?.fromServer ?? output)(msg);
  final custom = <String>[];
  if (shared) {
    final channel = MuxChannel(
      int.parse(env['MUXWING_PORT']!),
      env['MUXWING_TOKEN']!,
    );
    final manifest = await channel.request('routes');
    final Packet routes = manifest['routes'];
    if (manifest['speedPicker'] == true) {
      picker = SpeedPicker(
        output,
        enabled: (model) => routes[model.split('/').first]?['fastMode'] == true,
        hasFast: routes.values.any((route) => route['fastMode'] == true),
        boundProvider: (id) => router?.bindings[id],
      );
    }
    final summaryEnv = Map<String, String>.of(childEnv);
    router = MuxRouter(
      routes,
      manifest['official'] == true,
      channel,
      (m) => engine.fromClient(m),
      toDesktop,
      flushClient: stdout.flush,
      preferredTier: picker?.preferredTier,
      suggestApiOnly: manifest['suggestApiOnly'] == true,
      storage: root,
      refreshing: manifest['refreshing'] == true,
      summarize: manifest['handoff'] == true
          ? (site, model, text) => isolatedSummary(
              stock,
              summaryEnv,
              site,
              routes[site],
              model,
              text,
            )
          : null,
      compacting: (id) => engine.busy(id),
    );
    gateway = await ThreadGateway.start(router);
    for (final id in routes.keys) {
      final key = 'MUXWING_${id.toUpperCase()}';
      final port = gateway.server.port;
      childEnv[key] = gateway.credentials[id]!;
      custom.addAll([
        '-c',
        'model_providers.$id={name="MuxWing API",base_url="http://127.0.0.1:$port/v1",wire_api="responses",env_key="$key",requires_openai_auth=false,supports_websockets=false}',
      ]);
    }
    custom.addAll(['-c', 'model_provider="${router.primary}"']);
    if (!router.official) {
      // Desktop disables the entire local composer for an exhausted ChatGPT
      // account, before thread/start. Keep the shared history and route files,
      // but do not load or replace the mixed window's saved login for this run.
      custom.addAll(['-c', 'cli_auth_credentials_store="ephemeral"']);
    }
  }
  final enabled = router == null
      ? compact
      : router.routes.values.any((r) => r['compact'] != null);
  ServerSocket? listener;
  Directory? ipc;
  final key = nonce();
  var command = '';
  if (enabled) {
    try {
      ipc = Directory.systemTemp.createTempSync('muxwing-compact-');
      listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final info = File('${ipc.path}${sep}channel.json');
      atomicWrite(info, {'key': key, 'port': listener.port});
      command = hookCommand(info.path);
    } catch (_) {
      await listener?.close();
      await gateway?.stop();
      return direct();
    }
  }
  final resume = router == null
      ? env['MUXWING_COMPACT_RESUME'] == '1'
      : router.routes.values.any((r) => r['compact']?['resume'] == true);
  final midTask = router == null
      ? env['MUXWING_COMPACT_MID_TASK'] == null
            ? resume
            : env['MUXWING_COMPACT_MID_TASK'] == '1'
      : router.routes.values.any(
          (r) => (r['compact']?['midTask'] ?? r['compact']?['resume']) == true,
        );
  final options = [
    ...args,
    ...custom,
    if (enabled) ...[
      '-c',
      'features.hooks=true',
      // Preserve the provider ID (history), route and credentials. The literal
      // name OpenAI selects remote compaction v2, which requires a special item.
      if (!shared) ...['-c', 'model_providers.OpenAI.name="MuxWing API"'],
      for (final event in CompactEngine.events(resume)) ...[
        '-c',
        'hooks.$event=[{hooks=[{type="command",command=${jsonEncode(command)},timeout=${event == 'PreModelRequest' ? 45 : 30}}]}]',
      ],
    ],
  ];
  final p = await Process.start(
    stock,
    options,
    environment: childEnv,
    includeParentEnvironment: false,
  );
  final clock = Stopwatch()..start();
  bool stopped = false;
  Timer? pending;
  void publish() {
    if (!enabled || run == null) return;
    pending?.cancel();
    pending = null;
    try {
      status = File(
        '${statusDirectory(root, run, create: true).path}$sep$instance.json',
      );
      for (final entry in engine.counters.entries) {
        engine.checkProvider(entry.key, entry.value);
      }
      atomicWrite(status!, {
        'run': run,
        'ready': engine.ready && !stopped,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threshold': limit,
        if (shared) 'shared': true,
        'threads': {
          for (final e in engine.counters.entries)
            if (!shared || engine.limitFor(e.key) != null)
              e.key: {
                if (shared) ...{
                  'threshold': engine.limitFor(e.key),
                  'provider': router?.bindings[e.key],
                },
                'updated': e.value.eventTime > e.value.updated
                    ? e.value.eventTime
                    : e.value.updated,
                'countUpdated': e.value.updated,
                'mode': engine.modeFor(e.key),
                'percent': engine.percentFor(e.key),
                'resume': engine.resumeFor(e.key),
                'midTask': engine.midTaskFor(e.key),
                'source': e.value.source,
                'trigger': e.value.trigger,
                'pendingTrigger': engine.plans[e.key]?.trigger,
                'used': e.value.used,
                'window': e.value.window,
                if (engine.errors.contains(e.key))
                  'reason': engine.reasons[e.key],
                'count': e.value.count,
                'compactions': e.value.total,
                'phase': engine.turnLimited.contains(e.key)
                    ? 'limit'
                    : engine.plans.containsKey(e.key)
                    ? 'compacting'
                    : engine.errors.contains(e.key)
                    ? 'error'
                    : engine.awaitingContinuation.contains(e.key)
                    ? 'paused'
                    : engine.restoring.containsKey(e.key)
                    ? 'restoring'
                    : e.value.missingHooks
                    ? 'unavailable'
                    : e.value.uncertain
                    ? 'uncertain'
                    : 'idle',
              },
        },
      });
    } on FormatException {
      stderr.writeln('Invalid compact run.');
    } on FileSystemException {
      stderr.writeln('Cannot write compact status.');
    }
  }

  void save(String tid, Counter c) {
    final now = DateTime.now().millisecondsSinceEpoch;
    c.updated = now > c.updated ? now : c.updated + 1;
    try {
      atomicWrite(file(tid), c.data);
    } on FileSystemException {
      stderr.writeln('Cannot persist compact counter.');
    }
  }

  void restore(String tid, String path) {
    final c = engine.get(tid);
    if (c.restored) return;
    final source = File(path);
    try {
      if (!path.endsWith('$tid.jsonl') ||
          !source.resolveSymbolicLinksSync().startsWith(
            '${Directory(home).resolveSymbolicLinksSync()}${sep}sessions$sep',
          ) ||
          source.lastModifiedSync().millisecondsSinceEpoch <= c.updated) {
        return;
      }
    } on FileSystemException {
      return;
    }
    // Read historical metadata incrementally. A late scan cannot overwrite live counts.
    c.restored = true;
    final stamp = c.updated;
    bool current() =>
        !stopped &&
        identical(engine.counters[tid], c) &&
        engine.restoring.containsKey(tid);
    engine.restoring[tid] = clock.elapsedMilliseconds;
    unawaited(() async {
      final history = Counter({});
      bool known = false;
      try {
        await for (final line
            in source
                .openRead()
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          if (!current() || c.updated != stamp) {
            return;
          }
          try {
            final row = jsonDecode(line);
            if (row['type'] == 'compacted') {
              history.reset('history-${history.total}');
              known = true;
            } else if (row['type'] == 'token_usage_record' &&
                history.add(row['payload']?['response_id'])) {
              known = true;
            }
          } catch (_) {}
        }
        if (!current() ||
            !known ||
            c.updated != stamp ||
            history.total < c.total ||
            (history.total == c.total && history.count < c.count)) {
          return;
        }
        if (history.total > c.total) {
          c.source = null;
          c.trigger = null;
          c.clearUsage();
        }
        c.count = history.count;
        c.total = history.total;
        c.seen
          ..clear()
          ..addAll(history.seen);
        save(tid, c);
        publish();
      } catch (_) {
        if (current()) engine.restored(tid, degraded: true);
      } finally {
        if (current()) engine.restored(tid);
      }
    }());
  }

  engine = CompactEngine(
    enabled: enabled,
    policy: router?.options,
    provider: (t) => router?.bindings[t],
    server: (m) => write(p.stdin, m),
    client: router?.fromServer ?? toDesktop,
    command: command,
    threshold: limit,
    mode: env['MUXWING_COMPACT_MODE'] ?? 'count',
    percent: (int.tryParse(env['MUXWING_COMPACT_PERCENT'] ?? '') ?? 80).clamp(
      1,
      95,
    ),
    resume: resume,
    midTask: midTask,
    clock: () => clock.elapsedMilliseconds,
    load: (t) => Counter(readObject(file(t))),
    save: save,
    restore: restore,
    changed: () {
      pending ??= Timer(const Duration(milliseconds: 60), publish);
    },
  );
  publish();
  final heartbeat = !enabled
      ? null
      : Timer.periodic(const Duration(seconds: 2), (_) => publish());
  final timeout = !enabled
      ? null
      : Timer.periodic(const Duration(milliseconds: 250), (_) => engine.tick());
  listener?.listen((s) => handle(s, key, engine));
  final forward = router?.fromClient ?? engine.fromClient;
  void feed(String line, bool fromClient) {
    final sink = fromClient ? p.stdin : stdout;
    try {
      final packet = jsonDecode(line);
      if (packet is Packet) {
        if (fromClient) {
          if (picker != null) {
            picker.fromClient(packet, forward);
          } else {
            forward(packet);
          }
        } else {
          engine.fromServer(packet);
        }
        return;
      }
    } catch (_) {
      if (shared || picker != null) {
        stderr.writeln('MuxWing protocol mismatch. Stopping session.');
        p.kill();
        return;
      }
      // Do not replay a turn after a protocol failure.
      engine.disable();
      if (!fromClient || line.contains('"turn/start"')) return;
    }
    if (shared || picker != null) {
      p.kill();
      return;
    }
    sink.add(utf8.encode('$line\n'));
  }

  final incoming = stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (l) => feed(l, true),
        onDone: () {
          p.stdin.close();
          Timer(const Duration(seconds: 5), () {
            if (!stopped) p.kill();
          });
        },
      );
  final err = p.stderr.forEach(stderr.add);
  p.stdin.done.catchError((Object _) {});
  await p.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .forEach((l) => feed(l, false));
  final code = await p.exitCode;
  stopped = true;
  heartbeat?.cancel();
  timeout?.cancel();
  publish();
  try {
    status?.deleteSync();
    status?.parent.deleteSync();
  } on FileSystemException {
    // Other instances can still be active in this run.
  }
  unawaited(incoming.cancel());
  await listener?.close();
  await gateway?.stop();
  try {
    ipc?.deleteSync(recursive: true);
  } catch (_) {}
  await err;
  await stdout.flush();
  exit(code);
}

Future<void> main(List<String> args) async {
  try {
    if (args.length == 2 && args.first == '--muxwing-hook') {
      await hook(args.last);
      return;
    }
    await run(args);
  } catch (_) {
    stderr.writeln('MuxWing compact helper failed.');
    exitCode = 1;
  }
}
