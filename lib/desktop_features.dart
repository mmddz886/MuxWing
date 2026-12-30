import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import 'connection.dart';
import 'model.dart';
import 'windows.dart' show atomic;

const appVersion = '2.2.0';
const hotkeys = ['', 'M', 'K', 'J'];

String monitorId(Profile p) =>
    sha256.convert(utf8.encode(jsonEncode([p.id, p.url, p.keyID]))).toString();

class DesktopSettings {
  final ThemeMode theme;
  final bool background, autoCheck;
  final String shortcut;
  final Set<String> monitored;
  const DesktopSettings({
    this.theme = ThemeMode.system,
    this.background = true,
    this.autoCheck = true,
    this.shortcut = '',
    this.monitored = const {},
  });

  DesktopSettings copyWith({
    ThemeMode? theme,
    bool? background,
    bool? autoCheck,
    String? shortcut,
    Set<String>? monitored,
  }) => DesktopSettings(
    theme: theme ?? this.theme,
    background: background ?? this.background,
    autoCheck: autoCheck ?? this.autoCheck,
    shortcut: shortcut ?? this.shortcut,
    monitored: monitored ?? this.monitored,
  );

  factory DesktopSettings.parse(String raw) {
    final data = jsonDecode(raw) as Json;
    final monitored = (data['monitored'] as List).cast<String>().toSet();
    if (data['schema'] != 1 ||
        !hotkeys.contains(data['shortcut']) ||
        monitored.any((s) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(s))) {
      throw const FormatException();
    }
    return DesktopSettings(
      theme: ThemeMode.values.byName(data['theme'] as String),
      background: data['background'] as bool,
      autoCheck: data['autoCheck'] as bool,
      shortcut: data['shortcut'] as String,
      monitored: monitored,
    );
  }
  Json toJson() => {
    'schema': 1,
    'theme': theme.name,
    'background': background,
    'autoCheck': autoCheck,
    'shortcut': shortcut,
    'monitored': monitored.toList(),
  };
}

class DesktopStore {
  final File file;
  String? _snapshot;
  DesktopStore(String root)
    : file = File(path.join(root, 'desktop-settings.json'));

  String? _read() {
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file || file.lengthSync() > 1024 * 1024) {
      throw const FormatException();
    }
    return file.readAsStringSync();
  }

  DesktopSettings load() {
    final raw = _read();
    final result = raw == null
        ? const DesktopSettings()
        : DesktopSettings.parse(raw);
    _snapshot = raw;
    return result;
  }

  void requireCurrent() {
    if (_snapshot != _read()) throw '设置已在其他窗口修改，请重新启动。';
  }

  void save(DesktopSettings value) {
    final raw = jsonEncode(value.toJson());
    atomic(file, raw, beforeReplace: requireCurrent);
    _snapshot = raw;
  }
}

class ReleaseInfo {
  final String version;
  final Set<String> assets;
  ReleaseInfo(this.version, this.assets);

  factory ReleaseInfo.parse(String raw) {
    final data = jsonDecode(raw) as Json;
    final version = data['tag_name'] as String;
    if (data['draft'] != false ||
        data['prerelease'] != false ||
        !RegExp(
          r'^(0|[1-9]\d{0,7})(\.(0|[1-9]\d{0,7})){2}$',
        ).hasMatch(version)) {
      throw const FormatException();
    }
    return ReleaseInfo(version, {
      for (final a in data['assets'] as List)
        if (a['state'] == 'uploaded') a['name'] as String,
    });
  }

  bool newerThan(String current) {
    final lhs = version.split('.').map(int.parse).toList();
    final rhs = current.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (lhs[i] != rhs[i]) return lhs[i] > rhs[i];
    }
    return false;
  }

  // Construct all links locally. The release payload never supplies a URL.
  String link({bool? zip, required bool windows}) {
    const root = 'https://github.com/mmddz886/MuxWing/releases';
    final file = windows
        ? (zip == true
              ? 'MuxWing-Windows-x64.zip'
              : 'MuxWing-Windows-x64-Setup.exe')
        : (zip == true ? 'MuxWing-macOS.zip' : 'MuxWing-macOS.dmg');
    return zip != null && assets.contains(file)
        ? '$root/download/$version/$file'
        : '$root/tag/$version';
  }
}

Future<ReleaseInfo> latestRelease(HttpClient client) async {
  try {
    final request = await client.getUrl(
      Uri.https('api.github.com', '/repos/mmddz886/MuxWing/releases/latest'),
    );
    request.followRedirects = false;
    request.headers.set('User-Agent', 'MuxWing/$appVersion');
    request.headers.set('Accept', 'application/vnd.github+json');
    final response = await request.close();
    if (response.statusCode != 200) throw const HttpException('无法获取版本');
    return ReleaseInfo.parse(await bounded(response, 1024 * 1024));
  } finally {
    client.close(force: true);
  }
}

class HealthResult {
  final int? latency;
  final DateTime at;
  final String? lastError;
  final DateTime? failedAt;
  HealthResult.success(int ms, HealthResult? previous)
    : latency = ms,
      at = DateTime.now(),
      lastError = previous?.lastError,
      failedAt = previous?.failedAt;
  HealthResult.failure(String error)
    : latency = null,
      at = DateTime.now(),
      lastError = error,
      failedAt = DateTime.now();
}

String healthError(Object error) {
  if (error is TimeoutException) return '请求超时';
  if (error is SocketException) return '网络连接失败';
  if (error is HandshakeException) return '安全连接失败';
  final code = RegExp(r'HTTP (\d{3})').firstMatch(error.toString())?[1];
  return switch (code) {
    '401' => '密钥验证失败（401）',
    '403' => '无访问权限（403）',
    '429' => '请求受限（429）',
    null => '无法读取模型列表',
    _ => 'HTTP $code',
  };
}

// One request at a time, including while the user changes the watch list.
class HealthMonitor {
  final Map<String, HealthResult> results = {};
  final Map<String, Profile> _queue = {};
  String? current;
  ConnectionCheck? _probe;
  bool _disposed = false;
  int _generation = 0;
  void retain(Set<String> allowed) {
    results.removeWhere((id, _) => !allowed.contains(id));
    _queue.removeWhere((id, _) => !allowed.contains(id));
    if (current != null && !allowed.contains(current)) {
      _generation++;
      _probe?.stop();
    }
  }

  void dispose() {
    _disposed = true;
    retain({});
  }

  Future<void> run(
    Iterable<Profile> items, {
    required bool Function(Profile) allowed,
    required Future<String> Function(Profile) resolve,
    required VoidCallback changed,
  }) async {
    if (_disposed) return;
    for (final p in items) {
      final id = monitorId(p);
      if (id != current) _queue[id] = p;
    }
    if (current != null) return;
    while (_queue.isNotEmpty && !_disposed) {
      final id = _queue.keys.first;
      final profile = _queue.remove(id)!;
      final generation = _generation;
      bool valid() =>
          !_disposed && generation == _generation && allowed(profile);
      if (!valid()) continue;
      current = id;
      changed();
      try {
        final key = await resolve(profile).timeout(const Duration(seconds: 10));
        if (!valid()) continue;
        final probe = _probe = ConnectionCheck();
        final clock = Stopwatch()..start();
        await probe
            .models(profile.url, key)
            .timeout(const Duration(seconds: 12));
        if (valid()) {
          results[id] = HealthResult.success(
            clock.elapsedMilliseconds,
            results[id],
          );
        }
      } catch (e) {
        if (valid()) results[id] = HealthResult.failure(healthError(e));
      } finally {
        _probe?.stop();
        _probe = null;
        current = null;
        if (!_disposed) changed();
      }
    }
  }
}
