import 'dart:async';

import 'package:muxwing/service_tier.dart';

import 'compact_engine.dart';

/// Applies the speed chosen in the API profile editor. The desktop model
/// list keeps one entry per model. CLI history and upstream IDs stay real.
class SpeedPicker {
  static const _legacyPrefix = 'mw_fast/';
  static final _sharedModel = RegExp(r'^mw_[0-9a-f]{24}/');
  static final _setting = RegExp(
    r'^(?:profiles\.[^.]+\.)?(model|service_tier)$',
  );
  final String? standalone;
  final bool Function(String) enabled;
  final bool hasFast;
  final String? Function(String)? boundProvider;
  final Send client;
  final _pending = <Object, void Function(Packet)>{};
  final _reads = <Object, void Function(Packet)>{};
  final _eligible = <String>{};
  final _threads = <String, String>{};
  final _titleThreads = <String>{};
  final _fastTurns = <String, String>{};
  final _probe = 'muxwing-speed:${nonce()}';
  final _waiting = <void Function()>[];
  Timer? _timeout;
  bool _checkedCatalog = false;
  String? _selected;

  SpeedPicker(
    this.client, {
    required this.enabled,
    required this.hasFast,
    this.standalone,
    this.boundProvider,
  });

  bool _api(String model) => standalone != null || _sharedModel.hasMatch(model);

  String preferredTier(String model) =>
      _eligible.contains(model) && enabled(model) ? 'priority' : 'default';

  void _warn(String? thread, String message) => client({
    'method': 'warning',
    'params': {'threadId': thread, 'message': message},
  });

  void _menu(Packet result, bool firstPage) {
    final rows = result['data'];
    if (rows is! List) return;
    if (firstPage) {
      _checkedCatalog = true;
      _eligible.clear();
    }
    result['data'] = [for (final row in rows.cast<Packet>()) _menuRow(row)];
  }

  Packet _menuRow(Packet row) {
    final model = row['model'];
    if (model is! String || !_api(model)) return row;
    if (row['hidden'] != true && offersFast(row)) _eligible.add(model);
    // Speed is configured in MuxWing. Hide desktop speed controls for APIs
    // so they cannot imply a different setting or add duplicate model rows.
    return {
      ...row,
      'defaultServiceTier': null,
      'serviceTiers': const [],
      'additionalSpeedTiers': const [],
    };
  }

  void _finishProbe([dynamic result]) {
    if (_waiting.isEmpty) return;
    _timeout?.cancel();
    if (!_checkedCatalog && result is Packet) _menu(result, true);
    _checkedCatalog = true;
    final pending = _waiting.toList();
    _waiting.clear();
    for (final send in pending) {
      send();
    }
  }

  // Accept a model cached by the previous menu, but its prefix no longer
  // opts in. Only the saved profile switch determines the requested tier.
  String? _base(dynamic value) {
    if (value is! String || value.isEmpty) return null;
    if (!value.startsWith(_legacyPrefix)) return value;
    final base = value.substring(_legacyPrefix.length);
    if (!_api(base)) throw '此模型选项已失效，请重新选择模型。';
    return base;
  }

  void _readConfig(Packet result) {
    final config = result['config'];
    if (config is! Map) return;
    final profiles = config['profiles'];
    final profile = profiles is Map ? profiles[config['profile']] : null;
    final active = profile is Map && profile['model'] is String
        ? profile
        : config;
    final key = _base(active['model']);
    _selected = key;
    if (key == null || !_api(key)) return;
    active['model'] = key;
    config['service_tier'] = 'default';
    if (profile is Map) profile['service_tier'] = 'default';
  }

  void _writeConfig(Packet message, Packet params) {
    final single = message['method'] == 'config/value/write';
    final edits = single ? [params] : params['edits'];
    if (edits is! List) return;
    Packet? modelEdit;
    for (final edit in edits.whereType<Packet>()) {
      if (_setting.firstMatch(edit['keyPath'] as String? ?? '')?.group(1) ==
          'model') {
        modelEdit = edit;
        final base = _base(edit['value']);
        if (base != null) edit['value'] = base;
      }
    }
    final key = modelEdit == null ? _selected : modelEdit['value'];
    if (key is String && _api(key)) {
      final filtered = edits
          .where(
            (e) =>
                e is! Map ||
                _setting.firstMatch(e['keyPath'] as String? ?? '')?.group(1) !=
                    'service_tier',
          )
          .toList();
      if (filtered.length != edits.length) {
        if (single) {
          message['method'] = 'config/batchWrite';
          message['params'] = {
            'edits': [],
            for (final k in ['filePath', 'expectedVersion', 'reloadUserConfig'])
              if (params.containsKey(k)) k: params[k],
          };
        } else {
          params['edits'] = filtered;
        }
      }
    }
    _watch(message, (result) {
      if (result['status'] == 'ok' && modelEdit != null) {
        _selected = key as String?;
      }
    });
  }

  void _watch(Packet message, void Function(Packet) done) {
    final id = message['id'];
    if (id != null) _pending[id] = done;
  }

  void _learnThread(dynamic thread) {
    if (thread is Map && thread['id'] is String && thread['model'] is String) {
      _threads[thread['id']] = thread['model'];
    }
  }

  // Desktop can reuse a loaded thread without resuming it. Verify its real
  // model before applying a profile policy to a model-less turn or update.
  void _readThread(Packet message, Send forward, String tid) {
    final id = '$_probe:thread:${nonce()}';
    void fail() => client({
      'id': message['id'],
      'error': {'code': -32600, 'message': '无法确认聊天模型，请重新打开此聊天后重试。'},
    });
    final timer = Timer(const Duration(seconds: 3), () {
      if (_reads.remove(id) != null) fail();
    });
    _reads[id] = (reply) {
      timer.cancel();
      final thread = reply['result']?['thread'];
      if (reply['error'] != null ||
          thread?['id'] != tid ||
          thread?['model'] is! String) {
        fail();
        return;
      }
      _learnThread(thread);
      fromClient(message, forward);
    };
    forward({
      'id': id,
      'method': 'thread/read',
      'params': {'threadId': tid, 'includeTurns': false},
    });
  }

  void fromClient(Packet message, Send forward) {
    try {
      final method = message['method'];
      if (method == null) return forward(message);
      if (!_checkedCatalog &&
          hasFast &&
          const {
            'config/read',
            'thread/start',
            'thread/resume',
            'thread/fork',
            'turn/start',
            'thread/settings/update',
            'turn/settings/update',
          }.contains(method)) {
        _waiting.add(() => fromClient(message, forward));
        if (_waiting.length == 1) {
          _timeout = Timer(const Duration(seconds: 2), _finishProbe);
          forward({
            'id': _probe,
            'method': 'model/list',
            'params': <String, dynamic>{'limit': 1000},
          });
        }
        return;
      }
      final Packet params = message['params'] ?? <String, dynamic>{};
      final tid = params['threadId'];
      if (const {
            'turn/start',
            'thread/settings/update',
            'turn/settings/update',
          }.contains(method) &&
          tid is String &&
          !_threads.containsKey(tid) &&
          params['model'] == null &&
          params['collaborationMode']?['settings']?['model'] == null &&
          params['config']?['model'] == null) {
        _readThread(message, forward, tid);
        return;
      }
      switch (method) {
        case 'initialize':
          message['params'] = params;
          (params['capabilities'] ??= <String, dynamic>{})['experimentalApi'] =
              true;
        case 'model/list':
          final first = params['cursor'] == null;
          _watch(message, (r) {
            _menu(r, first);
            if (first) _finishProbe();
          });
        case 'config/read':
          _watch(message, _readConfig);
        case 'config/value/write':
        case 'config/batchWrite':
          _writeConfig(message, params);
        case 'thread/start':
        case 'thread/fork':
        case 'thread/resume':
        case 'thread/settings/update':
        case 'turn/settings/update':
        case 'turn/start':
        case 'turn/steer':
        case 'thread/sample':
        case 'thread/realtime/start':
        case 'thread/compact/start':
          message['params'] = params;
          _prepare(message, params);
      }
    } on Object catch (e) {
      if (message['id'] != null) {
        client({
          'id': message['id'],
          'error': {
            'code': -32600,
            'message': e is String ? e : '无法确认模型速度，请重新选择。',
          },
        });
      }
      return;
    }
    forward(message);
  }

  void _prepare(Packet message, Packet params) {
    final method = message['method'];
    final tid = params['threadId'] as String?;
    final settings = params['collaborationMode']?['settings'];
    final config = params['config'];
    final raw = params['model'] ?? settings?['model'] ?? config?['model'];
    final explicit = _base(raw);
    for (final fields in [params, settings, config]) {
      if (fields is Map && fields['model'] is String) {
        fields['model'] = _base(fields['model']);
      }
    }
    final opening = const {
      'thread/start',
      'thread/fork',
      'thread/resume',
    }.contains(method);
    final turn = method == 'turn/start';
    final update =
        method == 'thread/settings/update' || method == 'turn/settings/update';
    if (!opening && !turn && !update) return;
    final title =
        params['threadSource'] == 'thread_title' ||
        params['turnTrigger'] == 'thread_title' ||
        _titleThreads.contains(tid);
    final key = method == 'thread/resume'
        ? null
        : explicit ?? _threads[tid] ?? (standalone != null ? _selected : null);
    final api = standalone != null || key != null && _api(key);
    final tier = !title && key != null ? preferredTier(key) : 'default';
    if (api || title) {
      params['serviceTier'] = tier;
      params.remove('serviceTierForTurn');
      if (config is Map) config.remove('service_tier');
    }
    if (opening) {
      _watch(message, (result) {
        final id = result['thread']?['id'], actual = result['model'];
        if (id is! String || actual is! String) return;
        _threads[id] = actual;
        if (title) _titleThreads.add(id);
        _displayTier(result);
      });
    } else if (tid != null && key != null && method != 'turn/settings/update') {
      _watch(message, (result) {
        if (boundProvider != null) {
          final bound = boundProvider!(tid);
          if (bound == null ||
              (bound == 'openai' ? _api(key) : !key.startsWith('$bound/'))) {
            return;
          }
        }
        _threads[tid] = key;
        final id = result['turn']?['id'];
        if (turn && tier == 'priority' && id is String) _fastTurns[tid] = id;
      });
    }
  }

  void _displayTier(dynamic fields) {
    if (fields is! Map) return;
    final key = _base(fields['model']);
    if (key == null || !_api(key)) return;
    fields['model'] = key;
    final mode = fields['collaborationMode'];
    if (mode is Map && mode['settings'] is Map) {
      final settings = mode['settings'] as Map;
      if (_base(settings['model']) == key) {
        fields['collaborationMode'] = {
          ...mode,
          'settings': {...settings, 'model': key},
        };
      }
    }
    if (fields.containsKey('serviceTier')) fields['serviceTier'] = null;
  }

  void fromServer(Packet message) {
    final method = message['method'], result = message['result'];
    if (method == null) {
      final read = _reads.remove(message['id']);
      if (read != null) {
        read(message);
        return;
      }
      if (message['id'] is String &&
          (message['id'] as String).startsWith('$_probe:thread:')) {
        return;
      }
      if (message['id'] == _probe) {
        _finishProbe(message['error'] == null ? result : null);
        return;
      }
      final callback = _pending.remove(message['id']);
      if (result is Map) _learnThread(result['thread']);
      if (result is Packet && message['error'] == null) callback?.call(result);
      if (result is Map) {
        _displayTier(result['thread']);
        if (result['data'] is List) {
          for (final row in result['data']) {
            if (row is Map && row.containsKey('modelProvider')) {
              _displayTier(row);
            }
          }
        }
      }
    } else {
      final p = message['params'];
      if (p is Map) {
        final tid = p['threadId'];
        if (method == 'thread/started') {
          _learnThread(p['thread']);
          _displayTier(p['thread']);
        }
        if (method == 'thread/settings/updated') {
          final row = p['threadSettings'];
          if (row is Map) {
            final copy = Map<String, dynamic>.from(row);
            _displayTier(copy);
            p['threadSettings'] = copy;
          }
        }
        if (method == 'turn/completed' &&
            _fastTurns[tid] == p['turn']?['id'] &&
            _fastTurns.containsKey(tid)) {
          _fastTurns.remove(tid);
          final error = p['turn']?['error'];
          if (error is Map && rejectsFast(error)) _warn(tid, fastRejected);
        }
        if (method == 'thread/closed') {
          _threads.remove(tid);
          _titleThreads.remove(tid);
          _fastTurns.remove(tid);
        }
      }
    }
    client(message);
  }
}
