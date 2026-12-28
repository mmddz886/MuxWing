import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as path;
import 'model.dart';

/// A null thread means a new chat. A null selection hides the panel.
/// Never substitute a different thread for the one in the foreground.
typedef StripSelection = ({String? thread, int width});
StripSelection? selectedConversation(Database db) {
  final rows = db.select(
    "SELECT scope,key,value FROM settings WHERE key IN ('desktop-last-route-v1','sidebar-width','client-session-checkpoint')",
  );
  final values = <(String, String), dynamic>{};
  for (final row in rows) {
    values[(row['scope'] as String, row['key'] as String)] = jsonDecode(
      row['value'],
    );
  }
  final checkpoint = values[('global', 'client-session-checkpoint')];
  final identity = checkpoint is Map ? checkpoint['identity'] : null;
  final signed = identity is Map ? identity['isAuthenticated'] : null;
  final routes = values.keys.where((k) => k.$2 == 'desktop-last-route-v1');
  final scopes =
      (routes.isEmpty
              ? values.keys.where((k) => k.$2 == 'sidebar-width')
              : routes)
          .map((k) => k.$1)
          .where(
            (scope) =>
                signed == null ||
                signed != (scope == 'electron-owner-atoms:signed-out'),
          )
          .toList();
  if (scopes.length > 1 || (routes.isNotEmpty && scopes.isEmpty)) return null;
  final scope = scopes.firstOrNull;
  final width = values[(scope, 'sidebar-width')] ?? 260;
  if (width is! num || width < 128 || width > 700) return null;
  final panelWidth = width.round() - 28;
  // Codex may not persist a route until it assigns the first local thread.
  if (routes.isEmpty) return (thread: null, width: panelWidth);
  final saved = values[(scope, 'desktop-last-route-v1')];
  final route = saved is Map ? saved['route'] : saved;
  if (route is! String) return null;
  final uri = Uri.tryParse(route);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
  if (const {'', '/', '/new', '/new-chat', '/home'}.contains(uri.path)) {
    return (thread: null, width: panelWidth);
  }
  final id = RegExp(
    r'^/local/([a-zA-Z0-9_-]{1,100})/?$',
  ).firstMatch(uri.path)?[1];
  return id == null ? null : (thread: id, width: panelWidth);
}

typedef StripData = ({
  int width,
  int? count,
  int limit,
  int total,
  String phase,
});
Future<StripData?> readStrip(String home, String run, int limit) async {
  final file = File(path.join(home, '.codex-global-state.sqlite'));
  if (!await file.exists() || await FileSystemEntity.isLink(file.path)) {
    return null;
  }
  final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
  final StripSelection? selected;
  try {
    selected = selectedConversation(db);
  } finally {
    db.dispose();
  }
  if (selected == null) return null;
  Map? row;
  var phase = 'offline';
  final status = File(path.join(home, 'switcher-compact', 'status.json'));
  if (await status.exists() && !await FileSystemEntity.isLink(status.path)) {
    final data = jsonDecode(await status.readAsString());
    if (data['run'] == run &&
        data['ready'] == true &&
        (DateTime.now().millisecondsSinceEpoch - (data['updated'] as int))
                .abs() <
            6000) {
      final threads = data['threads'] as Map;
      limit = data['threshold'];
      if (selected.thread == null || threads.isEmpty) {
        return (
          width: selected.width,
          count: 0,
          limit: limit,
          total: 0,
          phase: selected.thread == null ? 'new' : 'waiting',
        );
      }
      row = threads[selected.thread];
      phase = row?['phase'] ?? 'empty';
    }
  }
  return (
    width: selected.width,
    count: row?['count'] as int?,
    limit: limit,
    total: (row?['compactions'] ?? 0) as int,
    phase: phase,
  );
}

Future<Uint8List> drawStrip(StripData data) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec)..scale(2);
  final w = data.width.toDouble(), h = data.count == null ? 58.0 : 88.0;
  const muted = Color(0xffaab4c0), white = Color(0xffeff2f5);
  final warning =
      data.phase == 'error' ||
      data.phase == 'offline' ||
      (data.count ?? 0) >= data.limit - (data.limit ~/ 9).clamp(1, 10);
  final tint = warning ? const Color(0xfff1b255) : const Color(0xff49d2a4);
  void rect(
    double x,
    double y,
    double width,
    double height,
    double radius,
    Color c,
  ) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, width, height),
        Radius.circular(radius),
      ),
      Paint()..color = c,
    );
  }

  void text(
    String s,
    double x,
    double y,
    double size,
    Color color, {
    bool right = false,
    double? max,
  }) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontFamily: Platform.isWindows
              ? 'Microsoft YaHei UI'
              : '.AppleSystemUIFont',
          fontWeight: color == muted ? FontWeight.w400 : FontWeight.w600,
          fontSize: size,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: max ?? w - x - 12);
    p.paint(canvas, Offset(right ? w - x - p.width : x, y - p.height / 2));
    p.dispose();
  }

  rect(0, 0, w, h, 10, const Color(0xff1b1e23));
  if (data.count == null) {
    text(data.phase == 'offline' ? '自动压缩未接入' : '当前会话暂无轮数记录', 14, 17, 13, white);
    text(
      data.phase == 'offline' ? '请重启此配置或检查 CLI 版本' : '发送消息后自动读取',
      14,
      40,
      11,
      data.phase == 'offline' ? tint : muted,
    );
  } else {
    if (w >= 160) text('当前轮数', 14, 17, 13, muted);
    text('${data.count} / ${data.limit}', 14, 17, 15, white, right: true);
    rect(14, 32, w - 28, 3, 1.5, const Color(0xff373d45));
    rect(
      14,
      32,
      (w - 28) * (data.count! / data.limit).clamp(0, 1),
      3,
      1.5,
      tint,
    );
    if (w >= 160) text('已压缩', 14, 51, 13, muted);
    rect(w - 84, 41, 70, 20, 10, tint.withValues(alpha: .12));
    text('${data.total} 次', 24, 51, 12, tint, right: true, max: 53);
    canvas.drawCircle(const Offset(17, 73), 3, Paint()..color = tint);
    text(
      switch (data.phase) {
        'new' => '新聊天 · 自动压缩已启用',
        'waiting' => '自动压缩已启用 · 等待首次生成',
        'compacting' => '正在压缩…',
        'error' => '压缩异常，请查看会话提示',
        _ => '此配置自动压缩已启用',
      },
      26,
      73,
      11,
      muted,
    );
  }
  final picture = rec.endRecording();
  final image = await picture.toImage(data.width * 2, h.toInt() * 2);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

class CompactStrip {
  Timer? _timer;
  bool _busy = false;
  int _generation = 0;
  (int, StripData)? _last;
  void sync(Map status, List<Profile> profiles) {
    final windows = <int, (String, String, int)>{};
    for (final entry in status.entries) {
      if (entry.key == official) continue;
      final s = entry.value;
      if (s['compactRun'] == null || s['pid'] == null || s['stale'] == true) {
        continue;
      }
      final options = profiles
          .where((p) => p.id == s['active'])
          .firstOrNull
          ?.compact;
      if (options != null && options.overlay) {
        windows[s['pid']] = (s['home'], s['compactRun'], options.threshold);
      }
    }
    _timer?.cancel();
    final version = ++_generation;
    if (windows.isEmpty) {
      hide();
      return;
    }
    Future<void> refresh() async {
      if (_busy) return;
      _busy = true;
      try {
        final pid = await channel.invokeMethod<int>('compactFront', {});
        final target = windows[pid];
        final data = target == null
            ? null
            : await readStrip(target.$1, target.$2, target.$3);
        if (version != _generation) return;
        if (data == null || pid == null) {
          await hide();
          return;
        }
        if (_last == (pid, data)) return;
        final pixels = await drawStrip(data);
        if (version != _generation) return;
        await channel.invokeMethod('compactStrip', {
          'pid': pid,
          'width': data.width,
          'pixels': pixels,
        });
        _last = (pid, data);
      } catch (_) {
        if (version == _generation) await hide();
      } finally {
        _busy = false;
      }
    }

    _timer = Timer.periodic(
      const Duration(milliseconds: 750),
      (_) => refresh(),
    );
    refresh();
  }

  Future<void> hide() async {
    if (_last == null) return;
    _last = null;
    try {
      await channel.invokeMethod('compactStrip', {});
    } catch (_) {}
  }

  void dispose() {
    _generation++;
    _timer?.cancel();
    hide();
  }
}
