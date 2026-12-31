// The shared window exposes model aliases only to the desktop picker. The
// stock app-server receives real model IDs and owns authentication & history.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:muxwing/compact_storage.dart';
import 'compact_engine.dart';
import 'handoff.dart';

class MuxChannel {
  final int port;
  final String token;
  MuxChannel(this.port, this.token);
  Future<Packet> request(String path, [Packet? body]) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:$port/$path'),
      );
      request.followRedirects = false;
      request.headers.set('authorization', 'Bearer $token');
      final bytes = utf8.encode(jsonEncode(body ?? {}));
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(
        Duration(
          seconds: const {'confirm', 'draft', 'usage-blocked'}.contains(path)
              ? 120
              : 8,
        ),
      );
      if (response.statusCode != 200) throw const FormatException();
      return jsonDecode(await utf8.decoder.bind(response).join()) as Packet;
    } finally {
      client.close(force: true);
    }
  }
}

typedef Choice = ({String provider, String model});

class MuxRouter {
  final Packet routes;
  final bool official;
  final MuxChannel channel;
  final Send server, client;
  final Future<void> Function()? flushClient;
  final String Function(String)? preferredTier;
  final bool suggestApiOnly;
  final aliases = <String, Choice>{};
  // origins are immutable CLI providers. bindings are the destinations
  // selected by the user, which may change only between API sites.
  final origins = <String, String>{}, bindings = <String, String>{};
  final Directory? storage;
  final Summarize? summarize;
  final bool Function(String)? compacting;
  // Keep only settings, never the transcript, for restoring the source picker.
  final _lastSettings = <String, Packet>{};
  // A settings snapshot can precede the CLI ack. Only publish it after
  // the matching route has been committed.
  final _pendingSettings = <String, Packet?>{};
  // Only an actual Desktop resume of the verified draft can signal navigation.
  final _openingDrafts = <String, Completer<void>>{};
  final busy = <String>{}, active = <String>{};
  final _responses = <Object, void Function(Packet)>{};
  final _prefix = 'muxwing:${nonce()}:';
  int _seq = 0;
  bool ready = false;
  bool _refreshing;
  Future<void>? _readingCatalog;
  final _startup = <Packet>[];
  bool _checking = false;
  final _officialModels = <String>{};
  String? _officialDefault;
  bool _checkingUsage = false, _suggested = false;
  bool _preferenceLoaded = false;
  Choice? _preference;

  // Older desktop sessions persisted the global picker alias as a thread
  // model. Its prefix is never evidence of this thread's provider.
  static final _pickerPrefix = RegExp(r'^(?:mw_[0-9a-f]{24}/)+');
  String _bare(String model) => model.replaceFirst(_pickerPrefix, '');
  MuxRouter(
    this.routes,
    this.official,
    this.channel,
    this.server,
    this.client, {
    this.flushClient,
    this.preferredTier,
    this.suggestApiOnly = false,
    this.storage,
    this.summarize,
    this.compacting,
    this._refreshing = false,
  }) {
    _indexModels();
  }

  void _indexModels() {
    aliases.clear();
    for (final key in routes.keys) {
      if (!RegExp(r'^mw_[0-9a-f]{24}$').hasMatch(key)) {
        throw const FormatException();
      }
      for (final id in routes[key]['ids'] as List) {
        aliases['$key/$id'] = (provider: key, model: id as String);
      }
    }
  }

  // Only update model choices. The CLI's provider identities and the
  // authenticated bridge addresses stay fixed for this entire run.
  Future<void> _readCatalog() async {
    try {
      final manifest = await channel.request('routes');
      final Packet latest = manifest['routes'];
      for (final key in routes.keys) {
        final next = latest[key];
        if (next is! Map ||
            next['port'] != routes[key]['port'] ||
            next['token'] != routes[key]['token'] ||
            next['ids'] is! List ||
            next['preferred'] is! String) {
          return;
        }
      }
      for (final key in routes.keys) {
        routes[key]['ids'] = latest[key]['ids'];
        routes[key]['preferred'] = latest[key]['preferred'];
      }
      _indexModels();
      _refreshing = manifest['refreshing'] == true;
    } catch (_) {
      // Keep the previous snapshot and try again on the next model/list.
    } finally {
      _readingCatalog = null;
    }
  }

  String get primary => official ? 'openai' : routes.keys.first;
  bool known(String? provider) =>
      provider == 'openai' ? official : routes.containsKey(provider);

  // An unqualified preference belongs to the official picker. In API-only
  // mode expose no such preference, so Desktop uses the visible menu default.
  // Keep even stale API aliases: resolve() must reject an unavailable site.
  String? _preferenceModel(dynamic config) {
    if (config is! Map) return null;
    final profiles = config['profiles'];
    final profile = profiles is Map ? profiles[config['profile']] : null;
    void filter(dynamic fields) {
      if (official || fields is! Map) return;
      final model = fields['model'];
      if (model is String && !model.startsWith('mw_')) fields['model'] = null;
    }

    filter(config);
    filter(profile);
    final value = profile is Map
        ? profile['model'] ?? config['model']
        : config['model'];
    return value is String ? value : null;
  }

  void _savedPreference(Object? value) {
    _preferenceLoaded = true;
    _preference = aliases[value];
    if (_preference != null) unawaited(_checkUsage());
  }

  // Local Desktop applies the account limit before it creates a thread.
  // Ask the stock server only after an API selection. Do not intercept or
  // alter its usage responses, or send account data to the launcher.
  Future<void> _checkUsage() async {
    if (!suggestApiOnly ||
        !official ||
        !ready ||
        _preference == null ||
        _checkingUsage ||
        _suggested ||
        active.isNotEmpty ||
        busy.isNotEmpty) {
      return;
    }
    _checkingUsage = true;
    try {
      final usage = await _internal('account/rateLimits/read', {
        'excludeResetCreditDetails': true,
      });
      final limits =
          usage['rateLimitsByLimitId']?['codex'] ?? usage['rateLimits'];
      final credits = limits?['credits'];
      if (usage['ordinaryUsageAllowed'] == true ||
          credits?['hasCredits'] == true ||
          credits?['unlimited'] == true) {
        return;
      }
      final blocked =
          usage['ordinaryUsageAllowed'] == false ||
          ((limits?['limitId'] == null || limits['limitId'] == 'codex') &&
              (limits?['rateLimitReachedType'] != null ||
                  limits?['spendControlReached'] == true));
      final choice = _preference;
      if (!blocked || choice == null || active.isNotEmpty || busy.isNotEmpty) {
        return;
      }
      _suggested = true;
      await channel.request('usage-blocked', {
        'provider': choice.provider,
        'model': choice.model,
      });
    } catch (_) {
      // Offline or older clients can still choose API-only in MuxWing.
    } finally {
      _checkingUsage = false;
    }
  }

  File? _file(String tid) =>
      storage == null ? null : compactFile(storage!, 'route-$tid.json');

  String? _saved(String tid, String origin) {
    if (!threadPattern.hasMatch(tid) || !known(origin)) return null;
    if (origin == 'openai') return origin;
    final Packet state;
    try {
      final file = _file(tid);
      if (file == null || !file.existsSync()) return origin;
      state = readObject(file);
    } on FileSystemException {
      return null;
    }
    final target = state['provider'];
    if (state['origin'] != origin ||
        target is! String ||
        !routes.containsKey(target)) {
      return null;
    }
    return target;
  }

  bool _switchingBlocked(String tid) =>
      active.contains(tid) || compacting?.call(tid) == true;

  Packet? options(String thread) => routes[bindings[thread]]?['compact'];
  String alias(String provider, String model) =>
      provider == 'openai' ? model : '$provider/$model';
  Choice resolve(String? value, String provider) {
    if (value == null || value.isEmpty) {
      if (!known(provider) ||
          (provider != 'openai' && routes[provider]['preferred'] == '')) {
        throw '原服务商暂不可用，请稍后重新选择模型。';
      }
      return (
        provider: provider,
        model: provider == 'openai'
            ? _officialDefault ?? ''
            : routes[provider]['preferred'] as String,
      );
    }
    final selected = aliases[value];
    if (selected != null) return selected;
    if (value.startsWith('mw_') ||
        !official ||
        (_officialModels.isNotEmpty && !_officialModels.contains(value))) {
      throw '模型已失效，请重新选择服务商和模型。';
    }
    return (provider: 'openai', model: value);
  }

  List<Packet> menu(List raw) {
    final available = {for (final row in raw.cast<Packet>()) row['model']: row};
    final list = <Packet>[];
    void add(String provider, String model, Packet? template) {
      final key = alias(provider, model);
      final label = provider == 'openai' ? '官方' : routes[provider]['name'];
      final String title = template?['displayName'] ?? model;
      final display = title.replaceFirstMapped(
        RegExp(r'^(GPT-[0-9.]+)-(?=[A-Z])'),
        (m) => '${m[1]} ',
      );
      list.add({
        if (template != null)
          ...template
        else ...{
          'description': model,
          'inputModalities': ['text'],
          'supportedReasoningEfforts': [],
          'defaultReasoningEffort': 'none',
          'supportsPersonality': false,
        },
        'id': key,
        'model': key,
        'displayName': '$display · $label',
        'hidden': false,
        'isDefault':
            provider == primary &&
            (official
                ? (template?['isDefault'] == true)
                : routes[provider]['preferred'] == model),
        'upgrade': null,
        'upgradeInfo': null,
        'availabilityNux': null,
      });
    }

    // Put the same model from different sites side by side.
    final grouped = <String, List<String>>{};
    for (final choice in aliases.values) {
      grouped.putIfAbsent(choice.model, () => []).add(choice.provider);
    }
    _officialModels.clear();
    _officialDefault = null;
    if (official) {
      for (final row in raw.cast<Packet>()) {
        final String model = row['model'];
        if (row['hidden'] == true || !_officialModels.add(model)) continue;
        if (row['isDefault'] == true) _officialDefault = model;
        add('openai', model, row);
        for (final key in grouped.remove(model) ?? const <String>[]) {
          add(key, model, row);
        }
      }
    }
    grouped.forEach((model, keys) {
      for (final key in keys) {
        add(key, model, available[model]);
      }
    });
    return list;
  }

  void reject(Packet m, String reason) {
    if (m['id'] != null) {
      client({
        'id': m['id'],
        'error': {'code': -32600, 'message': reason},
      });
    }
  }

  void _rpc(String method, Packet params, void Function(Packet) onResult) {
    final id = '$_prefix${++_seq}';
    _responses[id] = onResult;
    server({'id': id, 'method': method, 'params': params});
  }

  void _watch(Packet m, void Function(Packet) done) {
    final id = m['id'];
    if (id == null || _responses.containsKey(id)) throw '请求编号无效。';
    _responses[id] = done;
    server(m);
  }

  void fromClient(Packet m) {
    try {
      _route(m);
    } catch (e) {
      reject(m, e is String ? e : '无法确认服务商，已阻止请求。');
    }
  }

  Future<void> _verifyProviders(Packet reply) async {
    final result = reply['result'];
    final list = result is Map ? result['data'] : null;
    final ids = list is List
        ? list.whereType<Map>().map((row) => row['id']).toSet()
        : const <Object>{};
    if (reply['error'] == null &&
        ids.containsAll(routes.keys) &&
        ids.contains(primary) &&
        result['defaultProviderId'] == primary) {
      try {
        // Do not dispatch an early turn if MuxWing has closed its bridges.
        final ack = await channel.request('ready');
        ready = ack['ok'] == true;
      } catch (_) {
        ready = false;
      }
    }
    _checking = false;
    for (final queued in _startup) {
      if (ready) {
        fromClient(queued);
      } else {
        reject(queued, '聚合订阅的服务商验证失败，请从 MuxWing 重新打开聚合订阅。');
      }
    }
    _startup.clear();
    unawaited(_checkUsage());
  }

  void _route(Packet m) {
    final method = m['method'];
    if (method == null) {
      server(m);
      return;
    }
    if (method == 'initialize') {
      // Defer inherited goals when the client explicitly forks a thread.
      final params = m['params'] ??= <String, dynamic>{};
      (params['capabilities'] ??= <String, dynamic>{})['experimentalApi'] =
          true;
      // Some desktop builds go straight from the initialize response to
      // normal requests. Forward any initialized notification as usual, but
      // never rely on it to start or restart provider discovery.
      _watch(m, (reply) {
        if (reply['error'] == null &&
            reply['result'] is Map &&
            !_checking &&
            !ready) {
          _checking = true;
          _rpc(
            'modelProvider/list',
            {},
            (result) => unawaited(_verifyProviders(result)),
          );
        }
        client(reply);
      });
      return;
    }
    if (method == 'modelProvider/list') {
      _watch(m, (reply) {
        final r = reply['result'];
        if (r?['data'] is List) {
          r['canChangeDefault'] = false;
          r['data'] = [
            for (final row in r['data'])
              if (known(row['id']))
                {
                  ...row,
                  if (routes.containsKey(row['id']))
                    'name': routes[row['id']]['name'],
                },
          ];
        }
        client(reply);
      });
      return;
    }
    if (method == 'modelProvider/default/set' ||
        method == 'modelProvider/config/write') {
      throw '聚合订阅模式下请在 MuxWing 管理服务商。';
    }
    if (method == 'config/read' &&
        (!official || suggestApiOnly && !_preferenceLoaded)) {
      _watch(m, (reply) {
        final model = _preferenceModel(reply['result']?['config']);
        client(reply);
        if (official && !_preferenceLoaded && aliases.containsKey(model)) {
          _savedPreference(model);
        }
      });
      return;
    }
    if (official && suggestApiOnly && method == 'config/batchWrite') {
      final edits = m['params']?['edits'];
      final edit = edits is List
          ? edits.whereType<Map>().where((entry) {
              final key = entry['keyPath'];
              return key == 'model' ||
                  key is String &&
                      key.startsWith('profiles.') &&
                      key.endsWith('.model');
            }).lastOrNull
          : null;
      if (edit != null) {
        _watch(m, (reply) {
          client(reply);
          if (reply['result']?['status'] == 'ok') {
            _savedPreference(edit['value']);
          }
        });
        return;
      }
    }
    if (!const {
      'model/list',
      'thread/start',
      'thread/fork',
      'thread/resume',
      'thread/list',
      'turn/start',
      'thread/settings/update',
      'turn/steer',
      'turn/settings/update',
      'thread/sample',
      'thread/compact/start',
    }.contains(method)) {
      server(m);
      return;
    }
    final Packet p = m['params'] ??= <String, dynamic>{};
    // Desktop can create an unrelated title thread on its default provider
    // with a copy of the user's first message. There is no source thread ID
    // to verify. Never guess a destination from timing or the last selection.
    if ((routes.length > 1 || official && routes.isNotEmpty) &&
        (method == 'thread/start' && p['threadSource'] == 'thread_title' ||
            method == 'turn/start' && p['turnTrigger'] == 'thread_title')) {
      throw '无法核实自动标题任务的原服务商，已跳过。可手动重命名聊天。';
    }
    if (method == 'model/list') {
      p.remove('cursor');
      p['modelProvider'] = primary;
      p['limit'] = 1000;
      _watch(m, (reply) async {
        if (reply['error'] == null) {
          final result = reply['result'];
          if (result?['data'] is! List || result['nextCursor'] != null) {
            reject(m, '无法完整读取模型目录，请使用独立窗口。');
            return;
          }
          if (_refreshing) await (_readingCatalog ??= _readCatalog());
          result['data'] = menu(result['data']);
        }
        client(reply);
      });
      return;
    }
    if (method == 'thread/list') {
      p['modelProviders'] = [if (official) 'openai', ...routes.keys];
      server(m);
      return;
    }
    if (_checking && _startup.length < 64) {
      _startup.add(m);
      return;
    }
    if (!ready) throw '聚合订阅的服务商尚未就绪，请稍后重试或使用独立窗口。';
    final String? tid = p['threadId'];
    if (method == 'thread/start') {
      final String? requested = p['modelProvider'];
      if (requested != null && !known(requested)) {
        throw '未选择该服务商。';
      }
      p['allowProviderModelFallback'] = false;
      final picked = p['model'] ?? p['config']?['model'];
      if (picked == null || picked == '') {
        // A new chat may omit its model. Resolve the desktop preference as
        // a provider/model pair instead of letting the CLI inherit the alias
        // while starting the thread on the official provider.
        _rpc('config/read', {if (p['cwd'] != null) 'cwd': p['cwd']}, (reply) {
          final config = reply['result']?['config'];
          if (config is! Map || reply['error'] != null) {
            reject(m, '无法确认默认服务商，请重新选择模型。');
            return;
          }
          try {
            final c = resolve(_preferenceModel(config), requested ?? primary);
            if (requested != null && c.provider != requested) {
              reject(m, '默认模型和服务商不一致，请重新选择模型。');
              return;
            }
            _start(m, c);
          } catch (_) {
            reject(m, '默认模型不可用或与服务商不符，请重新选择模型。');
          }
        });
        return;
      }
      // An explicit API provider with a bare ID must never resolve to OpenAI.
      if (requested != null && routes.containsKey(requested)) {
        final qualified = alias(requested, _bare(picked));
        if (picked != qualified && picked != _bare(picked)) {
          throw '模型和服务商不一致，请重新选择模型。';
        }
        _start(m, resolve(qualified, requested));
        return;
      }
      _start(m, resolve(picked, primary));
      return;
    }
    if (tid == null || !threadPattern.hasMatch(tid)) throw '无法核实聊天编号。';
    if (method == 'thread/resume' || method == 'thread/fork') {
      // Desktop includes the rollout path even when it has a thread ID.
      // The CLI would prefer path/history over the ID we verify below.
      // Never forward an alternate source or silently discard real history.
      final history = p.remove('history');
      if (history != null && (history is! List || history.isNotEmpty)) {
        throw '聚合订阅无法从传入的聊天内容恢复，请从侧栏打开已保存的聊天。';
      }
      p.remove('path');
    }
    if (busy.contains(tid)) throw '正在切换或恢复该聊天，请稍后重试。';
    if (method == 'thread/resume' || !bindings.containsKey(tid)) {
      busy.add(tid);
      _rpc('thread/read', {'threadId': tid, 'includeTurns': false}, (response) {
        busy.remove(tid);
        final t = response['result']?['thread'];
        if (response['error'] != null ||
            t?['id'] != tid ||
            !known(t?['modelProvider'])) {
          reject(m, '找不到此聊天原来的服务商，已停止。');
          return;
        }
        final String origin = t['modelProvider'];
        final target = _saved(tid, origin);
        if (target == null) {
          reject(m, '上次使用的 API 不可用，请检查原配置后重开聚合订阅。');
          return;
        }
        if (origins.containsKey(tid) && origins[tid] != origin) {
          reject(m, '聊天归属已变化，请重新打开聚合订阅。');
          return;
        }
        origins[tid] = origin;
        bindings[tid] = target;
        if (method == 'thread/resume') {
          // Removing params.model alone lets config.toml override the
          // thread. Explicitly pin the real model and immutable CLI origin.
          p.remove('model');
          final saved = t['model'];
          final model = saved is String && saved.isNotEmpty
              ? _bare(saved)
              : target == 'openai'
              ? _officialDefault ?? ''
              : routes[target]['preferred'] as String;
          try {
            _start(m, (provider: origin, model: model));
          } catch (_) {
            reject(m, '无法核实原聊天的模型，请重新打开聊天。');
          }
          return;
        }
        fromClient(m);
      });
      return;
    }
    final source = bindings[tid]!;
    if (method == 'thread/fork') {
      final requested = p['modelProvider'];
      final c = resolve(
        p['model'],
        requested == origins[tid] ? source : requested ?? source,
      );
      if (c.provider != source) {
        unawaited(_changeProvider(m, tid, source, c));
        return;
      }
      _start(m, c);
      return;
    }
    final settings = p['collaborationMode']?['settings'];
    final value = p['model'] ?? settings?['model'];
    if (value != null) {
      final c = resolve(value, source);
      if (settings?['model'] != null &&
          settings['model'] != value &&
          settings['model'] != c.model) {
        throw '模型选择冲突，请重选模型。';
      }
      if (source != c.provider) {
        if (method != 'thread/settings/update' && method != 'turn/start') {
          throw '请等本轮结束后在模型菜单切换。';
        }
        unawaited(_changeProvider(m, tid, source, c));
        return;
      }
      p['model'] = c.model;
      if (settings != null) settings['model'] = c.model;
    }
    if (method == 'turn/start') {
      active.add(tid);
      _watch(m, (reply) {
        if (reply['error'] != null) active.remove(tid);
        client(reply);
      });
    } else {
      server(m);
    }
  }

  void _start(Packet m, Choice c) {
    final p = m['params'];
    final resume = m['method'] == 'thread/resume';
    final target = resume ? bindings[p['threadId']] : c.provider;
    if (preferredTier != null && target != null && target != 'openai') {
      final key = alias(target, c.model);
      // The destination profile owns speed, including implicit and resumed
      // openings that may carry another provider's previous tier.
      p['serviceTier'] = p['threadSource'] == 'thread_title'
          ? 'default'
          : preferredTier!(key);
      if (p['config'] is Map) p['config'].remove('service_tier');
    }
    p['modelProvider'] = c.provider;
    if (m['method'] == 'thread/fork') {
      p['deferGoalContinuation'] = true;
    }
    if (c.model.isNotEmpty) p['model'] = c.model;
    if (p['config'] is Map) {
      (p['config'] as Map).removeWhere(
        (k, _) =>
            k == 'model' ||
            k == 'model_provider' ||
            k == 'model_providers' ||
            k.startsWith('model_providers.'),
      );
    }
    _watch(m, (reply) {
      if (reply['error'] != null) {
        client(reply);
        return;
      }
      final r = reply['result'], thread = r?['thread'];
      final id = thread?['id'];
      if (id is! String ||
          r['modelProvider'] != c.provider ||
          thread['modelProvider'] != c.provider ||
          (r['model'] is String && _pickerPrefix.hasMatch(r['model'])) ||
          (c.model.isNotEmpty && r['model'] != c.model)) {
        reject(m, '服务商或模型与选择不一致，已停止。');
        return;
      }
      final target = _saved(id, c.provider);
      if (target == null ||
          (m['method'] == 'thread/resume' && id != p['threadId'])) {
        reject(m, '无法确认原聊天或上次选择的 API，已停止。');
        return;
      }
      origins[id] = c.provider;
      bindings[id] = target;
      _rememberSettings(id, r);
      _decorateModels(r, target);
      _decorate(thread);
      client(reply);
      if (m['method'] == 'thread/resume') {
        _openingDrafts.remove(id)?.complete();
      }
    });
  }

  // Start/resume and settings notifications use different field names.
  void _rememberSettings(String id, Packet r) {
    _lastSettings[id] = {
      for (final key in const [
        'modelProvider',
        'model',
        'disabledPluginIds',
        'cwd',
        'approvalPolicy',
        'approvalsReviewer',
        'activePermissionProfile',
        'serviceTier',
        'multiAgentMode',
      ])
        key: r[key],
      'environments': r['thread']['environments'],
      'sandboxPolicy': r['sandbox'],
      'effort': r['reasoningEffort'],
      'summary': null,
      'personality': null,
      'collaborationMode':
          r['collaborationMode'] ??
          {
            'mode': 'default',
            'settings': {
              'model': r['model'],
              'reasoning_effort': r['reasoningEffort'],
              'developer_instructions': null,
            },
          },
    };
  }

  // A flush only drains the pipe. Codex may consume adjacent messages in
  // one batch and compare the old settings against the new model and effort.
  // Return a separate action to run once Desktop opens the new conversation.
  Future<void Function()?> _ackPicker(
    Packet m,
    String tid,
    String source,
  ) async {
    final previous = _lastSettings[tid];
    if (m['method'] != 'thread/settings/update' ||
        previous == null ||
        previous['modelProvider'] != origins[tid] ||
        bindings[tid] != source ||
        !ready ||
        _switchingBlocked(tid)) {
      return null;
    }
    client({'id': m['id'], 'result': <String, dynamic>{}});
    await flushClient?.call();
    return () {
      if (!ready ||
          bindings[tid] != source ||
          !identical(_lastSettings[tid], previous)) {
        return;
      }
      final Packet settings = jsonDecode(jsonEncode(previous));
      _decorateModels(settings, source);
      client({
        'method': 'thread/settings/updated',
        'params': {'threadId': tid, 'threadSettings': settings},
      });
    };
  }

  Future<void> _changeProvider(
    Packet m,
    String tid,
    String source,
    Choice c,
  ) async {
    if (_switchingBlocked(tid) || !busy.add(tid)) {
      reject(m, '请等本轮结束，再切换服务商。');
      return;
    }
    try {
      final blocked = source == 'openai' || c.provider == 'openai';
      final fork = m['method'] == 'thread/fork';
      if (blocked || fork) {
        final ticket = blocked && !fork && summarize != null ? nonce() : null;
        final result = await channel.request('confirm', {
          'ticket': ?ticket,
          if (fork) 'fork': true,
          'sending': m['method'] == 'turn/start',
          'from': source,
          'to': c.provider,
          'model': c.model,
          'thread': tid,
        });
        // Acknowledging the notice must never authorize a switch or a fork.
        if (blocked) {
          if (ticket != null && result['ok'] == false) {
            final restore = await _ackPicker(m, tid, source);
            final accepted = result['handoff'] == ticket;
            if (restore != null || accepted) {
              // Cancel, copy-only and failed handoffs have no navigation.
              // Give the picker a separate processing window in those cases,
              // overlapping it with draft generation, never delaying delivery.
              final settle = restore == null
                  ? null
                  : Future<void>.delayed(const Duration(milliseconds: 300));
              if (accepted) {
                if (restore == null) {
                  reject(m, '原聊天未切换，消息未发送。');
                }
                final params = m['params'];
                final effort =
                    params['effort'] ??
                    params['collaborationMode']?['settings']?['reasoning_effort'];
                await _handoff(
                  ticket,
                  tid,
                  source,
                  c,
                  inputText(params['input']),
                  effort is String && effort.isNotEmpty ? effort : null,
                  waitForOpen: restore != null,
                );
              }
              await settle;
              restore?.call();
              busy.remove(tid);
              return;
            }
          }
          throw '官方订阅与 API 之间切换需要新建聊天。';
        }
        if (result['ok'] != true) throw '已取消切换，未发送消息。';
      }
      if (_switchingBlocked(tid) || bindings[tid] != source || !ready) {
        throw '当前聊天已变化，未切换服务商。';
      }
      if (fork) {
        busy.remove(tid);
        _start(m, c);
        return;
      }
      final Packet p = m['params'];
      final settings = p['collaborationMode']?['settings'];
      p['model'] = c.model;
      if (settings != null) settings['model'] = c.model;
      final sending = m['method'] == 'turn/start';
      // Complete the native model change before authorizing the next turn.
      // A direct turn may arrive without a preceding picker update.
      _pendingSettings[tid] = null;
      _rpc(
        'thread/settings/update',
        sending
            ? {
                'threadId': tid,
                'model': c.model,
                if (preferredTier != null) 'serviceTier': p['serviceTier'],
              }
            : p,
        (reply) {
          final snapshot = _pendingSettings.remove(tid);
          busy.remove(tid);
          if (reply['result'] is! Map ||
              reply['error'] != null ||
              _switchingBlocked(tid) ||
              bindings[tid] != source) {
            reject(m, '未能更新模型，服务商未变。');
            return;
          }
          try {
            final file = _file(tid);
            if (file != null) {
              atomicWrite(file, {
                'origin': origins[tid],
                'provider': c.provider,
              });
            }
          } catch (_) {
            bindings.remove(tid);
            reject(m, '无法保存服务商，已停止。请重新打开聊天。');
            return;
          }
          bindings[tid] = c.provider;
          if (snapshot != null) fromServer(snapshot);
          if (sending) {
            p['model'] = alias(c.provider, c.model);
            fromClient(m);
          } else {
            client({'id': m['id'], 'result': reply['result']});
          }
        },
      );
    } catch (e) {
      _pendingSettings.remove(tid);
      busy.remove(tid);
      reject(m, e is String ? e : '无法确认切换，未发送消息。');
    }
  }

  Future<Packet> _internal(String method, Packet params) async {
    final done = Completer<Packet>();
    final id = '$_prefix${++_seq}';
    _responses[id] = done.complete;
    try {
      server({'id': id, 'method': method, 'params': params});
      final reply = await done.future.timeout(const Duration(seconds: 12));
      return reply['result'] as Packet;
    } finally {
      _responses.remove(id);
    }
  }

  // Never replay the blocked operation. The only interactive write is a
  // fresh empty thread. A draft cannot authorize turn/start or thread/fork.
  Future<void> _handoff(
    String ticket,
    String tid,
    String source,
    Choice target,
    String pending,
    String? effort, {
    required bool waitForOpen,
  }) async {
    bool valid() => ready && bindings[tid] == source && !_switchingBlocked(tid);
    HandoffDraft? draft;
    Packet delivery(HandoffDraft d) => {
      'draft': d.copyText,
      if (Platform.isMacOS)
        'document': {
          ...d.document,
          'from': source == 'openai' ? '官方订阅' : routes[source]['name'],
          'to': target.provider == 'openai'
              ? '官方订阅'
              : routes[target.provider]['name'],
        },
    };
    String failure = '无法读取原聊天，请稍后重试。';
    try {
      if (!valid() || pending.length > 100000) {
        failure = '聊天状态已变化或待发文字过长，请重新选择模型。';
        throw const FormatException();
      }
      final read = await _internal('thread/read', {
        'threadId': tid,
        'includeTurns': true,
      });
      final t = read['thread'];
      if (!valid() || t['id'] != tid || t['modelProvider'] != origins[tid]) {
        throw const FormatException();
      }
      final history = historyForSummary(t['turns']);
      if (history.isEmpty) {
        failure = '没有可整理的已完成对话，请直接新建聊天。';
        throw const FormatException();
      }
      failure = '无法整理续聊文档，请重新选择模型。';
      final model = t['model'];
      draft = await prepareDraft(history, pending, () {
        if (model is! String ||
            model.isEmpty ||
            (source != 'openai' &&
                !aliases.containsKey(alias(source, model)))) {
          throw const FormatException();
        }
        return summarize!(source, model, history);
      });
      if (!valid()) throw const FormatException();
      if (Platform.isWindows) {
        await channel.request('draft', {'ticket': ticket, ...delivery(draft)});
        return;
      }
      final created = await _internal('thread/start', {
        'modelProvider': target.provider,
        'model': target.model,
        if (effort != null) 'config': {'model_reasoning_effort': effort},
        'allowProviderModelFallback': false,
        if (t['cwd'] is String) 'cwd': t['cwd'],
        if (t['projectId'] is String) 'projectId': t['projectId'],
      });
      final thread = created['thread'];
      final id = thread['id'];
      if (id is! String ||
          !threadPattern.hasMatch(id) ||
          id == tid ||
          bindings.containsKey(id) ||
          created['modelProvider'] != target.provider ||
          thread['modelProvider'] != target.provider ||
          created['model'] != target.model ||
          (effort != null && created['reasoningEffort'] != effort) ||
          thread['turns'] is! List ||
          thread['turns'].isNotEmpty ||
          !valid()) {
        throw const FormatException();
      }
      // A just-started thread may not be resumable before its first read.
      // Require a live, empty target with the requested model before delivery.
      final check = (await _internal('thread/read', {
        'threadId': id,
        'includeTurns': true,
      }))['thread'];
      if (check['id'] != id ||
          check['modelProvider'] != target.provider ||
          check['model'] != target.model ||
          (effort != null && check['reasoningEffort'] != effort) ||
          check['turns'] is! List ||
          check['turns'].isNotEmpty) {
        throw const FormatException();
      }
      bindings[id] = origins[id] = target.provider;
      _rememberSettings(id, created);
      final opened = waitForOpen ? Completer<void>() : null;
      if (opened != null) _openingDrafts[id] = opened;
      try {
        await channel.request('draft', {
          'ticket': ticket,
          'thread': id,
          ...delivery(draft),
        });
        // Some clients reuse an already loaded thread without resuming it.
        // Never leave the source locked if no resume reaches the router.
        await opened?.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
      } finally {
        _openingDrafts.remove(id);
      }
    } catch (_) {
      try {
        await channel.request('draft', {
          'ticket': ticket,
          if (draft != null) ...delivery(draft),
          if (draft == null) 'failure': failure,
        });
      } catch (_) {
        // Never redirect a draft if MuxWing has closed.
      }
    }
  }

  // Desktop prefers collaborationMode.settings.model over the outer model.
  // Keep the CLI's modelProvider (credential origin) separate from the picker.
  void _decorateModels(Map settings, String target) {
    void decorate(Map fields) {
      final model = fields['model'];
      if (model is String && model.isNotEmpty) {
        fields['model'] = alias(target, _bare(model));
      }
    }

    decorate(settings);
    final mode = settings['collaborationMode'];
    if (mode is Map && mode['settings'] is Map) decorate(mode['settings']);
  }

  void _decorate(dynamic t, {String? threadId}) {
    if (t is! Map) return;
    final provider = t['modelProvider'];
    final tid = threadId ?? t['id'];
    final bound = bindings[tid];
    if (bound != null) {
      _decorateModels(t, bound);
    } else if (provider is String &&
        (provider == 'openai' || provider.startsWith('mw_'))) {
      final target = tid is String ? _saved(tid, provider) : provider;
      _decorateModels(t, target ?? 'mw_unavailable');
    }
  }

  void fromServer(Packet m) {
    final id = m['id'];
    if (m['method'] == null && id != null) {
      final cb = _responses.remove(id);
      if (cb != null) {
        cb(m);
        return;
      }
      if (id is String && id.startsWith(_prefix)) return;
    }
    final p = m['params'];
    if (p is Map) {
      final tid = p['threadId'];
      if (m['method'] == 'turn/started' && tid is String) active.add(tid);
      if (m['method'] == 'turn/completed') active.remove(tid);
      if (m['method'] == 'thread/started') _decorate(p['thread']);
      if (m['method'] == 'thread/settings/updated' && tid is String) {
        if (_pendingSettings.containsKey(tid)) {
          _pendingSettings[tid] = m;
          return;
        }
        final settings = p['threadSettings'];
        if (settings is Packet &&
            settings['modelProvider'] == origins[tid] &&
            settings['model'] is String) {
          _lastSettings[tid] = settings;
        }
        _decorate(settings, threadId: tid);
      }
    }
    final r = m['result'];
    if (r is Map) {
      _decorate(r['thread']);
      if (r['data'] is List) {
        for (final row in r['data']) {
          if (row is Map &&
              row.containsKey('modelProvider') &&
              row.containsKey('id')) {
            _decorate(row);
          }
        }
      }
    }
    client(m);
  }
}
