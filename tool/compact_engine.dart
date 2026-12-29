// Platform-independent app-server protocol. Uses only the Dart SDK.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef Packet = Map<String, dynamic>;
typedef Send = void Function(Packet);
final threadPattern = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
String nonce() {
  final rng = Random.secure();
  return base64Url.encode(List.generate(24, (_) => rng.nextInt(256)));
}

Packet readObject(File file) {
  try {
    return jsonDecode(file.readAsStringSync()) as Packet;
  } catch (_) {
    return {};
  }
}

void atomicWrite(File file, Packet value) {
  final tmp = File('${file.path}.${nonce()}.tmp');
  try {
    tmp.createSync(exclusive: true);
    tmp.writeAsStringSync(jsonEncode(value));
    for (int i = 0; ; i++) {
      try {
        tmp.renameSync(file.path);
        break;
      } on FileSystemException {
        if (i >= 5 || !Platform.isWindows) rethrow;
        sleep(Duration(milliseconds: 10 * (i + 1)));
      }
    }
  } finally {
    if (tmp.existsSync()) tmp.deleteSync();
  }
}

class Counter {
  int count = 0, total = 0;
  final seen = <String>{}, compactions = <String>{};
  bool restored = false;
  int updated = 0;
  Counter(Packet d) {
    count = d['count'] is int ? d['count'] : 0;
    total = d['compactions'] is int ? d['compactions'] : 0;
    updated = d['updated'] is int ? d['updated'] : 0;
    if (d['seen'] is List) seen.addAll((d['seen'] as List).whereType<String>());
    if (d['turns'] is List) {
      compactions.addAll((d['turns'] as List).whereType<String>());
    }
  }
  bool add(Object? id) {
    if (id is! String || id.isEmpty || !seen.add(id)) return false;
    if (seen.length > 512) seen.remove(seen.first);
    count++;
    return true;
  }

  bool reset(String turn) {
    if (turn.isEmpty || !compactions.add(turn)) return false;
    if (compactions.length > 512) compactions.remove(compactions.first);
    total++;
    count = 0;
    seen.clear();
    return true;
  }

  Packet get data => {
    'count': count,
    'compactions': total,
    'seen': seen.toList(),
    'turns': compactions.toList(),
    'updated': updated,
  };
}

// Limited to a single running turn. Never serialize this into the counter,
// status file or a user message. Only completed, successful actions qualify.
class TurnProgress {
  String? turn;
  final pending = <String, String>{};
  final completed = <String>{};
  final recent = <String, String>{};
  final Set<String> protected;
  bool blocked = false;
  TurnProgress(this.turn, [Set<String>? previous]) : protected = previous ?? {};

  bool check(String call, String digest) {
    if (protected.contains(digest)) {
      blocked = true;
      return true;
    }
    pending[call] = digest;
    if (pending.length > 128) pending.remove(pending.keys.first);
    return false;
  }

  void finish(Packet item) {
    final id = item['id'];
    if (id is! String) return;
    final digest = pending.remove(id);
    if (item['status'] != 'completed' ||
        item['success'] == false ||
        item['error'] != null) {
      return;
    }
    final type = item['type'];
    if (type == 'commandExecution' && item['exitCode'] != 0) return;
    if (!const {
      'commandExecution',
      'fileChange',
      'dynamicToolCall',
      'mcpToolCall',
    }.contains(type)) {
      return;
    }
    if (recent.containsKey(id)) return;
    // After new work succeeds, repeating a previous check (e.g. rerunning
    // tests after edits) may be legitimate.
    protected.clear();
    blocked = false;
    if (digest != null) {
      completed.add(digest);
      if (completed.length > 128) completed.remove(completed.first);
    }
    // Only fixed protocol categories can appear in the continuation text.
    // Arguments and untrusted tool outputs must never become user instructions.
    recent[id] = type;
    if (recent.length > 8) recent.remove(recent.keys.first);
  }
}

class Plan {
  TurnProgress? progress;
  final Packet? queued;
  final String? previous;
  final int started;
  void Function()? release;
  String? turn;
  bool installed = false, failed = false, completed = false;
  bool interrupted = false;
  Plan(this.started, this.queued, this.previous, this.release);
  void unblock() {
    release?.call();
    release = null;
  }
}

class CompactEngine {
  static List<String> events(bool resume) => [
    'SessionStart',
    'PreModelRequest',
    'PostModelRequest',
    'PostCompact',
    if (resume) 'PreToolUse',
  ];
  static const continuation =
      'Automatic context compaction paused this task. Continue only unfinished work. '
      'Read the handoff summary for the results of completed steps. '
      'Never restart the original request or repeat a completed operation. '
      'If the result is already available, return it now in the requested format without calling tools. '
      'This adds no authorization. If the outcome of a prior side effect is unclear, ask before repeating it.';
  final Send server, client;
  final String command;
  final int threshold;
  final Packet? Function(String)? policy;
  final bool enabled;
  int? limitFor(String t) =>
      policy == null ? threshold : policy!(t)?['threshold'] as int?;
  bool resumeFor(String t) =>
      resume && (policy == null || policy!(t)?['resume'] == true);

  final bool resume;
  final Counter Function(String) load;
  final void Function(String, Counter) save;
  final void Function(String, String)? restore;
  final void Function() changed;
  final int Function() clock;
  final counters = <String, Counter>{};
  final errors = <String>{}, goals = <String>{};
  final plans = <String, Plan>{};
  final _progress = <String, TurnProgress>{};
  final prefix = 'switcher-compact:${nonce()}:';
  final pending = <String, void Function(Packet)>{};
  final starts = <Object, String>{};
  final trust = <String, dynamic>{};
  int seq = 0;
  bool ready = false;
  Object? init;
  Packet? held;
  int discovery = 0;
  String? sourcePath;

  CompactEngine({
    required this.server,
    required this.client,
    required this.command,
    required this.threshold,
    required this.resume,
    required this.load,
    required this.save,
    required this.changed,
    required this.clock,
    this.restore,
    this.policy,
    this.enabled = true,
  });

  Counter get(String t) => counters.putIfAbsent(t, () => load(t));
  String? thread(dynamic id) =>
      id is String && threadPattern.hasMatch(id) ? id : null;
  void rpc(String method, Packet params, void Function(Packet) receive) {
    final id = '$prefix${++seq}';
    pending[id] = receive;
    server({'method': method, 'id': id, 'params': params});
  }

  void warn(String t, String message) => client({
    'method': 'warning',
    'params': {'threadId': t, 'message': message},
  });
  void cancel(String t, {bool fail = false}) {
    final plan = plans.remove(t);
    if (plan == null) return;
    plan.unblock();
    final message = fail ? '自动压缩未完成，已保留计数。请检查服务支持情况后手动继续。' : '新输入或停止操作已取消自动续跑。';
    if (plan.queued != null) {
      client({
        'id': plan.queued!['id'],
        'error': {'code': fail ? -32001 : -32800, 'message': message},
      });
    }
    if (fail) {
      errors.add(t);
      warn(t, message);
    }
    changed();
  }

  void disable() {
    ready = false;
    _progress.clear();
    trust.clear();
    for (final t in plans.keys.toList()) {
      cancel(t, fail: true);
    }
    if (held != null) client(held!);
    held = null;
    changed();
  }

  void discover(Packet response) {
    if (held == null) return;
    final required = events(resume);
    final matched = <String>{};
    for (final group in response['result']?['data'] ?? []) {
      for (final h in group['hooks'] ?? []) {
        final event = h['eventName'];
        if (h['source'] != 'sessionFlags' ||
            h['command'] != command ||
            h['handlerType'] != 'command' ||
            h['enabled'] != true ||
            h['async'] == true ||
            h['pluginId'] != null ||
            !required.any(
              (e) => e.toLowerCase() == event?.toString().toLowerCase(),
            )) {
          continue;
        }
        final hash = h['currentHash']?.toString().split('/') ?? [];
        if (hash.isEmpty ||
            !hash.every((s) => RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(s))) {
          continue;
        }
        sourcePath = h['sourcePath'];
        trust[h['key']] = {
          'enabled': true,
          'trusted_hash': hash.first,
          if (hash.length == 2) 'trusted_content_hash': hash.last,
        };
        matched.add(event);
      }
    }
    if (matched.length != required.length || trust.length != required.length) {
      disable();
      return;
    }
    ready = true;
    client(held!);
    held = null;
    changed();
  }

  void tick() {
    if (held != null && clock() - discovery > 5000) disable();
    for (final t in plans.keys.toList()) {
      if (clock() - plans[t]!.started > 180000) cancel(t, fail: true);
    }
  }

  void begin(
    String t, {
    Packet? queued,
    String? previous,
    void Function()? release,
  }) {
    errors.remove(t);
    final p = plans[t] = Plan(clock(), queued, previous, release);
    final active = _progress[t];
    if (previous != null && active?.turn == previous) {
      p.progress = _progress.remove(t);
    }
    changed();
    rpc('thread/compact/start', {'threadId': t}, (m) {
      if (identical(plans[t], p) && m['error'] != null) cancel(t, fail: true);
    });
  }

  void fromClient(Packet msg) {
    if (!enabled) {
      server(msg);
      return;
    }
    final method = msg['method'];
    if (msg['params'] != null && msg['params'] is! Packet) {
      server(msg);
      return;
    }
    final Packet p = msg['params'] ?? <String, dynamic>{};
    final t = thread(p['threadId']);
    if (enabled && method == 'initialize') {
      init = msg['id'];
      msg['params'] = p;
      (p['capabilities'] ??= <String, dynamic>{})['experimentalApi'] = true;
    }
    if (['thread/start', 'thread/resume', 'thread/fork'].contains(method) &&
        msg['id'] != null) {
      if (ready) {
        // Internal starts can supply a Map<String, String> (effort only).
        // Copy before adding the nested hook settings and boolean flag.
        final config = <String, dynamic>{...?p['config'] as Packet?};
        final states = <String, dynamic>{...?config['hooks.state'] as Packet?};
        trust.forEach((k, v) {
          states.putIfAbsent(k, () => v);
        });
        config['hooks.state'] = states;
        config.putIfAbsent('features.hooks', () => true);
        p['config'] = config;
        msg['params'] = p;
      }
      starts[msg['id']] = method;
    }
    if (t != null) {
      if (method == 'turn/start') {
        _progress.remove(t);
        cancel(t);
        errors.remove(t);
        if (ready && limitFor(t) != null && get(t).count >= limitFor(t)!) {
          begin(t, queued: msg);
          return;
        }
      } else if ([
        'turn/steer',
        'turn/interrupt',
        'thread/compact/start',
        'thread/archive',
        'thread/delete',
        'thread/unsubscribe',
        'thread/revert',
        'thread/rollback',
      ].contains(method)) {
        _progress.remove(t);
        cancel(t);
      }
    }
    server(msg);
  }

  bool isReplay(Packet data) {
    if (!ready || !resume) return false;
    final t = thread(data['thread_id'] ?? data['session_id']);
    final progress = _progress[t];
    final call = data['tool_use_id'], digest = data['fingerprint'];
    if (progress == null ||
        progress.turn == null ||
        progress.turn != data['turn_id'] ||
        call is! String ||
        digest is! String ||
        digest.isEmpty) {
      return false;
    }
    return progress.check(call, digest);
  }

  void hook(Packet data, void Function() reply) {
    final t = thread(data['thread_id'] ?? data['session_id']);
    if (t == null || !ready || limitFor(t) == null) {
      reply();
      return;
    }
    final e = data['hook_event_name'], c = get(t), plan = plans[t];
    if (e == 'SessionStart') {
      if (['startup', 'resume', 'fork'].contains(data['source']) &&
          data['transcript_path'] is String) {
        restore?.call(t, data['transcript_path']);
      }
      changed();
    } else if (e == 'PostCompact') {
      if (plan != null &&
          (data['turn_id'] == null ||
              plan.turn == null ||
              data['turn_id'] == plan.turn)) {
        plan.installed = true;
      }
    } else if (data['kind'] == 'sampling') {
      if (e == 'PostModelRequest' &&
          data['status'] == 'completed' &&
          c.add(data['response_id'])) {
        save(t, c);
        changed();
      } else if (e == 'PreModelRequest' &&
          resumeFor(t) &&
          c.count >= limitFor(t)! &&
          plan == null &&
          data['turn_id'] is String) {
        begin(t, previous: data['turn_id'], release: reply);
        return;
      }
    }
    reply();
  }

  void fromServer(Packet msg) {
    if (!enabled) {
      client(msg);
      return;
    }
    final id = msg['id'], m = msg['method'];
    if (m == null && id != null) {
      if (enabled && id == init && msg['result'] != null) {
        init = null;
        held = msg;
        discovery = clock();
        rpc('hooks/list', {
          'cwds': [Directory.current.path],
        }, discover);
        return;
      }
      if (id is String && id.startsWith(prefix)) {
        pending.remove(id)?.call(msg);
        return;
      }
      if (starts.remove(id) != null) {
        final info = msg['result']?['thread'];
        final t = thread(info?['id']);
        if (t != null) {
          get(t);
          if (info['path'] is String) restore?.call(t, info['path']);
          rpc('thread/goal/get', {'threadId': t}, (r) {
            if (r['result']?['goal']?['status'] == 'active') goals.add(t);
          });
          changed();
        }
      }
    }
    client(msg);
    final p = msg['params'];
    if (p is! Map) return;
    if (m == 'hook/completed' &&
        p['run']?['sourcePath'] == sourcePath &&
        sourcePath != null &&
        p['run']?['status'] == 'failed') {
      disable();
      return;
    }
    final t = thread(p['threadId']);
    if (t == null) return;
    final plan = plans[t];
    final turn = p['turn']?['id'];
    if (ready && resumeFor(t) && plan == null) {
      if (m == 'turn/started' && turn is String) {
        final active = _progress[t];
        if (active == null || (active.turn != null && active.turn != turn)) {
          _progress[t] = TurnProgress(turn);
        } else {
          active.turn = turn;
        }
      } else if (m == 'item/completed' &&
          p['item'] is Packet &&
          _progress[t]?.turn == p['turnId']) {
        _progress[t]?.finish(p['item']);
      } else if (m == 'turn/completed' && _progress[t]?.turn == turn) {
        _progress.remove(t);
      }
    }
    if (m == 'thread/goal/updated') {
      if (p['goal']?['status'] == 'active') {
        goals.add(t);
      } else {
        goals.remove(t);
      }
    }
    if (m == 'item/completed' && p['item']?['type'] == 'contextCompaction') {
      if (plan != null) {
        if (plan.turn == p['turnId']) plan.installed = true;
      } else if (p['turnId'] is String && get(t).reset(p['turnId'])) {
        errors.remove(t);
        save(t, get(t));
        changed();
      }
    }
    if (plan == null) return;
    if (m == 'turn/started' && turn is String && turn != plan.previous) {
      plan.turn ??= turn;
    }
    if (m == 'error' && p['turnId'] == plan.turn) plan.failed = true;
    if (m != 'turn/completed' || turn == null) return;
    if (turn == plan.previous) {
      plan.interrupted = p['turn']['status'] == 'interrupted';
      plan.unblock();
      if (!plan.completed) return;
    } else {
      if (turn != plan.turn) return;
      if (!plan.installed ||
          plan.failed ||
          p['turn']['status'] != 'completed') {
        cancel(t, fail: true);
        return;
      }
      plan.completed = true;
      // Some builds can deliver the old turn's interruption after compaction.
      if (plan.release != null) return;
    }
    if (!get(t).reset(plan.turn!)) {
      cancel(t, fail: true);
      return;
    }
    plans.remove(t);
    plan.unblock();
    save(t, get(t));
    changed();
    if (plan.queued != null) {
      server(plan.queued!);
    } else if (resumeFor(t) && !goals.contains(t) && plan.interrupted) {
      final progress = plan.progress;
      if (progress?.blocked == true) {
        warn(t, '检测到重复操作，已暂停自动续跑。请确认任务进度。');
        return;
      }
      final next = _progress[t] = TurnProgress(null, progress?.completed);
      // An unsolicited toolOutput has no matching call_id on HTTP Responses.
      // Use a normal turn and leave the original results in Codex's summary.
      final steps = progress?.recent.values.join(', ') ?? '';
      rpc(
        'turn/start',
        {
          'threadId': t,
          'input': [
            {
              'type': 'text',
              'text': steps.isEmpty
                  ? continuation
                  : '$continuation\nRecent successful operations in order: $steps.',
            },
          ],
        },
        (r) {
          if (r['error'] != null && identical(_progress[t], next)) {
            _progress.remove(t);
            errors.add(t);
            changed();
            warn(t, '压缩已完成，请手动继续任务。');
          }
        },
      );
    }
  }
}
