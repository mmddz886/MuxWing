import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:path/path.dart' as path;

import 'catalog.dart';
import 'history.dart' show checkPath;
import 'model.dart';
import 'windows.dart' show atomic;

String _checkedGroup(String raw) {
  final name = raw.trim();
  if (name.characters.length > 40 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
    throw '分组名称无效。';
  }
  return name;
}

class ProfileTag {
  final String group;
  // Kept for round trips with older installations.
  final bool favorite, paused;
  final List<String> wanted;
  const ProfileTag({
    this.group = '',
    this.favorite = false,
    this.paused = false,
    this.wanted = const [],
  });
  factory ProfileTag.from(Map data) {
    final group = _checkedGroup(data['group'] as String? ?? '');
    final wanted = List<String>.from(data['wanted'] ?? []);
    if (wanted.length > 4096 ||
        wanted.any((m) => !modelIdPattern.hasMatch(m) || m.startsWith('mw_'))) {
      throw '备份中的模型名称无效。';
    }
    return ProfileTag(
      group: group,
      favorite: data['favorite'] ?? false,
      paused: data['paused'] ?? false,
      wanted: wanted,
    );
  }
  ProfileTag change({String? group, List<String>? wanted}) => ProfileTag(
    group: group ?? this.group,
    favorite: favorite,
    paused: paused,
    wanted: wanted ?? this.wanted,
  );
  Json toJson() => {
    if (group.isNotEmpty) 'group': group,
    if (favorite) 'favorite': true,
    if (paused) 'paused': true,
    if (wanted.isNotEmpty) 'wanted': wanted,
  };
}

List<String> _groupNames(Iterable values) {
  final names = <String>{};
  for (final value in values) {
    final name = _checkedGroup(value as String);
    if (name.isEmpty) throw '分组名称不能为空。';
    names.add(name);
  }
  return List.unmodifiable(names);
}

class Organizer {
  // Profile IDs are UUIDs. Older readers accept this object as an empty tag.
  static const _index = '@groups';
  List<String> names = const [];
  final Map<String, ProfileTag> tags = {};
  String? _snapshot;
  String? _orderSnapshot;
  bool available = true;
  File _file(String root) => File(path.join(root, 'profile-groups.json'));
  File _orderFile(String root) => File(path.join(root, 'profile-order.json'));
  ProfileTag operator [](String id) => tags[id] ?? const ProfileTag();

  String? _read(File file) {
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        checkPath(file.path);
      }
      return file.readAsStringSync();
    } on PathNotFoundException {
      return null;
    }
  }

  List<Profile> orderedProfiles(String root, List<Profile> profiles) {
    _orderSnapshot = null;
    try {
      final raw = _read(_orderFile(root));
      if (raw == null) return profiles;
      final ids = jsonDecode(raw) as List;
      _orderSnapshot = raw;
      final remaining = {for (final p in profiles) p.id: p};
      return [for (final id in ids) ?remaining.remove(id), ...remaining.values];
    } catch (_) {
      // Unreadable display preferences must not block loading the registry.
      return profiles;
    }
  }

  // Reordering never changes the registry order used for routing. If a
  // cross-group drop fails, undo only our own display-order write.
  void saveOrder(
    String root,
    List<Profile> order, {
    Map<String, ProfileTag> changes = const {},
    Iterable<String>? groups,
  }) {
    final change = _SettingChange(
      _orderFile(root),
      _orderSnapshot,
      jsonEncode([for (final p in order) p.id]),
    );
    if (changes.isNotEmpty) requireCurrent(root);
    change.apply();
    try {
      if (changes.isNotEmpty) save(root, changes, groups: groups);
    } catch (_) {
      change.undo();
      rethrow;
    }
    _orderSnapshot = change.after;
  }

  void load(String root) {
    available = false;
    final raw = _read(_file(root));
    if (raw == null && _snapshot != null) throw '分组文件已移除。';
    final data = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Json;
    final index = data.remove(_index) as Json?;
    final saved = _groupNames(index?['names'] as List? ?? const []);
    final items = data.map((id, value) => MapEntry(id, ProfileTag.from(value)));
    names = saved;
    tags
      ..clear()
      ..addAll(items);
    _snapshot = raw;
    available = true;
  }

  void requireCurrent(String root) {
    if (!available) throw '分组文件异常，已暂停使用 API 配置。';
    try {
      if (_read(_file(root)) != _snapshot) throw '分组文件已变化，请重新打开 MuxWing。';
    } catch (_) {
      available = false;
      rethrow;
    }
  }

  String _merged(Map<String, ProfileTag> changes, List<String> groups) {
    for (final tag in changes.values) {
      ProfileTag.from(tag.toJson());
    }
    // Preserve unknown fields, including on profiles moved between groups.
    final next = _snapshot == null
        ? <String, dynamic>{}
        : jsonDecode(_snapshot!) as Json;
    if (groups.isNotEmpty || next.containsKey(_index)) {
      next[_index] = {...?next[_index] as Json?, 'names': groups};
    }
    for (final entry in changes.entries) {
      final value = (next[entry.key] as Json? ?? <String, dynamic>{})
        ..removeWhere(
          (key, _) =>
              const {'group', 'favorite', 'paused', 'wanted'}.contains(key),
        )
        ..addAll(entry.value.toJson());
      if (value.isEmpty) {
        next.remove(entry.key);
      } else {
        next[entry.key] = value;
      }
    }
    return jsonEncode(next);
  }

  void save(
    String root,
    Map<String, ProfileTag> changes, {
    Iterable<String>? groups,
  }) {
    final file = _file(root);
    checkPath(file.path);
    requireCurrent(root);
    final updated = _groupNames([
      ...groups ?? names,
      for (final tag in changes.values)
        if (tag.group.isNotEmpty) tag.group,
    ]);
    final raw = _merged(changes, updated);
    atomic(file, raw, beforeReplace: () => requireCurrent(root));
    _snapshot = raw;
    names = updated;
    tags
      ..addAll(changes)
      ..removeWhere((_, t) => t.toJson().isEmpty);
  }
}

class BackupRow {
  final Profile profile;
  final ProfileTag tag;
  final String? key;
  const BackupRow(this.profile, this.tag, [this.key]);
  // Key references and legacy per-profile compression belong to this device.
  Json _portableProfile() => profile.toJson()
    ..remove('keyID')
    ..remove('compact');

  Json export(bool includeKeys) => {
    'profile': _portableProfile(),
    'tag': tag.toJson(),
    if (includeKeys && key != null) 'key': key,
  };
  Json restore() => {
    'profile': _portableProfile(),
    if (key != null) 'key': key,
  };
}

class ProfileBackup {
  static const limit = 32 * 1024 * 1024;
  static const localLimit = 256 * 1024 * 1024;
  static const format = 'MuxWing.profiles.v1';
  // Old unencrypted files and automatic recovery points never carry keys.
  static const plaintextFormat = '$format.plaintext';
  final List<BackupRow> rows;
  final List<String> emptyGroups, groupOrder;
  ProfileBackup(
    this.rows, {
    this.emptyGroups = const [],
    this.groupOrder = const [],
  });

  static bool _validIcon(String icon) {
    const prefix = 'data:image/png;base64,';
    if (!icon.startsWith(prefix)) {
      return RegExp(r'^[a-z0-9.]{1,120}$').hasMatch(icon) ||
          (utf8.encode(icon).length <= 64 &&
              icon.characters.length == 1 &&
              !RegExp(r'[\x00-\x1f\x7f]').hasMatch(icon));
    }
    if (icon.length >= 270000) return false;
    try {
      final bytes = base64Decode(icon.substring(prefix.length));
      if (bytes.length < 33) return false;
      final header = ByteData.sublistView(bytes);
      return header.getUint32(0) == 0x89504e47 &&
          header.getUint32(4) == 0x0d0a1a0a &&
          header.getUint32(8) == 13 &&
          header.getUint32(12) == 0x49484452 &&
          [
            header.getUint32(16),
            header.getUint32(20),
          ].every((n) => n > 0 && n <= 160);
    } on FormatException {
      return false;
    }
  }

  Future<Uint8List> encode({
    String? password,
    bool local = false,
    bool includePlaintextKeys = false,
  }) async {
    if (local && (password != null || includePlaintextKeys)) {
      throw '本机恢复点不包含密钥。';
    }
    if (password != null && includePlaintextKeys) {
      throw ArgumentError('加密备份不能同时选择明文导出。');
    }
    if (!local &&
        ((rows.isEmpty && emptyGroups.isEmpty) || rows.length > 500)) {
      throw '请选择 1 到 500 条配置。';
    }
    if (password != null && password.length < 10) throw '密码至少需要 10 个字符。';
    final plain = utf8.encode(
      jsonEncode({
        'format': includePlaintextKeys ? plaintextFormat : format,
        'created': DateTime.now().toUtc().toIso8601String(),
        'rows': [
          for (final r in rows)
            r.export(password != null || includePlaintextKeys),
        ],
        if (emptyGroups.isNotEmpty) 'emptyGroups': _groupNames(emptyGroups),
        if (groupOrder.isNotEmpty) 'groupOrder': _groupNames(groupOrder),
      }),
    );
    if (plain.length > (local ? localLimit : limit)) throw '备份过大，请分批导出。';
    if (password == null) return plain;
    final bytes = await Isolate.run(() => _seal(plain, password));
    if (bytes.length > limit) throw '备份过大，请分批导出。';
    return bytes;
  }

  static Future<SecretKey> _derive(String password, List<int> salt) => Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 600000,
    bits: 256,
  ).deriveKeyFromPassword(password: password, nonce: salt);
  static Future<Uint8List> _seal(Uint8List plain, String password) async {
    final random = Random.secure();
    final salt = List.generate(16, (_) => random.nextInt(256));
    final cipher = AesGcm.with256bits();
    final box = await cipher.encrypt(
      plain,
      secretKey: await _derive(password, salt),
    );
    return utf8.encode(
      jsonEncode({
        'format': '$format.encrypted',
        'salt': base64Encode(salt),
        'box': base64Encode(box.concatenation()),
      }),
    );
  }

  static Future<Json> _unseal(Json data, String password) async {
    try {
      final salt = base64Decode(data['salt']);
      if (salt.length != 16) throw const FormatException();
      final box = SecretBox.fromConcatenation(
        base64Decode(data['box']),
        nonceLength: 12,
        macLength: 16,
      );
      final plain = await AesGcm.with256bits().decrypt(
        box,
        secretKey: await _derive(password, salt),
      );
      return jsonDecode(utf8.decode(plain)) as Json;
    } catch (_) {
      throw '密码错误或备份已损坏。';
    }
  }

  static Json envelope(List<int> bytes, {bool local = false}) {
    if (bytes.length > (local ? localLimit : limit)) throw '备份文件过大。';
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Json ||
        ![
          format,
          '$format.encrypted',
          if (!local) plaintextFormat,
        ].contains(data['format'])) {
      throw '无法识别此版本的备份。';
    }
    return data;
  }

  static Future<ProfileBackup> decode(
    Json envelope, {
    String? password,
    bool local = false,
  }) async {
    final encrypted = envelope['format'] == '$format.encrypted';
    final plaintextKeys = !local && envelope['format'] == plaintextFormat;
    if (encrypted && password == null) throw '请输入备份密码。';
    final data = encrypted
        ? await Isolate.run(() => _unseal(envelope, password!))
        : envelope;
    final rows = data['rows'];
    final emptyGroups = _groupNames(data['emptyGroups'] as List? ?? const []);
    if (data['format'] != (plaintextKeys ? plaintextFormat : format) ||
        rows is! List ||
        (!local && rows.length > 500)) {
      throw '备份格式无效。';
    }
    if (rows.isEmpty && emptyGroups.isEmpty) {
      throw '备份中没有可恢复的配置或空分组。';
    }
    final result = <BackupRow>[];
    final names = <String>{};
    for (final r in rows) {
      if (!encrypted && !plaintextKeys && r['key'] != null) {
        throw '拒绝导入旧版备份中的明文密钥。';
      }
      final p = Profile.from({
        ...Map<String, dynamic>.from(r['profile']),
        'id': uuid(),
        'revision': uuid(),
        'keyID': null,
        'compact': null, // Ignore legacy compression and resume options.
      }).checked();
      final icon = p.icon;
      if (r['key'] != null && p.url != r['profile']['endpoint']) {
        throw '备份地址已变化，无法导入密钥。请在原设备核对地址后重新导出。';
      }
      if (icon != null && !_validIcon(icon)) {
        throw '备份中的图标无效。';
      }
      if (!names.add(p.name.toLowerCase())) throw '备份中存在重名配置。';
      result.add(
        BackupRow(
          p,
          ProfileTag.from(r['tag'] ?? {}),
          r['key'] == null ? null : validKey(r['key']),
        ),
      );
    }
    return ProfileBackup(
      result,
      emptyGroups: emptyGroups,
      groupOrder: _groupNames(data['groupOrder'] as List? ?? const []),
    );
  }
}

// New IDs cannot be used until the registry commits. Install their settings
// first, verify again at registry replacement, and undo only our own writes.
class _SettingChange {
  final File file;
  final String? before;
  final String after;
  _SettingChange(this.file, this.before, this.after);

  void check(String? expected) {
    checkPath(file.path);
    String? current;
    try {
      current = file.readAsStringSync();
    } on PathNotFoundException {
      current = null;
    }
    if (current != expected) throw '设置文件已变化，请重新打开 MuxWing。';
  }

  void apply() {
    check(before);
    atomic(file, after, beforeReplace: () => check(before));
  }

  void undo() {
    check(after);
    if (before == null) {
      file.deleteSync();
    } else {
      atomic(file, before!, beforeReplace: () => check(after));
    }
  }
}

Future<void> commitRestore({
  required String root,
  required Organizer organizer,
  List<String> emptyGroups = const [],
  List<String> groupOrder = const [],
  required List<BackupRow> rows,
  required Backend backend,
}) async {
  if (rows.isEmpty && emptyGroups.isEmpty) return;
  organizer.requireCurrent(root);
  final included = {
    for (final r in rows)
      if (r.tag.group.isNotEmpty) r.tag.group,
    ...emptyGroups,
  };
  final groups = organizer._merged(
    {for (final r in rows) r.profile.id: r.tag},
    _groupNames([
      ...organizer.names,
      ...groupOrder.where(included.contains),
      ...included,
    ]),
  );
  final change = _SettingChange(
    organizer._file(root),
    organizer._snapshot,
    groups,
  );
  final changed = change.before != change.after;
  if (changed) change.apply();
  if (rows.isEmpty) return;
  try {
    await backend('restore', {
      'rows': [for (final row in rows) row.restore()],
      'settings': {path.basename(change.file.path): groups},
    });
  } catch (_) {
    if (changed) {
      try {
        change.undo();
      } catch (_) {
        organizer.available = false;
        throw '导入中止。分组文件被占用或发生外部更改，已停止覆盖，请检查并重开 MuxWing。';
      }
    }
    rethrow;
  }
}
