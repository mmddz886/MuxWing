import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

class Compatibility {
  final String version;
  final bool shared, compact, handoff, speed;
  const Compatibility(
    this.version,
    this.shared,
    this.compact, [
    this.handoff = false,
    this.speed = false,
  ]);
  static const unavailable = Compatibility('版本未知', false, false);
  static (String, int, DateTime, DateTime)? _stamp;
  static Future<Compatibility>? _last;

  static Future<Compatibility> check(String cli) async {
    final stat = await File(cli).stat();
    if (stat.type != FileSystemEntityType.file) return unavailable;
    final stamp = (cli, stat.size, stat.modified, stat.changed);
    if (stamp == _stamp && _last != null) return _last!;
    _stamp = stamp;
    final pending = _last = Isolate.run(() => _probe(cli));
    final result = await pending;
    if (identical(_last, pending) && result == unavailable) _last = null;
    return result;
  }

  // Check the installed CLI's actual schema, not a guessed version range.
  static Compatibility inspect(String version, String Function(String) read) {
    bool has(String file, List<String> fields) {
      try {
        final Map props = jsonDecode(read(file))['properties'];
        return fields.every(props.containsKey);
      } catch (_) {
        return false;
      }
    }

    final shared =
        has('ModelProviderListResponse', ['data', 'defaultProviderId']) &&
        has('ModelListParams', ['modelProvider']) &&
        has('ThreadListParams', ['modelProviders']) &&
        has('ThreadSettingsUpdateParams', ['threadId', 'model']) &&
        has('ThreadSetNameParams', ['threadId', 'name']) &&
        has('ThreadReadParams', ['threadId', 'includeTurns']) &&
        has('ThreadStartParams', [
          'model',
          'modelProvider',
          'allowProviderModelFallback',
        ]) &&
        has('ThreadForkParams', ['deferGoalContinuation']) &&
        [
          'ThreadForkParams',
          'ThreadResumeParams',
        ].every((file) => has(file, ['threadId', 'model', 'modelProvider'])) &&
        has('TurnStartParams', ['threadId', 'model', 'input']);
    var compact = false;
    try {
      final hooks = read('HooksListResponse');
      compact =
          has('ThreadCompactStartParams', ['threadId']) &&
          [
            'sessionStart',
            'postModelRequest',
            'preModelRequest',
            'preToolUse',
            'postCompact',
          ].every((e) => hooks.contains('"$e"'));
    } catch (_) {}
    final handoff =
        shared &&
        has('ThreadStartParams', [
          'ephemeral',
          'isolatedDynamicTools',
          'dynamicTools',
          'environments',
          'baseInstructions',
          'developerInstructions',
        ]);
    final speed = [
      'ThreadStartParams',
      'ThreadResumeParams',
      'ThreadForkParams',
      'ThreadSettingsUpdateParams',
      'TurnStartParams',
    ].every((file) => has(file, ['serviceTier']));
    return Compatibility(version, shared, compact, handoff, speed);
  }

  static Future<Compatibility> _probe(String cli) async {
    final temp = await Directory.systemTemp.createTemp('muxwing-check-');
    Future<String> invoke(List<String> args) async {
      final process = await Process.start(
        cli,
        args,
        workingDirectory: temp.path,
        includeParentEnvironment: false,
        environment: {
          for (final k in ['PATH', 'SystemRoot', 'WINDIR'])
            k: ?Platform.environment[k],
          for (final k in [
            'HOME',
            'USERPROFILE',
            'CODEX_HOME',
            'TEMP',
            'TMP',
            'TMPDIR',
          ])
            k: temp.path,
        },
      );
      final timeout = Timer(
        const Duration(seconds: 12),
        () => process.kill(ProcessSignal.sigkill),
      );
      try {
        final (out, _, code) = await (
          process.stdout.transform(utf8.decoder).join(),
          process.stderr.drain<void>(),
          process.exitCode,
        ).wait;
        if (code != 0) throw const FormatException();
        return out.trim();
      } finally {
        timeout.cancel();
      }
    }

    try {
      final version = await invoke(['--version']);
      await invoke([
        'app-server',
        'generate-json-schema',
        '--experimental',
        '--out',
        'schema',
      ]);
      return inspect(
        version,
        (file) => File('${temp.path}/schema/v2/$file.json').readAsStringSync(),
      );
    } catch (_) {
      return unavailable;
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
