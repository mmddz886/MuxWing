import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

enum DiagnosticLevel { debug, info, warning, error, fatal }

/// Removes credentials before diagnostics reach either a file or an export.
/// Callers must still pass errors and small operational metadata, never request
/// bodies, chat messages, configuration objects, or environment maps.
class DiagnosticRedactor {
  static const replacement = '[REDACTED]';
  final Set<String> _secrets = {};
  final String? _home;

  DiagnosticRedactor({String? homeDirectory})
    : _home =
          homeDirectory ??
          Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'];

  void registerSecrets(Iterable<String> values) {
    for (final value in values) {
      if (value.isEmpty || value.length > 16384 || _secrets.length >= 2048) {
        continue;
      }
      _secrets.add(value);
      _secrets.add(Uri.encodeComponent(value));
      _secrets.add(
        jsonEncode(value).substring(1, jsonEncode(value).length - 1),
      );
    }
  }

  String redact(String value, {int maxBytes = 8192}) {
    // Bound work even when an upstream exception includes a huge response.
    var text = value.length > 65536 ? value.substring(0, 65536) : value;
    final secrets = _secrets.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final secret in secrets) {
      text = text.replaceAll(secret, replacement);
    }
    text = text.replaceAllMapped(
      RegExp(r'''\bhttps?://[^\s<>"'\)\]\}]+''', caseSensitive: false),
      (match) {
        final raw = match[0]!;
        final uri = Uri.tryParse(raw);
        if (uri == null || uri.host.isEmpty) return '[REDACTED_URL]';
        return Uri(
          scheme: uri.scheme,
          host: uri.host,
          port: uri.hasPort ? uri.port : null,
          path: uri.path,
          query: uri.hasQuery ? 'redacted' : null,
          fragment: uri.hasFragment ? 'redacted' : null,
        ).toString();
      },
    );
    text = text.replaceAllMapped(
      RegExp(
        r'''((?:proxy-authorization|authorization)\s*[:=]\s*)(?:Bearer\s+|Basic\s+)?(?:\[REDACTED\]|[^\s,;\}\]\r\n]+)''',
        caseSensitive: false,
      ),
      (m) => '${m[1]}$replacement',
    );
    text = text.replaceAllMapped(
      RegExp(
        r'''((?:set-cookie|cookie)\s*[:=]\s*)[^\r\n]*''',
        caseSensitive: false,
      ),
      (m) => '${m[1]}$replacement',
    );
    text = text.replaceAllMapped(
      RegExp(
        r'''(["']?(?:authorization|proxy-authorization|x-api-key|api[_-]?key|openai_api_key|codex_api_key|access[_-]?token|refresh[_-]?token|id[_-]?token|token|password|passwd|pwd|secret|client[_-]?secret|cookie|set-cookie)["']?\s*[:=]\s*)(?:\[REDACTED\]|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;\}\]]+)''',
        caseSensitive: false,
      ),
      (m) => '${m[1]}"$replacement"',
    );
    text = text.replaceAll(
      RegExp(
        r'\b(?:Bearer|Basic)\s+[^\s"\x27,;\}\]\r\n]+',
        caseSensitive: false,
      ),
      'Bearer $replacement',
    );
    text = text.replaceAll(
      RegExp(r'\b(?:sk|rk|pk)-(?:[A-Za-z0-9_-]{4,})'),
      replacement,
    );
    text = text.replaceAll(
      RegExp(r'\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'),
      replacement,
    );
    text = text.replaceAllMapped(
      RegExp(
        r'''(["']?(?:request[_-]?body|response[_-]?body|body|prompt|messages|input|output|content|payload|configuration|config|profiles|headers|environment)["']?\s*[:=]\s*)[\s\S]*''',
        caseSensitive: false,
      ),
      (m) => '${m[1]}[REDACTED_PAYLOAD]',
    );
    // JSON response bodies printed on a following line are not diagnostics.
    text = text.replaceAll(
      RegExp(r'[\r\n]\s*[\{\[][\s\S]*'),
      '\n[REDACTED_PAYLOAD]',
    );
    text = text.replaceAll(
      RegExp(
        r'''(?:file://)?(?:/Users/|/home/|[A-Za-z]:[\\/]Users[\\/])[^"'\r\n]*''',
        caseSensitive: false,
      ),
      '[LOCAL_PATH]',
    );
    final home = _home;
    if (home != null && home.length > 1) {
      for (final variant in {home, home.replaceAll('\\', '/')}) {
        text = text.replaceAll(
          RegExp('${RegExp.escape(variant)}[^"\x27\r\n]*'),
          '[LOCAL_PATH]',
        );
      }
    }
    return _limitUtf8(text, maxBytes);
  }
}

String _limitUtf8(String value, int limit) {
  if (limit <= 0) return '';
  final bytes = utf8.encode(value);
  if (bytes.length <= limit) return value;
  const suffix = '…[truncated]';
  if (limit < utf8.encode(suffix).length) return '.' * limit;
  final budget = max(0, limit - utf8.encode(suffix).length);
  var end = min(bytes.length, budget);
  while (end > 0 && (bytes[end] & 0xc0) == 0x80) {
    end--;
  }
  return '${utf8.decode(bytes.sublist(0, end))}$suffix';
}

/// Bounded, local-only JSONL diagnostics. There is deliberately no networking
/// here. Logging is best effort; failed storage never replaces the original
/// application failure with another exception.
class DiagnosticsLog {
  static final shared = DiagnosticsLog();
  final int maxFileBytes;
  final int maxFiles;
  final int maxEntryBytes;
  final int maxPendingEntries;
  final Duration deduplicationWindow;
  final DateTime Function() _now;
  final DiagnosticRedactor redactor;
  final List<Map<String, Object?>> _recent = [];
  final List<Map<String, Object?>> _beforeInit = [];
  final Map<String, DateTime> _duplicates = {};
  late final String _session;
  Directory? _directory;
  String _version = 'unknown';
  Future<void> _pending = Future.value();
  int _sequence = 0;
  int _queued = 0;
  int _dropped = 0;
  int _writeFailures = 0;
  int _suppressed = 0;
  bool _ready = false;
  String? _lastStorageError;

  DiagnosticsLog({
    this.maxFileBytes = 256 * 1024,
    this.maxFiles = 3,
    this.maxEntryBytes = 12 * 1024,
    this.maxPendingEntries = 128,
    this.deduplicationWindow = const Duration(seconds: 30),
    DateTime Function()? now,
    String? homeDirectory,
  }) : assert(maxFiles >= 1 && maxFiles <= 8),
       assert(maxFileBytes >= 1024 && maxFileBytes <= 8 * 1024 * 1024),
       assert(maxEntryBytes >= 512 && maxEntryBytes <= maxFileBytes),
       assert(maxPendingEntries >= 1 && maxPendingEntries <= 1024),
       _now = now ?? DateTime.now,
       redactor = DiagnosticRedactor(homeDirectory: homeDirectory) {
    _session =
        '${_now().toUtc().microsecondsSinceEpoch.toRadixString(36)}-'
        '${Random().nextInt(1 << 30).toRadixString(36)}';
  }

  bool get available => _ready;
  String? get directoryPath => _directory?.path;
  String? get lastStorageError => _lastStorageError;
  int get droppedEntries => _dropped;
  int get writeFailures => _writeFailures;
  int get suppressedEntries => _suppressed;

  void registerSecrets(Iterable<String> values) =>
      redactor.registerSecrets(values);

  /// Set before platform storage discovery so startup failures have a version.
  void setVersion(String version) {
    _version = _safeName(version, fallback: 'unknown', limit: 64);
    for (final event in _beforeInit) {
      event['appVersion'] = _version;
    }
  }

  Future<void> initialize(String root, {required String version}) async {
    await flush();
    setVersion(version);
    _ready = false;
    _directory = Directory(path.join(root, 'diagnostics'));
    try {
      final type = await FileSystemEntity.type(
        _directory!.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw const FileSystemException('诊断日志目录异常');
      }
      await _directory!.create(recursive: true);
      for (var index = 0; index < maxFiles; index++) {
        final file = _file(index);
        if (await _regular(file) && await file.length() > maxFileBytes) {
          await file.delete();
        }
      }
      _ready = true;
      _lastStorageError = null;
      final buffered = List<Map<String, Object?>>.of(_beforeInit);
      _beforeInit.clear();
      for (final event in buffered) {
        event['appVersion'] = _version;
        _enqueue(event);
      }
    } catch (error) {
      _storageFailed(error);
    }
  }

  void record(
    String operation, {
    Object? error,
    StackTrace? stackTrace,
    DiagnosticLevel level = DiagnosticLevel.error,
    Map<String, Object?> context = const {},
  }) {
    try {
      final event = <String, Object?>{
        'eventId': '$_session-${++_sequence}',
        'timestamp': _now().toUtc().toIso8601String(),
        'appVersion': _version,
        'level': level.name,
        'operation': _safeName(operation, fallback: 'diagnostics.unspecified'),
        if (error != null)
          'errorType': redactor.redact(
            error.runtimeType.toString(),
            maxBytes: 128,
          ),
        if (error != null)
          'error': redactor.redact(
            _errorMessage(error),
            maxBytes: min(2048, maxEntryBytes ~/ 3),
          ),
        if (stackTrace != null)
          'stackTrace': redactor.redact(
            stackTrace.toString(),
            maxBytes: min(6144, maxEntryBytes ~/ 2),
          ),
        if (context.isNotEmpty) 'context': _safeContext(context),
      };
      if (level.index >= DiagnosticLevel.warning.index &&
          deduplicationWindow > Duration.zero) {
        final signature = jsonEncode({
          for (final entry in event.entries)
            if (!{'eventId', 'timestamp', 'appVersion'}.contains(entry.key))
              entry.key: entry.value,
        });
        final now = _now().toUtc();
        final previous = _duplicates[signature];
        if (previous != null &&
            now.difference(previous) >= Duration.zero &&
            now.difference(previous) < deduplicationWindow) {
          _suppressed++;
          return;
        }
        _duplicates.remove(signature);
        _duplicates[signature] = now;
        if (_duplicates.length > 64) _duplicates.remove(_duplicates.keys.first);
      }
      _recent.add(event);
      if (_recent.length > maxPendingEntries) _recent.removeAt(0);
      if (_ready) {
        _enqueue(event);
      } else {
        if (_beforeInit.length >= maxPendingEntries) {
          _beforeInit.removeAt(0);
          _dropped++;
        }
        _beforeInit.add(event);
      }
    } catch (_) {
      // Even an exception's own toString() can fail.
      _dropped++;
    }
  }

  void _enqueue(Map<String, Object?> event) {
    if (_queued >= maxPendingEntries) {
      _dropped++;
      return;
    }
    _queued++;
    _pending = _pending.then((_) async {
      try {
        if (_ready) await _write(event);
      } catch (error) {
        _storageFailed(error);
      } finally {
        _queued--;
      }
    });
  }

  String _errorMessage(Object error) {
    if (error is FormatException) {
      return 'FormatException: ${error.message}'
          '${error.offset == null ? '' : ' (offset ${error.offset})'}';
    }
    // Keep this module usable by plain Dart helpers, without a Flutter import.
    // PlatformException.toString() expands details, which may be an entire
    // native request or configuration. Only code and message are diagnostic.
    if (error.runtimeType.toString() == 'PlatformException') {
      try {
        final dynamic native = error;
        return 'PlatformException: ${native.code}: ${native.message ?? ''}';
      } catch (_) {
        return 'PlatformException';
      }
    }
    return error.toString();
  }

  Future<void> flush() async {
    try {
      await _pending;
    } catch (_) {
      // The queued operation already records storage failures without recursion.
    }
  }

  void _storageFailed(Object error) {
    _ready = false;
    _writeFailures++;
    try {
      _lastStorageError = redactor.redact(error.toString(), maxBytes: 512);
    } catch (_) {
      _lastStorageError = '诊断日志暂时无法写入';
    }
  }

  File _file(int index) =>
      File(path.join(_directory!.path, 'events-$index.jsonl'));

  Future<bool> _regular(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.file) {
      throw const FileSystemException('诊断日志文件异常');
    }
    return true;
  }

  Future<void> _write(Map<String, Object?> event) async {
    if (await FileSystemEntity.type(_directory!.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('诊断日志目录异常');
    }
    final bytes = utf8.encode('${jsonEncode(_boundedEvent(event))}\n');
    final current = _file(0);
    if (await _regular(current) && await current.length() > maxFileBytes) {
      await current.delete();
    }
    if (await _regular(current) &&
        await current.length() + bytes.length > maxFileBytes) {
      for (var index = maxFiles - 1; index >= 1; index--) {
        final target = _file(index);
        if (await _regular(target)) await target.delete();
        final previous = _file(index - 1);
        if (await _regular(previous)) await previous.rename(target.path);
      }
      if (maxFiles == 1 && await _regular(current)) await current.delete();
    }
    await current.writeAsBytes(bytes, mode: FileMode.append, flush: true);
  }

  Map<String, Object?> _boundedEvent(Map<String, Object?> event) {
    final result = <String, Object?>{
      'eventId': _safeName(
        event['eventId'] as String? ?? '',
        fallback: 'unknown',
      ),
      'timestamp': DateTime.tryParse(
        event['timestamp'] as String? ?? '',
      )?.toUtc().toIso8601String(),
      'appVersion': _safeName(
        event['appVersion'] as String? ?? '',
        fallback: 'unknown',
        limit: 64,
      ),
      'level': DiagnosticLevel.values.any((l) => l.name == event['level'])
          ? event['level']
          : DiagnosticLevel.error.name,
      'operation': _safeName(
        event['operation'] as String? ?? '',
        fallback: 'diagnostics.unspecified',
      ),
      if (event['truncated'] == true) 'truncated': true,
      if (event['errorType'] is String)
        'errorType': redactor.redact(
          event['errorType'] as String,
          maxBytes: 128,
        ),
      if (event['error'] is String)
        'error': redactor.redact(
          event['error'] as String,
          maxBytes: min(2048, maxEntryBytes ~/ 3),
        ),
      if (event['stackTrace'] is String)
        'stackTrace': redactor.redact(
          event['stackTrace'] as String,
          maxBytes: min(6144, maxEntryBytes ~/ 2),
        ),
      if (event['context'] is Map<String, Object?>)
        'context': _safeContext(event['context'] as Map<String, Object?>),
    };
    while (utf8.encode(jsonEncode(result)).length + 1 > maxEntryBytes) {
      result['truncated'] = true;
      final stack = result['stackTrace'];
      final error = result['error'];
      if (stack is String && utf8.encode(stack).length > 32) {
        result['stackTrace'] = _limitUtf8(
          stack,
          utf8.encode(stack).length ~/ 2,
        );
      } else if (error is String && utf8.encode(error).length > 32) {
        result['error'] = _limitUtf8(error, utf8.encode(error).length ~/ 2);
      } else if (result.containsKey('context')) {
        result.remove('context');
      } else if (result.containsKey('stackTrace')) {
        result.remove('stackTrace');
      } else if (result.containsKey('errorType')) {
        result.remove('errorType');
      } else {
        result.remove('error');
        break;
      }
    }
    return result;
  }

  Map<String, Object?> _safeContext(Map<String, Object?> context) {
    const numbers = {
      'statusCode',
      'durationMs',
      'count',
      'profileCount',
      'runningCount',
      'modelCount',
      'attempt',
      'retry',
      'bytes',
    };
    const booleans = {
      'enabled',
      'nativeDesktop',
      'fixedStage',
      'compressionEnabled',
    };
    const names = {
      'platform',
      'backend',
      'method',
      'panel',
      'stage',
      'phase',
      'category',
      'source',
      'result',
      'runtime',
      'architecture',
    };
    return {
      for (final entry in context.entries)
        if (numbers.contains(entry.key) &&
            entry.value is num &&
            (entry.value as num).isFinite)
          entry.key: entry.value
        else if (booleans.contains(entry.key) && entry.value is bool)
          entry.key: entry.value
        else if (names.contains(entry.key) &&
            entry.value is String &&
            RegExp(r'^[A-Za-z0-9_.-]{1,120}$').hasMatch(entry.value as String))
          entry.key: redactor.redact(entry.value as String, maxBytes: 120),
    };
  }

  /// Returns a shareable JSON file. Only this log's fixed filenames are read;
  /// configurations, API key stores, conversations and environment variables
  /// are never traversed or included.
  Future<Uint8List> exportBundle({
    Map<String, Object?> context = const {},
  }) async {
    await flush();
    final events = <String, Map<String, Object?>>{};
    var skipped = 0;
    var safeDirectory = false;
    if (_directory != null) {
      try {
        safeDirectory =
            await FileSystemEntity.type(_directory!.path, followLinks: false) ==
            FileSystemEntityType.directory;
      } catch (_) {
        // A failed initialization still permits an in-memory export.
      }
    }
    if (safeDirectory) {
      for (var index = maxFiles - 1; index >= 0; index--) {
        try {
          final file = _file(index);
          if (!await _regular(file)) continue;
          if (await file.length() > maxFileBytes) {
            skipped++;
            continue;
          }
          for (final line in await file.readAsLines()) {
            try {
              if (utf8.encode(line).length >= maxEntryBytes) {
                skipped++;
                continue;
              }
              final event = _boundedEvent(
                (jsonDecode(line) as Map).cast<String, Object?>(),
              );
              events[event['eventId'] as String] = event;
            } catch (_) {
              skipped++;
            }
          }
        } catch (_) {
          skipped++;
        }
      }
    }
    for (final raw in _recent) {
      final event = _boundedEvent(raw);
      events[event['eventId'] as String] = event;
    }
    final bundle = {
      'format': 'muxwing-diagnostics',
      'schema': 1,
      'generatedAt': _now().toUtc().toIso8601String(),
      'appVersion': _version,
      'environment': {
        'platform': Platform.operatingSystem,
        'osVersion': redactor.redact(
          Platform.operatingSystemVersion,
          maxBytes: 256,
        ),
        'dartVersion': Platform.version.split(' ').first,
        'processors': Platform.numberOfProcessors,
      },
      'privacy': {
        'localOnly': true,
        'automaticUpload': false,
        'excludes': [
          'API keys',
          'chat content',
          'configuration files',
          'environment variables',
        ],
      },
      'storage': {
        'persistent': available,
        'maxFiles': maxFiles,
        'maxFileBytes': maxFileBytes,
        'droppedEntries': _dropped,
        'writeFailures': _writeFailures,
        'suppressedEntries': _suppressed,
        'skippedLogLines': skipped,
      },
      'context': _safeContext(context),
      'events': events.values.toList(),
    };
    return Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(bundle)),
    );
  }
}

String _safeName(String name, {required String fallback, int limit = 96}) =>
    name.isNotEmpty &&
        name.length <= limit &&
        RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(name)
    ? name
    : fallback;
