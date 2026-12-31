import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'bridge.dart';
import 'compression.dart';
import 'connection.dart';
import 'model.dart';
import 'model_cache.dart';

typedef SwitchConsent = Future<bool> Function(SwitchPrompt prompt);
typedef ApiSelection = ({String run, String provider, String model});

// The consent prompt never includes chat content, credentials or thread IDs.
// Only a separately authorized draft may be delivered to the new thread.
class SwitchPrompt {
  final String run, title, action, from, to, model, chat, detail;
  final bool blocked;
  const SwitchPrompt._({
    required this.run,
    required this.title,
    required this.action,
    this.blocked = false,
    this.from = '',
    this.to = '',
    this.model = '',
    this.chat = '',
    this.detail = '',
  });

  factory SwitchPrompt({
    required String run,
    required Profile? source,
    required Profile? target,
    required String model,
    required String thread,
    required bool fork,
    required bool sending,
    bool offerDraft = false,
  }) {
    if (source == null || target == null) {
      if (offerDraft && !fork) {
        final name = target?.name ?? '官方订阅';
        return SwitchPrompt._(
          run: run,
          blocked: true,
          title: '从${source?.name ?? "官方订阅"}切换到$name？',
          detail:
              '需要新建聊天。短对话在本机整理，长对话由原模型生成摘要，可能消耗额度。'
              '保留原聊天，不会自动发送。'
              '${Platform.isMacOS ? "摘要会保存为本机临时 PDF，在新聊天中引用。" : "可复制续聊草稿。"}'
              '${sending ? "待发文字单独保留，原附件需重新添加。" : ""}'
              '${target == null ? "" : "请核对内容后再发给 ${Uri.parse(target.url).host}。"}',
          action: '带摘要续聊',
        );
      }
      final destination = target == null ? '官方订阅' : 'API';
      return SwitchPrompt._(
        run: run,
        blocked: true,
        title: sending
            ? '消息未发送，请新建聊天后使用$destination。'
            : '切换到$destination需要新建聊天。',
        action: '知道了',
      );
    }
    String label(Profile p) => '${p.name}（${p.url}）';
    return SwitchPrompt._(
      run: run,
      from: label(source),
      to: label(target),
      model: model.isEmpty ? '默认模型' : model,
      chat: thread.substring(thread.length - 8),
      title: '创建分支继续聊天？',
      detail: '新分支会带上聊天历史，原聊天保留。',
      action: '创建分支',
    );
  }

  static const warning = '继续聊天时，历史消息、代码、图片和工具结果可能发给新服务商。';

  Json get arguments => blocked
      ? {
          'run': run,
          'notice': title,
          'action': action,
          if (detail.isNotEmpty) 'detail': detail,
        }
      : {
          'run': run,
          'from': from,
          'to': to,
          'model': model,
          'chat': chat,
          'title': title,
          'detail': detail,
          'warning': warning,
          'action': action,
        };
}

String providerId(Profile p) {
  final identity = jsonEncode([p.id, endpoint(p.url)]);
  return 'mw_${sha256.convert(utf8.encode(identity)).toString().substring(0, 24)}';
}

// The control channel and each provider have separate ephemeral credentials.
// Only the individual bridges receive API keys.
class SharedHub {
  SharedHub._(this.server, this.official, this.consent, this._speed);
  final HttpServer server;
  final bool official;
  final bool _speed;
  final SwitchConsent consent;
  final token = uuid() + uuid(), run = uuid();
  final ready = Completer<void>();
  final bridges = <String, LocalBridge>{};
  final routes = <String, Json>{};
  final warnings = <String>[];
  bool _asking = false, _closed = false;
  Future<void> Function(Json)? _deliver;
  Future<void> Function(ApiSelection)? _usageBlocked;
  String? _ticket;
  Timer? _expiry, _draftExpiry;
  String? _lastDraft;
  String? get lastDraft => _lastDraft;
  bool uses(String id) => bridges.values.any((b) => b.profile.id == id);
  Json get args => {
    'id': sharedWindow,
    'pid': 0,
    'port': server.port,
    'token': token,
    'run': run,
  };

  static Future<SharedHub> start(
    List<Profile> profiles,
    bool official,
    Backend call,
    SwitchConsent consent, {
    bool compact = true,
    bool speed = false,
    Future<void> Function(Json)? deliver,
    Future<void> Function(ApiSelection)? usageBlocked,
    CompressionPolicy? compression,
    required SiteModels? Function(Profile, String) selection,
  }) async {
    if (profiles.isEmpty && !official) throw '请先勾选 API 模型。';
    final hub = SharedHub._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      official,
      consent,
      speed,
    );
    try {
      hub._deliver = deliver;
      if (official) hub._usageBlocked = usageBlocked;
      if (!compact) hub.warnings.add('当前 Codex 版本不支持自动压缩和续跑。');
      final available = profiles.map((p) => p.checked()).toList();
      // Assign names before discovery so an offline site never changes
      // which configuration a duplicate name refers to.
      final labels = <String>{'官方', '官方订阅'};
      final names = <String, String>{};
      for (final p in available) {
        if (names.containsKey(p.id)) throw '重复配置，请检查「${p.name}」。';
        var label = p.name;
        for (var n = 2; !labels.add(label.toLowerCase()); n++) {
          label = '${p.name} ($n)';
        }
        names[p.id] = label;
      }
      var count = 0;
      for (final p in available) {
        final String key;
        try {
          key = validKey(
            await call('resolve', {'profile': p.toJson()}) as String,
          );
        } catch (_) {
          hub.warnings.add('未接入「${names[p.id]}」：无法读取密钥。');
          continue;
        }
        final models = selection(p, key);
        if (models == null || models.ids.isEmpty) continue;
        count += models.ids.length;
        if (count > 4096) throw '已选模型超过 4096，请减少勾选数量。';
        final id = providerId(p);
        final bridge = await LocalBridge.start(
          p,
          key,
          allowed: models.ids.toSet(),
          v1: models.v1,
        );
        hub.bridges[id] = bridge;
        final options = compression == null ? p.compact : compression.effective;
        hub.routes[id] = {
          'ids': models.ids,
          'preferred': models.ids.contains(p.effective)
              ? p.effective
              : models.ids.first,
          'name': names[p.id],
          'port': bridge.server.port,
          'token': bridge.token,
          'fastMode': p.fastMode,
          if (compact && options != null) 'compact': options.toJson(),
        };
      }
      if (hub.routes.isEmpty && !official) throw '没有可用的已选模型。';
      hub.server.listen(hub._handle);
      return hub;
    } catch (_) {
      hub.stop();
      rethrow;
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    try {
      if (_closed ||
          request.method != 'POST' ||
          request.headers.value('authorization') != 'Bearer $token') {
        res.statusCode = 403;
        return;
      }
      final Json body = jsonDecode(
        await bounded(
          request,
          request.uri.path == '/draft' ? 1024 * 1024 : 4096,
        ),
      );
      Json result = {'ok': true};
      switch (request.uri.path) {
        case '/routes':
          result = {
            'routes': routes,
            'official': official,
            if (_speed && routes.isNotEmpty) 'speedPicker': true,
            if (_deliver != null) 'handoff': true,
            if (_usageBlocked != null && routes.isNotEmpty)
              'suggestApiOnly': true,
          };
        case '/usage-blocked':
          final notify = _usageBlocked;
          final provider = body['provider'], model = body['model'];
          if (notify == null ||
              _asking ||
              _ticket != null ||
              !ready.isCompleted ||
              provider is! String ||
              model is! String ||
              bridges[provider]?.allowed?.contains(model) != true) {
            res.statusCode = 409;
            return;
          }
          _asking = true;
          try {
            await notify((run: run, provider: provider, model: model));
          } finally {
            _asking = false;
          }
        case '/draft':
          final draft = body['draft'], id = body['thread'];
          final document = body['document'];
          if (_deliver == null ||
              (document != null &&
                  (document is! Map ||
                      draft == null ||
                      document['body'] is! String ||
                      document['pending'] is! String ||
                      document['section'] is! String ||
                      document['from'] is! String ||
                      document['to'] is! String)) ||
              _ticket == null ||
              body['ticket'] != _ticket ||
              (id != null && (id is! String || !uuidPattern.hasMatch(id))) ||
              (draft != null && (draft is! String || draft.isEmpty)) ||
              (draft == null && body['failure'] is! String)) {
            res.statusCode = 409;
            return;
          }
          _expiry?.cancel();
          _ticket = null;
          if (draft is String) {
            _lastDraft = draft;
            _draftExpiry?.cancel();
            _draftExpiry = Timer(
              const Duration(minutes: 5),
              () => _lastDraft = null,
            );
          }
          _asking = true;
          try {
            await _deliver!({
              'run': run,
              'thread': ?id,
              'draft': ?draft,
              'document': ?document,
              if (draft == null) 'failure': body['failure'],
            });
          } finally {
            _asking = false;
          }
        case '/ready':
          if (!ready.isCompleted) ready.complete();
        case '/confirm':
          final String from = body['from'],
              to = body['to'],
              model = body['model'],
              thread = body['thread'];
          if (_asking ||
              _ticket != null ||
              !ready.isCompleted ||
              from == to ||
              (from == 'openai' ? !official : !bridges.containsKey(from)) ||
              (to == 'openai' && !official) ||
              !uuidPattern.hasMatch(thread) ||
              (to != 'openai' &&
                  bridges[to]?.allowed?.contains(model) != true)) {
            res.statusCode = 409;
            return;
          }
          // Older helpers can still ask for an ordinary API switch.
          if (from != 'openai' && to != 'openai' && body['fork'] != true) {
            break;
          }
          _asking = true;
          try {
            final ticket = body['ticket'];
            final offer =
                _deliver != null &&
                ticket is String &&
                RegExp(r'^[a-zA-Z0-9_-]{32}$').hasMatch(ticket) &&
                body['fork'] != true &&
                (from == 'openai' || to == 'openai');
            final prompt = SwitchPrompt(
              offerDraft: offer,
              run: run,
              source: bridges[from]?.profile,
              target: bridges[to]?.profile,
              model: model,
              thread: thread,
              fork: body['fork'] == true,
              sending: body['sending'] == true,
            );
            final accepted = await consent(prompt);
            result = {'ok': !prompt.blocked && accepted && !_closed};
            if (accepted && !_closed && offer) {
              _lastDraft = null;
              _draftExpiry?.cancel();
              _ticket = ticket;
              result['handoff'] = ticket;
              _expiry = Timer(
                const Duration(seconds: 100),
                () => _ticket = null,
              );
            }
          } finally {
            _asking = false;
          }
        default:
          res.statusCode = 404;
          return;
      }
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(result));
    } catch (_) {
      res.statusCode = 400;
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  void stop() {
    if (_closed) return;
    _closed = true;
    _draftExpiry?.cancel();
    _lastDraft = null;
    _expiry?.cancel();
    _ticket = null;
    server.close(force: true);
    for (final bridge in bridges.values) {
      bridge.stop();
    }
  }
}
