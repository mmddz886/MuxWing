import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;

String shortTokens(int value) {
  const units = ['', 'K', 'M', 'B', 'T'];
  if (value < 1000) return value.toString();
  var scale = 1;
  var index = 0;
  while (index < units.length - 1 && value / scale >= 999.995) {
    scale *= 1000;
    index++;
  }
  final hundredths = ((value % scale) * 100 + scale ~/ 2) ~/ scale;
  final amount = (value ~/ scale + hundredths / 100).toStringAsFixed(2);
  return '${amount.replaceFirst(RegExp(r'\.?0+$'), '')}${units[index]}';
}

/// Only a confirmed restriction can disable mixed mode. A rounded usage
/// percentage, a failed request or another model's bucket cannot do that.
class OfficialQuota {
  final int? tokens, percent;
  final bool blocked, available;
  const OfficialQuota({
    this.tokens,
    this.percent,
    this.blocked = false,
    this.available = false,
  });

  bool get low => !blocked && percent != null && percent! < 10;

  static OfficialQuota? parse(Map usage) {
    final buckets = usage['rateLimitsByLimitId'];
    final snapshot =
        (buckets is Map ? buckets['codex'] : null) ?? usage['rateLimits'];
    final limits =
        snapshot is Map &&
            (snapshot['limitId'] == null || snapshot['limitId'] == 'codex')
        ? snapshot
        : const {};
    final credits = limits['credits'];
    final allowed = usage['ordinaryUsageAllowed'];
    final extra =
        credits is Map &&
        (credits['hasCredits'] == true || credits['unlimited'] == true);
    final available = allowed == true || extra;
    if (!available &&
        (allowed == false ||
            limits['rateLimitReachedType'] != null ||
            limits['spendControlReached'] == true)) {
      return const OfficialQuota(blocked: true);
    }

    // Some sources only supply rolling usage windows. Never convert credits,
    // context size or historical consumption into a token balance.
    final remaining = limits['remainingTokens'];
    final total = limits['totalTokens'];
    final tokens = remaining is int && remaining >= 0 ? remaining : null;
    if (tokens == 0 && !available) return const OfficialQuota(blocked: true);
    int? percent;
    for (final window in [limits['primary'], limits['secondary']]) {
      if (window is! Map) continue;
      final used = window['usedPercent'];
      if (used is int && used >= 0 && used <= 100) {
        final left = 100 - used;
        if (percent == null || left < percent) percent = left;
      }
    }
    if (tokens != null && total is int && total > 0 && tokens <= total) {
      percent = (tokens * 100) ~/ total;
    }
    if (extra && (allowed == false || percent == 0 || tokens == 0)) {
      return const OfficialQuota(available: true);
    }
    if (tokens == null && percent == null && !available) return null;
    return OfficialQuota(
      tokens: tokens,
      percent: percent,
      available: available || (tokens != null && tokens > 0),
    );
  }
}

// Query the shared login, not the independent official window. The bundled
// CLI owns authentication. No model requests, account files or chats are read
// by MuxWing. Only the numeric allowance and availability leave this function.
Future<OfficialQuota?> readSharedQuota(
  String root,
  Future<String> Function() stockCli,
) async {
  final home = path.join(root, 'MuxWingShared', 'CodexHome');
  if (!await File(path.join(home, 'config.toml')).exists()) return null;
  final process = await Process.start(
    await stockCli(),
    ['app-server', '-c', 'model_provider="openai"'],
    workingDirectory: home,
    includeParentEnvironment: false,
    environment: {
      for (final key in [
        'PATH',
        'HOME',
        'USERPROFILE',
        'SystemRoot',
        'WINDIR',
        'APPDATA',
        'LOCALAPPDATA',
        'TEMP',
        'TMP',
        'TMPDIR',
        'HTTPS_PROXY',
        'NO_PROXY',
      ])
        key: ?Platform.environment[key],
      'CODEX_HOME': home,
    },
  );
  final deadline = Timer(
    const Duration(seconds: 8),
    () => process.kill(ProcessSignal.sigkill),
  );
  unawaited(process.stderr.drain<void>());
  unawaited(process.stdin.done.catchError((_) {}));
  try {
    void send(Map message) => process.stdin.writeln(jsonEncode(message));
    send({
      'id': 1,
      'method': 'initialize',
      'params': {
        'clientInfo': {'name': 'muxwing', 'version': '1'},
        'capabilities': {'experimentalApi': true},
      },
    });
    await for (final line
        in process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final packet = jsonDecode(line);
      if (packet is! Map || packet['method'] != null) continue;
      final result = packet['result'];
      if (result is! Map) return null;
      if (packet['id'] == 1) {
        send({'method': 'initialized'});
        send({
          'id': 2,
          'method': 'account/rateLimits/read',
          'params': {'excludeResetCreditDetails': true},
        });
      } else if (packet['id'] == 2) {
        return OfficialQuota.parse(result);
      }
    }
    return null;
  } finally {
    deadline.cancel();
    // Close the request stream so the CLI can shut down its local workers.
    unawaited(process.stdin.close().catchError((_) {}));
    await process.exitCode.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }
}
