import 'dart:io';
import 'package:path/path.dart' as path;

const _current = 'muxwing-compact';
const _legacy = 'switcher-compact';

bool _exists(String name, FileSystemEntityType expected) {
  final type = FileSystemEntity.typeSync(name, followLinks: false);
  if (type == FileSystemEntityType.notFound) return false;
  if (type != expected) throw const FileSystemException('压缩数据路径异常。');
  return true;
}

// Transient status alone must never hide a saved route or counter.
Directory compactDirectory(String home) {
  final current = Directory(path.join(home, _current));
  final legacy = Directory(path.join(home, _legacy));
  final hasCurrent = _exists(current.path, FileSystemEntityType.directory);
  if (!_exists(legacy.path, FileSystemEntityType.directory)) return current;
  if (!hasCurrent) return legacy;
  bool populated(Directory dir) => dir
      .listSync(followLinks: false)
      .any(
        (item) =>
            item is File &&
            item.path.endsWith('.json') &&
            path.basename(item.path) != 'status.json',
      );
  return populated(current) || !populated(legacy) ? current : legacy;
}

// When both directories have conversations, keep each existing file in
// place. A present but invalid newer file must not resurrect an older route.
File compactFile(Directory root, String name) {
  final file = File(path.join(root.path, name));
  if (_exists(file.path, FileSystemEntityType.file) ||
      path.basename(root.path) != _current) {
    return file;
  }
  final legacy = path.join(root.parent.path, _legacy);
  if (_exists(legacy, FileSystemEntityType.directory)) {
    final old = File(path.join(legacy, name));
    if (_exists(old.path, FileSystemEntityType.file)) return old;
  }
  return file;
}

// The run comes from a launch record. Never interpret it as a relative path.
Directory statusDirectory(Directory root, String run, {bool create = false}) {
  if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(run)) {
    throw const FormatException('无效的运行编号');
  }
  final parent = Directory(path.join(root.path, 'status'));
  final dir = Directory(path.join(parent.path, run));
  for (final d in [parent, dir]) {
    if (!_exists(d.path, FileSystemEntityType.directory) && create) {
      d.createSync();
    }
  }
  return dir;
}
