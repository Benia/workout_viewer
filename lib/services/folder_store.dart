import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// A file in the workouts folder.
class FolderFile {
  final String name;
  final String uri;
  final DateTime modified;
  final int size;
  const FolderFile(this.name, this.uri, this.modified, this.size);
}

/// Workouts folder chosen by the user (Android Storage Access Framework).
/// Files opened from Garmin or from other apps are also saved there.
class FolderStore {
  static const _ch = MethodChannel('runkee/folder');
  static const exts = ['.fit', '.gpx', '.csv', '.zip'];

  static String? uri;
  static String? name;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    uri = p.getString('folder_uri');
    name = p.getString('folder_name');
  }

  /// Opens the system folder picker. Returns false if cancelled.
  static Future<bool> pick() async {
    final u = await _ch.invokeMethod<String>('pick');
    if (u == null) return false;
    String? n;
    try {
      n = await _ch.invokeMethod<String>('name', {'uri': u});
    } catch (_) {}
    uri = u;
    name = n ?? u;
    final p = await SharedPreferences.getInstance();
    await p.setString('folder_uri', u);
    await p.setString('folder_name', name!);
    return true;
  }

  static Future<void> clear() async {
    uri = null;
    name = null;
    final p = await SharedPreferences.getInstance();
    await p.remove('folder_uri');
    await p.remove('folder_name');
  }

  /// Workout files in the folder, newest first.
  static Future<List<FolderFile>> list({bool all = false}) async {
    final u = uri;
    if (u == null) return [];
    final raw = await _ch.invokeMethod<List<dynamic>>('list', {'uri': u}) ?? [];
    final out = <FolderFile>[];
    for (final e in raw) {
      final m = Map<String, dynamic>.from(e as Map);
      final n = m['name'] as String? ?? '';
      if (!all && !exts.contains(p.extension(n).toLowerCase())) continue;
      out.add(FolderFile(
        n,
        m['uri'] as String,
        DateTime.fromMillisecondsSinceEpoch((m['modified'] as num?)?.toInt() ?? 0),
        (m['size'] as num?)?.toInt() ?? 0,
      ));
    }
    out.sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  /// Copies a folder file to the app cache and returns its local path.
  static Future<String?> read(FolderFile f) => _ch.invokeMethod<String>('read', {'uri': f.uri});

  /// Saves a local file into the folder (skipped if a file of that name exists).
  static Future<bool> save(String localPath, String fileName, {bool overwrite = false}) async {
    final u = uri;
    if (u == null) return false;
    try {
      final ok = await _ch.invokeMethod<bool>(
          'write', {'tree': u, 'name': fileName, 'path': localPath, 'overwrite': overwrite});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// A file of the folder by exact name, if present.
  static Future<FolderFile?> find(String fileName) async {
    for (final f in await list(all: true)) {
      if (f.name == fileName) return f;
    }
    return null;
  }
}
