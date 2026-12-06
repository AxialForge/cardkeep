import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// A shared place where devices leave files for each other: a folder in
/// iCloud Drive or Google Drive, CloudKit, or Google Drive through its web API.
///
/// Paths are relative and use `/` (`devices/<id>.json`). Every operation is on
/// one whole file; [write] replaces the file in one go, so a reader never sees
/// half of it. Implementations must not throw for a missing file or folder:
/// [list] gives an empty list, [read] gives null, [delete] does nothing.
abstract interface class SyncFolder {
  /// Names of the files directly in [dir] (not in folders below it).
  Future<List<String>> list(String dir);

  Future<Uint8List?> read(String path);

  Future<void> write(String path, Uint8List bytes);

  Future<void> delete(String path);

  /// Where this folder is, for the Sync screen ("iCloud Drive", a path…).
  String get label;
}

/// Files in memory, for tests.
class MemoryFolder implements SyncFolder {
  final Map<String, Uint8List> files = {};

  @override
  String get label => 'memory';

  @override
  Future<List<String>> list(String dir) async {
    final prefix = dir.isEmpty ? '' : '$dir/';
    return [
      for (final k in files.keys)
        if (k.startsWith(prefix) && !k.substring(prefix.length).contains('/')) k.substring(prefix.length),
    ]..sort();
  }

  @override
  Future<Uint8List?> read(String path) async => files[path];

  @override
  Future<void> write(String path, Uint8List bytes) async => files[path] = Uint8List.fromList(bytes);

  @override
  Future<void> delete(String path) async => files.remove(path);
}

/// A folder on disk: the Google Drive or iCloud Drive folder on Windows (Drive
/// for desktop, iCloud for Windows), or any folder the user picks. The cloud
/// app on the PC moves the files; CardKeep only reads and writes them.
class DirectoryFolder implements SyncFolder {
  final Directory root;
  DirectoryFolder(this.root);

  @override
  String get label => root.path;

  String _abs(String path) => p.joinAll([root.path, ...path.split('/')]);

  @override
  Future<List<String>> list(String dir) async {
    final d = Directory(dir.isEmpty ? root.path : _abs(dir));
    if (!await d.exists()) return [];
    final out = <String>[];
    await for (final e in d.list(followLinks: false)) {
      if (e is! File) continue;
      final name = p.basename(e.path);
      // Half-written files of ours, and the cloud app's own temporary files.
      if (name.startsWith('.') || name.endsWith('.tmp')) continue;
      out.add(name);
    }
    return out..sort();
  }

  @override
  Future<Uint8List?> read(String path) async {
    final f = File(_abs(path));
    try {
      return await f.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final f = File(_abs(path));
    await f.parent.create(recursive: true);
    // Write beside it, then rename: the cloud app never uploads half a file.
    final tmp = File(p.join(f.parent.path, '.${p.basename(f.path)}.${DateTime.now().microsecondsSinceEpoch}.tmp'));
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      await tmp.rename(f.path);
    } on FileSystemException {
      // Windows will not rename over a file another program has open.
      if (await f.exists()) await f.delete();
      await tmp.rename(f.path);
    }
  }

  @override
  Future<void> delete(String path) async {
    final f = File(_abs(path));
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException {
      // Gone already, or the cloud app holds it; the next round tries again.
    }
  }
}
