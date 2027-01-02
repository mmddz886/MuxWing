import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'model.dart';
import 'connection.dart';
import 'windows.dart' show atomic;

typedef ModelCount = ({int selected, int total});
typedef SiteModels = ({List<String> ids, bool v1});

class ModelList {
  final List<String> ids;
  final Set<String> selected;
  final bool v1;

  ModelList(List<String> models, this.v1, [Set<String> choices = const {}])
    : ids = List.unmodifiable(models),
      selected = Set.unmodifiable(models.where(choices.contains));

  ModelCount get count => (selected: selected.length, total: ids.length);

  SiteModels? get picked =>
      selected.isEmpty ? null : (ids: selected.toList(), v1: v1);
}

// Store the selection with the catalog. Only an authenticated snapshot can
// become a launch catalog. An old, unfiltered cache cannot opt a model in.
class ModelCache {
  final String root;
  const ModelCache(this.root);
  File _file(Profile p) {
    if (!uuidPattern.hasMatch(p.id)) throw const FormatException();
    return File(path.join(root, 'model-cache', '${p.id}.json'));
  }

  String _tag(Profile p, String key, ModelList models) {
    final bytes = utf8.encode(
      jsonEncode([
        2,
        p.id,
        p.revision,
        p.url,
        p.keyID,
        p.responses,
        models.v1,
        models.ids,
        models.selected.toList(),
      ]),
    );
    return Hmac(sha256, utf8.encode(key)).convert(bytes).toString();
  }

  Json? _data(Profile p) {
    try {
      final file = _file(p);
      if (!file.existsSync() ||
          FileSystemEntity.isLinkSync(file.parent.path) ||
          FileSystemEntity.isLinkSync(file.path) ||
          file.lengthSync() > 2 * 1024 * 1024) {
        return null;
      }
      return jsonDecode(file.readAsStringSync()) as Json;
    } on Object {
      return null;
    }
  }

  // Display only. Opening a window still requires a verified selection.
  ModelCount? countHint(Profile p) {
    final data = _data(p);
    if (data == null ||
        data['tag'] is! String ||
        (data['revision'] != null && data['revision'] != p.revision)) {
      return null;
    }
    final ids = data['ids'], selected = data['selected'];
    if (ids is! List ||
        selected is! List ||
        ids.length > 4096 ||
        selected.length > ids.length) {
      return null;
    }
    return (selected: selected.length, total: ids.length);
  }

  // Hints in a key-free backup are never used for launch or authentication.
  List<String> backupSelection(Profile p) {
    if (countHint(p) == null) return [];
    final list = _data(p)?['selected'];
    return list is List
        ? list
              .whereType<String>()
              .where((m) => modelIdPattern.hasMatch(m) && !m.startsWith('mw_'))
              .toSet()
              .toList()
        : [];
  }

  bool hasSelection(Profile p) => (countHint(p)?.selected ?? 0) > 0;

  ModelList? read(Profile p, String key) {
    try {
      final data = _data(p);
      if (data == null) return null;
      final ids = List<String>.from(data['ids']);
      final bool v1 = data['v1'];
      if (ids.length > 4096 ||
          ids.any(
            (id) => !modelIdPattern.hasMatch(id) || id.startsWith('mw_'),
          ) ||
          (v1 && Uri.parse(p.url).path.isNotEmpty)) {
        return null;
      }
      final models = ModelList(ids, v1, Set<String>.from(data['selected']));
      return data['tag'] == _tag(p, key, models) ? models : null;
    } on Object {
      return null;
    }
  }

  SiteModels? selection(Profile p, String key) => read(p, key)?.picked;

  void save(Profile p, String key, ModelList models, {DateTime? refreshedAt}) {
    final file = _file(p);
    file.parent.createSync(recursive: true);
    if (FileSystemEntity.isLinkSync(file.parent.path) ||
        FileSystemEntity.isLinkSync(file.path)) {
      throw '无法安全保存模型选择。';
    }
    final old = _data(p);
    final previous = old?['refreshedAt'];
    final stamp =
        refreshedAt?.toUtc().toIso8601String() ??
        (old?['revision'] == p.revision && previous is String
            ? previous
            : null);
    atomic(file, {
      'revision': p.revision,
      'v1': models.v1,
      'ids': models.ids,
      'selected': models.selected.toList(),
      'tag': _tag(p, key, models),
      if (stamp is String) 'refreshedAt': stamp,
    });
  }

  DateTime? refreshedAt(Profile p) {
    final value = _data(p)?['refreshedAt'];
    if (value is! String) return null;
    return DateTime.tryParse(value)?.toUtc();
  }

  Future<ModelList> refresh(
    Profile p,
    String key,
    ConnectionCheck check,
  ) async {
    try {
      final ids = await check.models(p.url, key, allowEmpty: true);
      ids.removeWhere((id) => id.startsWith('mw_'));
      if (ids.length > 4096) throw '模型数量超过 4096，请缩小可用范围。';
      final next = ModelList(
        ids,
        check.resolvedBase == '${p.url}/v1',
        read(p, key)?.selected ?? const {},
      );
      save(p, key, next, refreshedAt: DateTime.now());
      return next;
    } catch (_) {
      if (check.accessDenied) discard(p);
      rethrow;
    }
  }

  void discard(Profile p) {
    final file = _file(p);
    try {
      if (!FileSystemEntity.isLinkSync(file.parent.path) && file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException {
      // Invalid entries are also rejected on read.
    }
  }
}
