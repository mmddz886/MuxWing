import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

const channel = MethodChannel('muxwing');
const standardModel = 'gpt-6.3-astra';
const official = 'official';
const sharedWindow = 'muxwing';
typedef Json = Map<String, dynamic>;
typedef Backend = Future<dynamic> Function(String method, Json args);

String uuid() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = 64 | (bytes[6] & 15);
  bytes[8] = 128 | (bytes[8] & 63);
  final s = bytes
      .map((e) => e.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

final uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
);
String validKey(String value) {
  if (!RegExp(r'^[!-~]{1,8192}$').hasMatch(value.trim())) {
    throw '请输入有效的 API Key，不能含空格或换行。';
  }
  return value.trim();
}

String mask(String value) {
  if (value.isEmpty) return '';
  final n = min(4, value.length ~/ 3);
  return '${value.substring(0, n)}********${value.substring(value.length - n)}';
}

String endpoint(String raw) {
  final value = raw.trim();
  const error = '请填写完整的 API 基础地址，不能包含账号、密码、查询参数或片段。';
  if (utf8.encode(value).length >= 2048 ||
      RegExp(r'[\s\\\x00-\x1f\x7f?#"]').hasMatch(value)) {
    throw error;
  }
  final parts = RegExp(
    r'^https?://([^/]+)(.*)$',
    caseSensitive: false,
  ).firstMatch(value);
  if (parts == null ||
      parts[1]!.contains('@') ||
      parts[1]!.contains('%') ||
      parts[1]!.endsWith(':')) {
    throw error;
  }
  try {
    final decoded = Uri.decodeComponent(parts[2]!);
    if (decoded.split('/').any((e) => e == '.' || e == '..') ||
        RegExp(r'[\x00-\x1f\x7f\\]').hasMatch(decoded)) {
      throw error;
    }
    final uri = Uri.parse(value);
    if (uri.host.isEmpty || uri.port < 1 || uri.port > 65535) throw error;
    if (uri.scheme != 'https' &&
        !['127.0.0.1', '::1', 'localhost'].contains(uri.host)) {
      throw '远程 API 端点必须使用 HTTPS。HTTP 仅限本机回环地址。';
    }
    return uri
        .toString()
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(
          RegExp(
            r'/(models|responses|chat/completions)$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceFirst(RegExp(r'/+$'), '');
  } on FormatException {
    throw error;
  }
}

enum CompactMode { count, context, hybrid, adaptive }

class CompactOptions {
  final CompactMode mode;
  final int percent;
  final int threshold;
  final bool resume;
  // Absent in older settings, where one switch controlled both behaviors.
  final bool? midTask;
  bool get midTaskEnabled => midTask ?? resume;
  // Preserve the Windows 1.0.0 display preference across backup and restore.
  final bool? overlay;
  const CompactOptions({
    this.threshold = 90,
    this.mode = CompactMode.adaptive,
    this.percent = 80,
    this.resume = false,
    this.midTask,
    this.overlay,
  });
  factory CompactOptions.from(Map m) => CompactOptions(
    threshold: m['threshold'],
    mode: CompactMode.values.byName(m['mode'] ?? 'count'),
    percent: (m['percent'] as int? ?? 80).clamp(1, 95),
    resume: m['resume'],
    midTask: m['midTask'] as bool?,
    overlay: m['overlay'] is bool ? m['overlay'] : null,
  );
  Json toJson() => {
    'threshold': threshold,
    if (mode != CompactMode.count) 'mode': mode.name,
    if (percent != 80) 'percent': percent,
    'resume': resume,
    if (midTask != null) 'midTask': midTask,
    if (overlay != null) 'overlay': overlay,
  };
}

class Profile {
  final String id, name, url, model, revision;
  final String? icon, keyID;
  final bool responses, fastMode;
  final CompactOptions? compact;
  Profile({
    required this.id,
    required this.revision,
    this.name = '',
    this.url = '',
    this.model = '',
    this.icon,
    this.keyID,
    this.responses = true,
    this.fastMode = false,
    this.compact,
  });
  factory Profile.blank() => Profile(id: uuid(), revision: uuid());
  factory Profile.from(Map data) => Profile(
    id: data['id'],
    revision: data['revision'],
    name: data['name'],
    url: data['endpoint'],
    model: data['model'] ?? '',
    icon: data['icon'],
    keyID: data['keyID'],
    responses: data['responses'],
    fastMode: data['fastMode'] ?? false,
    compact: data['compact'] == null
        ? null
        : CompactOptions.from(data['compact']),
  );
  Profile checked() {
    if (!uuidPattern.hasMatch(id) ||
        !uuidPattern.hasMatch(revision) ||
        keyID != null && !uuidPattern.hasMatch(keyID!)) {
      throw '配置标识无效。';
    }
    if (name.trim().isEmpty ||
        name.trim().characters.length > 60 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name.trim())) {
      throw '请输入 1 至 60 个字符的配置名称。';
    }
    if (!RegExp(r'^[a-zA-Z0-9_./:+@-]{0,191}$').hasMatch(model.trim())) {
      throw '请检查模型 ID，不能包含空格或特殊符号。';
    }
    if (compact != null &&
        (compact!.threshold < 2 || compact!.threshold > 95)) {
      throw '请输入 2 到 95 之间的整数作为压缩阈值。';
    }
    return Profile(
      compact: compact,
      id: id,
      revision: revision,
      name: name.trim(),
      url: endpoint(url),
      model: model.trim(),
      responses: responses,
      fastMode: fastMode,
      icon: icon,
      keyID: keyID,
    );
  }

  // A legacy model is only a preference when the provider still offers it.
  String get effective => model.isEmpty ? standardModel : model;
  bool get bridge => !responses;
  bool get hasKey => keyID != null;
  Json toJson() => {
    'id': id,
    'revision': revision,
    'name': name,
    'model': model,
    'endpoint': url,
    'responses': responses,
    'fastMode': fastMode,
    if (compact != null) 'compact': compact!.toJson(),
    if (icon != null) 'icon': icon,
    if (keyID != null) 'keyID': keyID,
  };
}

String message(Object e) => switch (e) {
  PlatformException() => e.message ?? '系统操作失败。',
  String() => e,
  SocketException() => '网络连接失败，请检查端点和网络。',
  HandshakeException() => '无法验证服务器的安全连接。',
  FileSystemException() => '无法访问本地文件，请检查目录、权限及占用情况。',
  _ => '操作失败，请检查配置格式、客户端版本和网络。',
};
