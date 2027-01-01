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
  bool restored = false, missingHooks = false, uncertain = false;
  int eventTime = 0;
  void touch() => eventTime = DateTime.now().millisecondsSinceEpoch;
  String? source, trigger, model, usageProvider;
  void selectModel(Object? next) {
    if (next is! String || next.isEmpty) return;
    if (model != null && model != next) clearUsage();
    model = next;
  }

  int? used, window;
  void clearUsage() {
    used = window = null;
  }

  int updated = 0;
  Counter(Packet d) {
    source = d['source'] is String ? d['source'] : null;
    trigger = ['context', 'count'].contains(d['trigger'])
        ? d['trigger'] as String
        : null;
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

  bool reset(String turn, {String? origin, String? cause}) {
    if (turn.isEmpty || !compactions.add(turn)) return false;
    if (compactions.length > 512) compactions.remove(compactions.first);
    total++;
    source = origin;
    trigger = origin == 'muxwing' ? cause : null;
    uncertain = false;
    clearUsage();
    count = 0;
    seen.clear();
    return true;
  }

  bool resetExternal(String turn, Object? item) => reset(
    item is String && item.isNotEmpty ? 'item:$item' : turn,
    origin: 'external',
  );

  Packet get data => {
    'count': count,
    if (source != null) 'source': source,
    if (trigger != null) 'trigger': trigger,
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
    // Keep the guard until the next explicit user task, including across
    // several summaries. Intervening work does not make a replay safe.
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
  String? trigger;
  final int started;
  void Function()? release;
  void Function()? preparationTimeout;
  String? turn;
  bool installed = false, failed = false, completed = false;
  bool interrupted = false, summaryStarted = false;
  String? request;
  Object? manualRequest;
  bool get manual => manualRequest != null;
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
  final int threshold, percent;
  final String mode;
  String modeFor(String t) =>
      policy == null ? mode : policy!(t)?['mode'] ?? 'count';
  int percentFor(String t) =>
      policy == null ? percent : policy!(t)?['percent'] ?? 80;
  bool due(String t) => triggerFor(t) != null;

  /// Explain the threshold that currently requests automatic compaction.
  /// Adaptive mode trusts usable context measurements and only falls back to
  /// generation counts when the current model/provider has no measurement.
  String? triggerFor(String t) {
    final limit = limitFor(t);
    if (!ready || limit == null || errors.contains(t)) return null;
    final c = get(t), strategy = modeFor(t);
    if (c.missingHooks) return null;
    checkProvider(t, c);
    final hasUsage = c.used != null && c.window != null;
    if (strategy != 'count' &&
        hasUsage &&
        c.used! * 100 >= c.window! * percentFor(t)) {
      return 'context';
    }
    if (strategy != 'context' &&
        (strategy != 'adaptive' || !hasUsage) &&
        c.count >= limit) {
      return 'count';
    }
    return null;
  }

  final Packet? Function(String)? policy;
  final String? Function(String)? provider;
  void checkProvider(String t, Counter c) {
    if (c.used != null && c.usageProvider != provider?.call(t)) c.clearUsage();
  }

  final bool enabled;
  int? limitFor(String t) =>
      policy == null ? threshold : policy!(t)?['threshold'] as int?;
  bool resumeFor(String t) =>
      midTaskFor(t) &&
      resume &&
      (policy == null || policy!(t)?['resume'] == true);

  bool midTaskFor(String t) {
    final route = policy?.call(t);
    return (midTask ?? resume) &&
        (policy == null || (route?['midTask'] ?? route?['resume']) == true);
  }

  final bool resume;
  final bool? midTask;
  final Counter Function(String) load;
  final void Function(String, Counter) save;
  final void Function(String, String)? restore;
  final void Function() changed;
  final int Function() clock;
  final counters = <String, Counter>{};
  final errors = <String>{}, goals = <String>{};
  final plans = <String, Plan>{};
  final reasons = <String, String>{};
  final turnLimited = <String>{}, awaitingContinuation = <String>{};
  final restoring = <String, int>{};
  final waiting = <String, List<Packet>>{};
  // Register before writing the request. A second submit can arrive before
  // the CLI replies, or while the first post-summary turn is still running.
  final draining = <String, ({Object? request, String? turn, int started})>{};
  final _earlyCompletions = <String, Map<String, bool>>{};
  final _interrupting = <String>{};
  // A cancelled summary can still be running while its interrupt is in flight.
  final _stoppedSummaries = <String, ({String turn, int since})>{};
  final withoutHooks = <Object>{};
  final rollback = <Object, String>{};
  final manualRequests = <Object, String>{};
  final retired = <String, Set<String>>{};
  void retire(String t, String turn) {
    final turns = retired[t] ??= {};
    turns.add(turn);
    if (turns.length > 32) turns.remove(turns.first);
  }

  bool busy(String t) =>
      plans.containsKey(t) ||
      waiting.containsKey(t) ||
      draining.containsKey(t) ||
      _stoppedSummaries.containsKey(t);

  void _clearDrain(String t) {
    _earlyCompletions.remove(t);
    _interrupting.remove(t);
    pending.remove(draining.remove(t)?.request);
  }

  void _confirmTurn(String t, String turn) {
    final completed = _earlyCompletions.remove(t)?[turn];
    draining[t] = (request: null, turn: turn, started: clock());
    if (completed != null) _completeDrain(t, completed);
  }

  void _completeDrain(String t, bool success) {
    _clearDrain(t);
    if (success && !turnLimited.contains(t)) {
      advance(t);
    } else {
      rejectWaiting(t, '上一轮未完成，后续消息未发送。', -32800);
    }
  }

  void restored(String t, {bool degraded = false}) {
    if (restoring.remove(t) == null) return;
    if (degraded) warn(t, '历史计数恢复未完成，本轮按已有计数判断。');
    changed();
    advance(t);
  }

  void advance(String t) {
    if (turnLimited.contains(t)) {
      rejectWaiting(t, '服务端会话轮数已达上限，后续消息未发送。请先手动 /compact。', -32001);
      return;
    }
    if (plans.containsKey(t) ||
        restoring.containsKey(t) ||
        draining.containsKey(t) ||
        _stoppedSummaries.containsKey(t)) {
      return;
    }
    final queue = waiting[t];
    if (queue == null) return;
    final msg = queue.removeAt(0);
    if (queue.isEmpty) waiting.remove(t);
    submit(t, msg);
  }

  void submit(String t, Packet msg) {
    _progress.remove(t);
    awaitingContinuation.remove(t);
    final params = msg['params'];
    counters[t]?.selectModel(
      params['model'] ?? params['collaborationMode']?['settings']?['model'],
    );
    if (due(t)) {
      begin(t, queued: msg);
    } else {
      dispatch(t, msg);
    }
  }

  void dispatch(String t, Packet msg) {
    if (ready && limitFor(t) != null && msg['id'] != null) {
      draining[t] = (request: msg['id'], turn: null, started: clock());
    }
    server(msg);
  }

  void rejectWaiting(String t, String message, int code) {
    for (final msg in waiting.remove(t) ?? const <Packet>[]) {
      client({
        'id': msg['id'],
        'error': {'code': code, 'message': message},
      });
    }
  }

  final _progress = <String, TurnProgress>{};
  final prefix = 'muxwing-compact:${nonce()}:';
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
    this.mode = 'count',
    this.percent = 80,
    required this.resume,
    this.midTask,
    required this.load,
    required this.save,
    required this.changed,
    required this.clock,
    this.restore,
    this.policy,
    this.provider,
    this.enabled = true,
  });

  Counter get(String t) => counters.putIfAbsent(t, () => load(t));
  String? thread(dynamic id) =>
      id is String && threadPattern.hasMatch(id) ? id : null;
  String rpc(String method, Packet params, void Function(Packet) receive) {
    final id = '$prefix${++seq}';
    pending[id] = receive;
    server({'method': method, 'id': id, 'params': params});
    return id;
  }

  void warn(String t, String message) => client({
    'method': 'warning',
    'params': {'threadId': t, 'message': message},
  });

  // Providers may wrap their structured error as JSON inside message/details.
  // A translated prose message alone is not enough to identify a hard limit.
  static bool isTurnLimit(Object? value, [int depth = 0]) {
    if (depth > 6) return false;
    if (value is Map) {
      if (value['code'] == 'session_turn_limit_exceeded') return true;
      return [
        'error',
        'message',
        'additionalDetails',
        'details',
        'turn',
      ].any((key) => isTurnLimit(value[key], depth + 1));
    }
    if (value is String && value.length <= 65536) {
      final text = value.trimLeft();
      if (!text.startsWith('{')) return false;
      try {
        return isTurnLimit(jsonDecode(text), depth + 1);
      } catch (_) {}
    }
    return false;
  }

  void reachedTurnLimit(String t) {
    if (!turnLimited.add(t)) return;
    errors.add(t);
    awaitingContinuation.remove(t);
    reasons[t] = '服务端会话轮数已达上限。请先手动 /compact，成功后核对进度再继续；若压缩也被拒绝，请新建会话。';
    get(t).touch();
    rejectWaiting(t, '服务端会话轮数已达上限，后续消息未发送。请先手动 /compact。', -32001);
    warn(t, reasons[t]!);
    changed();
  }

  void cancel(String t, {bool fail = false, String reason = '摘要失败'}) {
    if (turnLimited.contains(t)) reason = reasons[t] ?? reason;
    final message = turnLimited.contains(t)
        ? '服务端会话轮数已达上限，待发消息未发送。请先手动 /compact，成功后核对进度再继续；若压缩也被拒绝，请新建会话。'
        : fail
        ? '$reason，自动压缩已暂停。待发消息未发送，请重新发送以跳过压缩，或手动压缩成功后恢复。'
        : '已停止，待发消息未发送。';
    _clearDrain(t);
    rejectWaiting(t, message, fail ? -32001 : -32800);
    final plan = plans.remove(t);
    if (plan == null) return;
    pending.remove(plan.request);
    manualRequests.remove(plan.manualRequest);
    if (plan.turn != null) retire(t, plan.turn!);
    plan.unblock();

    if (plan.queued != null) {
      client({
        'id': plan.queued!['id'],
        'error': {'code': fail ? -32001 : -32800, 'message': message},
      });
    }
    if (fail) {
      errors.add(t);
      reasons[t] = reason;
      get(t).touch();
      warn(t, plan.previous == null ? message : '$reason，原任务可能已中断。请核对进度后手动继续。');
    }
    changed();
  }

  void disable() {
    ready = false;
    _progress.clear();
    trust.clear();
    for (final t in {...plans.keys, ...waiting.keys, ...draining.keys}) {
      cancel(t, fail: true, reason: '压缩组件不可用');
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
      final plan = plans[t]!;
      if (plan.preparationTimeout != null && clock() - plan.started > 10000) {
        plan.preparationTimeout!();
        continue;
      }
      if (clock() - plan.started > 180000) {
        cancel(t, fail: true, reason: '压缩超时');
      }
    }
    for (final t in draining.keys.toList()) {
      final active = draining[t]!;
      if (clock() - active.started > 180000 &&
          (active.request != null || waiting.containsKey(t))) {
        if (active.request != null) {
          _clearDrain(t);
        }
        rejectWaiting(t, '等待上一轮超时，后续消息未发送。', -32800);
      }
    }
    for (final t in restoring.keys.toList()) {
      if (clock() - restoring[t]! > 5000) restored(t, degraded: true);
    }
    for (final t in _stoppedSummaries.keys.toList()) {
      if (clock() - _stoppedSummaries[t]!.since > 180000) {
        _stoppedSummaries.remove(t);
        errors.add(t);
        reasons[t] = '停止压缩超时';
        get(t).touch();
        rejectWaiting(t, '未确认压缩已停止，后续消息未发送。', -32800);
        changed();
      }
    }
  }

  void begin(
    String t, {
    Packet? queued,
    String? previous,
    void Function()? release,
  }) {
    errors.remove(t);
    get(t).touch();
    final trigger = triggerFor(t);
    final p = plans[t] = Plan(clock(), queued, previous, release)
      ..trigger = trigger;
    final active = _progress[t];
    if (previous != null && active?.turn == previous) {
      p.progress = _progress.remove(t);
    }
    changed();
    void compact() {
      if (!identical(plans[t], p)) return;
      p.preparationTimeout = null;
      if (previous != null) _clearDrain(t);
      p.request = rpc('thread/compact/start', {'threadId': t}, (m) {
        if (identical(plans[t], p) && m['error'] != null) {
          cancel(t, fail: true, reason: '压缩请求被拒绝');
        }
      });
    }

    void preparationFailed(String reason) {
      if (!identical(plans[t], p)) return;
      plans.remove(t);
      p.preparationTimeout = null;
      pending.remove(p.request);
      errors.add(t);
      reasons[t] = reason;
      get(t).touch();
      rejectWaiting(t, '$reason，待发消息未发送。请核对任务状态。', -32001);
      p.unblock();
      warn(t, '$reason，本次未压缩。原任务仍由客户端管理，请核对任务状态后再继续。');
      changed();
    }

    if (previous == null || resumeFor(t)) {
      compact();
      return;
    }
    // Native goals can restart a task without a turn/start from the desktop.
    // Confirm their runner is paused before promising a manual continuation.
    // Finish before the CLI's 45-second hook deadline can release this sample.
    p.preparationTimeout = () => preparationFailed('原生目标准备超时，自动压缩已暂停');
    p.request = rpc('thread/goal/get', {'threadId': t}, (m) {
      if (!identical(plans[t], p)) return;
      final result = m['result'];
      if (m['error'] != null || result is! Map || !result.containsKey('goal')) {
        preparationFailed('无法确认原生目标状态，自动压缩已暂停');
        return;
      }
      final goal = result['goal'];
      if (goal == null ||
          goal is Map &&
              const {
                'paused',
                'blocked',
                'usageLimited',
                'budgetLimited',
                'complete',
              }.contains(goal['status'])) {
        goals.remove(t);
        compact();
      } else if (goal is Map && goal['status'] == 'active') {
        goals.add(t);
        p.request = rpc(
          'thread/goal/set',
          {'threadId': t, 'status': 'paused', 'origin': 'automatic'},
          (paused) {
            if (!identical(plans[t], p)) return;
            if (paused['error'] != null ||
                paused['result']?['goal']?['status'] != 'paused') {
              preparationFailed('未能确认原生目标已暂停，自动压缩已暂停');
              return;
            }
            goals.remove(t);
            compact();
          },
        );
      } else {
        preparationFailed('原生目标状态不可识别，自动压缩已暂停');
      }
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
        if (config['features.hooks'] == false) withoutHooks.add(msg['id']);
        config.putIfAbsent('features.hooks', () => true);
        msg['params'] = <String, dynamic>{...p, 'config': config};
      }
      starts[msg['id']] = method;
    }
    if (t != null) {
      if (method == 'thread/compact/start' &&
          ready &&
          limitFor(t) != null &&
          msg['id'] != null) {
        if (busy(t) || restoring.containsKey(t)) {
          client({
            'id': msg['id'],
            'error': {'code': -32001, 'message': '此会话正在恢复、执行任务或压缩，请等待结束后再试。'},
          });
          return;
        }
        // The native compact RPC returns an empty result before its turn
        // starts. Keep the original RPC ID and wait for installation as well.
        final plan = plans[t] = Plan(clock(), null, null, null);
        plan.manualRequest = msg['id'];
        manualRequests[msg['id']] = t;
        get(t).touch();
        changed();
        server(msg);
        return;
      }
      if (method == 'turn/start') {
        if (restoring.containsKey(t) || busy(t)) {
          final queue = waiting[t] ??= [];
          final active = draining[t];
          if (queue.isEmpty && active?.turn != null) {
            draining[t] = (request: null, turn: active!.turn, started: clock());
          }
          if (queue.length >= 16) {
            client({
              'id': msg['id'],
              'error': {'code': -32001, 'message': '待发消息过多，本条未发送。'},
            });
            return;
          }
          queue.add(msg);
          changed();
        } else {
          submit(t, msg);
        }
        return;
      } else if (method == 'turn/steer' && plans.containsKey(t)) {
        // Steering has a precondition on a specific native turn. It cannot
        // be replayed as a new request or used to cancel a summary.
        if (msg['id'] != null) {
          client({
            'id': msg['id'],
            'error': {'code': -32001, 'message': '正在压缩，本次引导未发送。'},
          });
        }
        return;
      } else if ([
        'turn/interrupt',
        'thread/archive',
        'thread/delete',
        'thread/unsubscribe',
        'thread/revert',
        'thread/rollback',
      ].contains(method)) {
        final plan = plans[t];
        final target = p['turnId'];
        final current =
            plan?.turn ?? draining[t]?.turn ?? _stoppedSummaries[t]?.turn;
        if (method == 'turn/interrupt' &&
            target is String &&
            current != null &&
            target != current &&
            !(target == plan?.previous && plan?.release != null)) {
          // The CLI will reject a stale turn ID. Preserve the current plan.
          server(msg);
          return;
        }
        if (method == 'turn/interrupt' &&
            plan == null &&
            draining.containsKey(t)) {
          // The interrupt RPC is only a request to stop. The active turn can
          // still accept as steering a new input until its completion arrives.
          _interrupting.add(t);
          rejectWaiting(t, '已停止，待发消息未发送。', -32800);
          server(msg);
          return;
        }
        if (method == 'turn/interrupt' &&
            plan?.turn != null &&
            !plan!.completed) {
          _stoppedSummaries[t] = (turn: plan.turn!, since: clock());
        }
        if (limitFor(t) != null &&
            (method == 'thread/revert' || method == 'thread/rollback') &&
            msg['id'] != null) {
          rollback[msg['id']] = t;
        }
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
    if (retired[t]?.contains(data['turn_id']) == true) {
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
      if (plan != null && plan.turn != null && data['turn_id'] == plan.turn) {
        plan.installed = true;
      }
    } else if (data['kind'] == 'sampling') {
      if (e == 'PreModelRequest' && awaitingContinuation.remove(t)) changed();
      if (e == 'PostModelRequest' && data['status'] == 'completed') {
        c.missingHooks = false;
        c.uncertain = !c.add(data['response_id']);
        if (!c.uncertain) save(t, c);
        changed();
      } else if (e == 'PreModelRequest' &&
          midTaskFor(t) &&
          !_interrupting.contains(t) &&
          !waiting.containsKey(t) &&
          due(t) &&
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
      if (isTurnLimit(msg['error'])) {
        for (final t in {...draining.keys, ...plans.keys}) {
          if (draining[t]?.request == id ||
              plans[t]?.request == id ||
              plans[t]?.manualRequest == id) {
            reachedTurnLimit(t);
          }
        }
      }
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
      final manual = manualRequests.remove(id);
      if (manual != null &&
          msg['error'] != null &&
          plans[manual]?.manualRequest == id) {
        cancel(manual, fail: true, reason: '手动压缩请求被拒绝');
      }
      final reverted = rollback.remove(id);
      if (reverted != null && msg['error'] == null) {
        get(reverted).clearUsage();
        changed();
      }
      for (final t in draining.keys.toList()) {
        if (draining[t]?.request != id) continue;
        client(msg);
        final turn = msg['result']?['turn']?['id'];
        if (turn is String) {
          _confirmTurn(t, turn);
        } else {
          _clearDrain(t);
          rejectWaiting(t, '上一条发送失败，后续消息未发送。', -32800);
        }
        return;
      }
      if (starts.remove(id) != null) {
        final disabled = withoutHooks.remove(id);
        // The shared router binds the provider when it handles this result.
        // Do not read a transcript or create a counter for an excluded route.
        final model = msg['result']?['model'];
        client(msg);
        final info = msg['result']?['thread'];
        final t = thread(info?['id']);
        if (t != null && ready && limitFor(t) != null) {
          get(t)
            ..missingHooks = disabled
            ..selectModel(model);
          if (info['path'] is String) restore?.call(t, info['path']);
          if (resumeFor(t)) {
            rpc('thread/goal/get', {'threadId': t}, (r) {
              if (r['result']?['goal']?['status'] == 'active') goals.add(t);
            });
          }
          changed();
        }
        return;
      }
    }
    // Capture the native model before the shared router decorates it.
    if (m == 'thread/settings/updated' && msg['params'] is Map) {
      final settings = msg['params']['threadSettings'];
      final t = thread(msg['params']['threadId']);
      if (t != null && settings is Map) {
        counters[t]?.selectModel(settings['model']);
        changed();
      }
    }
    // Persist a completed summary before publishing completion to the
    // desktop. A client can close or resume the thread on that notification.
    final params = msg['params'];
    if (m == 'turn/completed' && params is Map && params['turn'] is Map) {
      final t = thread(params['threadId']);
      final plan = plans[t];
      if (t != null && plan != null) {
        final turn = params['turn']['id'];
        if (turn is String &&
            turn == plan.turn &&
            !plan.completed &&
            plan.installed &&
            !plan.failed &&
            params['turn']['status'] == 'completed') {
          if (!get(t).reset(
            turn,
            origin: plan.manual ? 'manual' : 'muxwing',
            cause: plan.trigger,
          )) {
            cancel(t, fail: true, reason: '压缩结果重复');
          } else {
            errors.remove(t);
            reasons.remove(t);
            turnLimited.remove(t);
            awaitingContinuation.remove(t);
            save(t, get(t));
          }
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
    if (m == 'thread/closed') {
      cancel(t);
      _stoppedSummaries.remove(t);
      _progress.remove(t);
      goals.remove(t);
      restoring.remove(t);
      counters.remove(t);
      errors.remove(t);
      reasons.remove(t);
      turnLimited.remove(t);
      awaitingContinuation.remove(t);
      retired.remove(t);
      changed();
      return;
    }
    final plan = plans[t];
    final turn = p['turn']?['id'];
    final eventTurn = turn ?? p['turnId'];
    if (m == 'turn/completed' && turn == _stoppedSummaries[t]?.turn) {
      if (_stoppedSummaries.remove(t) != null) {
        advance(t);
        changed();
        return;
      }
    }
    if (eventTurn is String && retired[t]?.contains(eventTurn) == true) return;
    if (limitFor(t) != null && isTurnLimit(p)) reachedTurnLimit(t);
    if (m == 'turn/started' && plan == null) {
      if (awaitingContinuation.remove(t)) changed();
    }
    if (m == 'thread/tokenUsage/updated' &&
        ready &&
        limitFor(t) != null &&
        plan == null) {
      final usage = p['tokenUsage'];
      final last = usage is Map ? usage['last'] : null;
      final used = last is Map ? last['totalTokens'] : null;
      final window = usage is Map ? usage['modelContextWindow'] : null;
      final c = get(t);
      c.clearUsage();
      if (used is int && used >= 0 && window is int && window > 0) {
        c.touch();
        c.usageProvider = provider?.call(t);
        c.used = used;
        c.window = window;
      }
      changed();
    }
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
    if (m == 'thread/goal/updated' || m == 'thread/goal/cleared') {
      if (m == 'thread/goal/updated' && p['goal']?['status'] == 'active') {
        goals.add(t);
        if (awaitingContinuation.remove(t)) changed();
      } else {
        goals.remove(t);
      }
    }
    if (m == 'item/completed' && p['item']?['type'] == 'contextCompaction') {
      if (plan != null) {
        if (plan.turn == p['turnId']) plan.installed = true;
      } else if (limitFor(t) != null &&
          p['turnId'] is String &&
          get(t).resetExternal(p['turnId'], p['item']?['id'])) {
        errors.remove(t);
        reasons.remove(t);
        turnLimited.remove(t);
        awaitingContinuation.remove(t);
        save(t, get(t));
        changed();
      }
    }
    if (m == 'turn/completed' && turn is String) {
      final active = draining[t];
      final success = p['turn']['status'] == 'completed';
      if (active?.turn == turn) {
        _completeDrain(t, success);
      } else if (active?.request != null) {
        final early = _earlyCompletions[t] ??= {};
        early.putIfAbsent(turn, () => success);
        if (early.length > 16) early.remove(early.keys.first);
      }
    }
    if (plan == null) return;
    if (m == 'turn/started' && turn is String && turn != plan.previous) {
      plan.turn ??= turn;
    }
    if (m == 'item/started' &&
        p['item']?['type'] == 'contextCompaction' &&
        plan.turn != null &&
        p['turnId'] == plan.turn) {
      plan.summaryStarted = true;
    }
    if (m == 'error' &&
        plan.turn != null &&
        p['turnId'] == plan.turn &&
        p['willRetry'] != true) {
      plan.failed = true;
    }
    if (m != 'turn/completed' || turn == null) return;
    if (turn == plan.previous) {
      plan.interrupted = p['turn']['status'] == 'interrupted';
      plan.unblock();
      if (!plan.completed) return;
    } else {
      if (turn != plan.turn || plan.completed) return;
      // The summary turn ended definitively. The queued request has never
      // reached the CLI. Submit it once, leaving native limits in force.
      // Never do this on cancellation, timeout, ambiguous installation or
      // interruption of an already running user task.
      pending.remove(plan.request);
      if (p['turn']['status'] == 'failed' &&
          plan.summaryStarted &&
          !plan.installed &&
          plan.queued != null &&
          !turnLimited.contains(t) &&
          ready) {
        plans.remove(t);
        retire(t, plan.turn!);
        errors.add(t);
        reasons[t] = '摘要失败';
        get(t).touch();
        warn(t, '摘要失败，已暂停自动压缩。原消息将直接提交一次，请等待发送结果。手动压缩成功后恢复。');
        dispatch(t, plan.queued!);
        changed();
        return;
      }
      if (!plan.installed ||
          plan.failed ||
          p['turn']['status'] != 'completed') {
        cancel(
          t,
          fail: true,
          reason: plan.previous != null ? '续跑前压缩失败' : '压缩结果未确认',
        );
        return;
      }
      plan.completed = true;
      // Some builds can deliver the old turn's interruption after compaction.
      if (plan.release != null) return;
    }
    plans.remove(t);
    manualRequests.remove(plan.manualRequest);
    retire(t, plan.turn!);
    plan.unblock();
    changed();
    if (plan.queued != null) {
      dispatch(t, plan.queued!);
    } else if (waiting.containsKey(t)) {
      advance(t);
    } else if (resumeFor(t) && !goals.contains(t) && plan.interrupted) {
      final progress = plan.progress;
      if (progress?.blocked == true) {
        warn(t, '检测到重复操作，已暂停自动续跑。请确认任务进度。');
        return;
      }
      final next = _progress[t] = TurnProgress(null, {
        ...?progress?.protected,
        ...?progress?.completed,
      });
      // An unsolicited toolOutput has no matching call_id on HTTP Responses.
      // Use a normal turn and leave the original results in Codex's summary.
      final steps = progress?.recent.values.join(', ') ?? '';
      final request = rpc(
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
          if (!identical(_progress[t], next)) return;
          final turn = r['result']?['turn']?['id'];
          if (turn is String) {
            _confirmTurn(t, turn);
          } else {
            _clearDrain(t);
            rejectWaiting(t, '续跑失败，后续消息未发送。', -32800);
            _progress.remove(t);
            errors.add(t);
            reasons[t] = '续跑失败';
            changed();
            warn(t, '压缩已完成，请手动继续任务。');
          }
        },
      );
      draining[t] = (request: request, turn: null, started: clock());
    } else if (plan.interrupted && !resumeFor(t) && !goals.contains(t)) {
      awaitingContinuation.add(t);
      get(t).touch();
      warn(t, '压缩已完成，请核对进度后手动继续任务。');
      changed();
    }
  }
}
