import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as path;
import 'history.dart' show checkPath;
import 'model.dart';
import 'windows.dart' show atomic;

class UsageTotal {
  int input = 0, cached = 0, output = 0, requests = 0;
  int get tokens => input + output;
  void add(UsageTotal other) {
    input += other.input;
    cached += other.cached;
    output += other.output;
    requests += other.requests;
  }

  static UsageTotal? parse(Map usage) {
    final i = usage['input_tokens'],
        o = usage['output_tokens'],
        c = usage['cached_input_tokens'] ?? 0;
    if (i is! int ||
        o is! int ||
        c is! int ||
        i < 0 ||
        o < 0 ||
        c < 0 ||
        i + o == 0) {
      return null;
    }
    return UsageTotal()
      ..input = i
      ..cached = c.clamp(0, i)
      ..output = o
      ..requests = 1;
  }
}

class Rates {
  final double input, cached, output;
  const Rates(this.input, this.cached, this.output);
  double cost(UsageTotal t) =>
      ((t.input - t.cached) * input + t.cached * cached + t.output * output) /
      1000000;
  List<double> toJson() => [input, cached, output];
}

typedef UsageKey = ({String window, String model});

class Pricing {
  final Map<String, Rates> rates = {};
  double budget = 0;
  static String id(UsageKey k) => jsonEncode([k.window, k.model]);
  static File file(String root) => File(path.join(root, 'usage-prices.json'));
  static Pricing load(String root) {
    final p = Pricing(), f = file(root);
    checkPath(f.path);
    if (!f.existsSync()) return p;
    final data = jsonDecode(f.readAsStringSync());
    p.budget = (data['budget'] as num).toDouble();
    for (final e in (data['rates'] as Map).entries) {
      final row = List<num>.from(e.value);
      p.rates[e.key] = Rates(
        row[0].toDouble(),
        row[1].toDouble(),
        row[2].toDouble(),
      );
    }
    return p;
  }

  void save(String root) {
    final f = file(root);
    checkPath(f.path);
    atomic(f, {'budget': budget, 'rates': rates});
  }
}

const ambiguousWindow = 'ambiguous';

class _UsageEntry {
  String window;
  final String model;
  final DateTime day;
  final UsageTotal usage;
  final bool legacy;
  _UsageEntry(this.window, this.model, this.day, this.usage, this.legacy);
}

// Old sessions emit cumulative token_count events. Track their baseline even
// outside the selected period, and across a copied prefix of an imported chat.
class _SessionReader {
  final String window;
  final DateTime earliest, now;
  final Map<String, _UsageEntry> entries;
  final UsageReport report;
  String thread, model = '未知模型';
  UsageTotal? previous;
  bool hasResponse = false;
  _SessionReader(
    this.window,
    this.thread,
    this.earliest,
    this.now,
    this.entries,
    this.report,
  );

  void parse(String line) {
    if (!line.contains('"token_usage_record"') &&
        !line.contains('"token_count"') &&
        !line.contains('"session_meta"') &&
        !line.contains('"turn_context"')) {
      return;
    }
    if (line.length > 65536) {
      if (line.contains('"token_usage_record"') ||
          line.contains('"token_count"')) {
        report.skipped++;
      }
      return;
    }
    final row = jsonDecode(line) as Map;
    final body = row['payload'] as Map;
    final type = row['type'];
    if (type == 'session_meta') {
      thread = body['id'] as String? ?? thread;
      return;
    }
    if (type == 'turn_context') {
      model = body['model'] as String? ?? model;
      return;
    }
    final legacy = type == 'event_msg' && body['type'] == 'token_count';
    if (!legacy && type != 'token_usage_record') return;
    final copied = row['muxwing_imported'] == true;
    final date = DateTime.parse(row['timestamp']).toLocal();
    final current = !copied && !date.isBefore(earliest) && !date.isAfter(now);
    final id = body['thread_id'] as String? ?? thread;
    final String key;
    final UsageTotal count;
    if (legacy) {
      final info = body['info'] as Map?;
      if (info == null) return; // A rate-limit-only event.
      final total = info['total_token_usage'] as Map?;
      final last = info['last_token_usage'] as Map?;
      final cumulative = total == null ? null : UsageTotal.parse(total);
      final prior = previous;
      if (cumulative != null) previous = cumulative;
      // A modern response is normally followed by a cumulative event and
      // further identical rate limit notifications. Only bill the response.
      final covered = hasResponse;
      hasResponse = false;
      if (!current || covered) return;
      if (cumulative != null &&
          prior != null &&
          cumulative.input >= prior.input &&
          cumulative.output >= prior.output) {
        final input = cumulative.input - prior.input;
        final output = cumulative.output - prior.output;
        if (input == 0 && output == 0) return;
        count = UsageTotal()
          ..input = input
          ..output = output
          ..cached = (cumulative.cached - prior.cached).clamp(0, input)
          ..requests = 1;
      } else {
        final delta =
            (last == null ? null : UsageTotal.parse(last)) ?? cumulative;
        if (delta == null) {
          if (total != null || last != null) report.skipped++;
          return;
        }
        count = delta;
      }
      key = jsonEncode([
        'legacy',
        id,
        date.microsecondsSinceEpoch,
        cumulative?.input ?? count.input,
        cumulative?.output ?? count.output,
      ]);
    } else {
      if (copied || date.isAfter(now)) return;
      final response = body['response_id'];
      final value = UsageTotal.parse(body['usage']);
      if (response is! String || response.isEmpty || value == null) {
        report.skipped++;
        return;
      }
      hasResponse = true;
      if (!current) return;
      count = value;
      key = jsonEncode([id, response]);
    }
    final existing = entries[key];
    if (existing != null) {
      // Copies made before import markers existed have no reliable origin.
      if (existing.window != window) existing.window = ambiguousWindow;
      return;
    }
    entries[key] = _UsageEntry(
      window,
      body['model'] as String? ?? model,
      DateTime(date.year, date.month, date.day),
      count,
      legacy,
    );
  }
}

class UsageReport {
  final days = <DateTime, Map<UsageKey, UsageTotal>>{};
  int skipped = 0, legacyRecords = 0;
  Map<UsageKey, UsageTotal> since(DateTime start) {
    final result = <UsageKey, UsageTotal>{};
    for (final day in days.entries.where((e) => !e.key.isBefore(start))) {
      for (final row in day.value.entries) {
        result.putIfAbsent(row.key, UsageTotal.new).add(row.value);
      }
    }
    return result;
  }

  // Aggregate locally on demand. Never save messages, paths or response IDs.
  static Future<UsageReport> scan(
    String root,
    List<String> ids,
    DateTime now,
  ) => Isolate.run(() => _read(root, ids, now));
  static Future<UsageReport> _read(
    String root,
    List<String> ids,
    DateTime now,
  ) async {
    final report = UsageReport();
    final month = DateTime(now.year, now.month);
    final week = DateTime(now.year, now.month, now.day - 6);
    final earliest = month.isBefore(week) ? month : week;
    final marker = File(path.join(root, 'original-window.json'));
    String? legacy;
    if (Platform.isMacOS && marker.existsSync()) {
      checkPath(marker.path);
      legacy = jsonDecode(marker.readAsStringSync()) as String;
    }
    final entries = <String, _UsageEntry>{};
    for (final id in [...ids, sharedWindow]) {
      if (id != sharedWindow && !uuidPattern.hasMatch(id)) continue;
      final home = path.join(
        id == sharedWindow
            ? path.join(root, 'MuxWingShared')
            : id == legacy
            ? root
            : path.join(root, 'Windows', id),
        'CodexHome',
      );
      for (final sub in ['sessions', 'archived_sessions']) {
        final dir = Directory(path.join(home, sub));
        try {
          checkPath(dir.path);
          if (!dir.existsSync()) continue;
          await for (final f in dir.list(recursive: true, followLinks: false)) {
            if (f is! File || !path.basename(f.path).startsWith('rollout-')) {
              continue;
            }
            if (!f.path.endsWith('.jsonl')) {
              if (f.path.endsWith('.zst')) report.skipped++;
              continue;
            }
            try {
              checkPath(f.path);
              if ((await f.lastModified()).isBefore(earliest)) continue;
              final reader = _SessionReader(
                id,
                path.basename(f.path),
                earliest,
                now,
                entries,
                report,
              );
              await for (final line
                  in f
                      .openRead()
                      .transform(utf8.decoder)
                      .transform(const LineSplitter())) {
                try {
                  reader.parse(line);
                } catch (_) {
                  report.skipped++;
                }
              }
            } catch (_) {
              report.skipped++;
            }
          }
        } catch (_) {
          report.skipped++;
        }
      }
    }
    for (final entry in entries.values) {
      if (entry.legacy) report.legacyRecords++;
      final rows = report.days.putIfAbsent(entry.day, () => {});
      rows
          .putIfAbsent((
            window: entry.window,
            model: entry.model,
          ), UsageTotal.new)
          .add(entry.usage);
    }
    return report;
  }
}
