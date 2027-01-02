import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'faults.dart';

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
  static const exts = ['.fit', '.gpx', '.tcx', '.csv', '.zip', '.gz'];

  static String? uri;
  static String? name;

  /// Runkee folder: holds "Tracks" (workouts, = [uri]) and "Settings" (settings
  /// backup); both are created when missing. Older builds named them files/keys.
  static String? rootUri, rootName, keysUri;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    uri = p.getString('folder_uri');
    name = p.getString('folder_name');
    rootUri = p.getString('root_uri');
    rootName = p.getString('root_name');
    keysUri = p.getString('keys_uri');
    if (rootUri != null && (uri?.endsWith('#sub=files') == true || keysUri?.endsWith('#sub=keys') == true)) {
      try {
        await _makeSubs(rootUri!, p);
      } catch (_) {}
    }
  }

  static const tracksDir = 'Tracks', settingsDir = 'Settings', guestsDir = 'Guests';

  /// Workouts of other people: a folder beside Tracks (inside a workouts folder chosen on its
  /// own). Nothing is worked out from them. Made when the first one comes.
  static String? get guestsUri {
    final u = rootUri ?? uri;
    return u == null ? null : '${u.split('#sub=').first}#sub=$guestsDir';
  }

  /// The guests' workouts, newest first; empty when there is no such folder (it is not made).
  static Future<List<FolderFile>> guests() async =>
      guestsUri == null ? <FolderFile>[] : await list(dir: guestsUri, make: false);

  /// Makes (or renames old files/keys into) Tracks and Settings and stores them.
  static Future<bool> _makeSubs(String u, SharedPreferences p) async {
    final files = await _ch.invokeMethod<String>('subdir', {'tree': u, 'name': tracksDir, 'old': 'files'});
    final keys = await _ch.invokeMethod<String>('subdir', {'tree': u, 'name': settingsDir, 'old': 'keys'});
    if (files == null || keys == null) return false;
    keysUri = keys;
    uri = files;
    name = '${rootName ?? u}/$tracksDir';
    await p.setString('keys_uri', keys);
    await p.setString('folder_uri', files);
    await p.setString('folder_name', name!);
    return true;
  }

  /// The folder just picked was not taken: it is one of those Runkee makes itself. As the
  /// Runkee folder it would get an empty Tracks of its own, and the workouts would seem gone.
  static String? refused;

  static bool _inner(String? name, List<String> own) {
    refused = own.any((o) => o.toLowerCase() == name?.toLowerCase()) ? name : null;
    return refused != null;
  }

  /// Picks the Runkee folder and makes Tracks/ and Settings/ inside it.
  static Future<bool> pickRoot() async {
    refused = null;
    final u = await _ch.invokeMethod<String>('pick');
    if (u == null) return false;
    String? n;
    try {
      n = await _ch.invokeMethod<String>('name', {'uri': u});
    } catch (_) {}
    if (_inner(n, const [tracksDir, settingsDir, guestsDir])) return false;
    final p = await SharedPreferences.getInstance();
    final old = rootName;
    rootName = n ?? u;
    if (!await _makeSubs(u, p)) {
      rootName = old;
      return false;
    }
    rootUri = u;
    await p.setString('root_uri', u);
    await p.setString('root_name', rootName!);
    return true;
  }

  static Future<void> _dropRoot(SharedPreferences p) async {
    rootUri = rootName = keysUri = null;
    await p.remove('root_uri');
    await p.remove('root_name');
    await p.remove('keys_uri');
  }

  /// Opens the system folder picker. Returns false if cancelled.
  static Future<bool> pick() async {
    refused = null;
    final u = await _ch.invokeMethod<String>('pick');
    if (u == null) return false;
    String? n;
    try {
      n = await _ch.invokeMethod<String>('name', {'uri': u});
    } catch (_) {}
    if (_inner(n, const [settingsDir, guestsDir])) return false;
    uri = u;
    name = n ?? u;
    final p = await SharedPreferences.getInstance();
    await _dropRoot(p); // a workouts folder of its own replaces the Runkee folder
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
    await _dropRoot(p);
  }

  /// Folder for the settings backup: keys/ of the Runkee folder, else the
  /// workouts folder.
  static String? get backupUri => keysUri ?? uri;
  static String? get backupName => keysUri != null ? '$rootName/$settingsDir' : name;

  /// Workout files in the folder, newest first.
  static Future<List<FolderFile>> list({bool all = false, String? dir, bool make = true}) async {
    final u = dir ?? uri;
    if (u == null) return [];
    final raw = await _ch.invokeMethod<List<dynamic>>('list', {'uri': u, 'make': make}) ?? [];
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
    // newest workout on top: by the date in the name ("2026-12-08 15-36 …"), else by the file's time
    out.sort((a, b) => whenOf(b).compareTo(whenOf(a)));
    return out;
  }

  static final _dateRe = RegExp(r'(\d{4})-(\d{2})-(\d{2})[ _T-](\d{2})[-:.]?(\d{2})');

  static final Map<String, int?> _minutes = {};

  /// Start minute (since epoch) from the date in the file name; null if it has none.
  static int? minuteOf(FolderFile f) => _minutes.putIfAbsent(
      f.name, () => _dateRe.hasMatch(f.name) ? whenOf(f).millisecondsSinceEpoch ~/ 60000 : null);

  /// Workout time from the file name, or the file's own time.
  static DateTime whenOf(FolderFile f) {
    final m = _dateRe.firstMatch(f.name);
    if (m != null) {
      final v = [for (var k = 1; k <= 5; k++) int.parse(m.group(k)!)];
      if (v[1] >= 1 && v[1] <= 12 && v[2] >= 1 && v[2] <= 31 && v[3] < 24 && v[4] < 60) {
        return DateTime(v[0], v[1], v[2], v[3], v[4]);
      }
    }
    return f.modified;
  }

  /// Copies a folder file to the app cache and returns its local path.
  /// Copies a file of the folder to read it. [own]: a copy of one's own, to be deleted afterwards (two
  /// searches may look into the same workout at once).
  static Future<String?> read(FolderFile f, {bool own = false}) =>
      _ch.invokeMethod<String>('read', {'uri': f.uri, 'own': own});

  /// Saves a local file into the folder (skipped if a file of that name exists).
  static Future<bool> save(String localPath, String fileName, {bool overwrite = false, String? dir}) async {
    final u = dir ?? uri;
    if (u == null) return false;
    try {
      final ok = await _ch.invokeMethod<bool>(
          'write', {'tree': u, 'name': fileName, 'path': localPath, 'overwrite': overwrite});
      return ok ?? false;
    } catch (e) {
      Faults.add('save', e);
      return false;
    }
  }

  /// The first bytes of the files (of the workout inside a .zip or .gz): enough to tell the watch.
  static Future<List<Uint8List?>> heads(List<FolderFile> files) async => (await _ch.invokeMethod<List<dynamic>>(
          'heads', {'uris': [for (final f in files) f.uri], 'names': [for (final f in files) f.name]}))!
      .cast<Uint8List?>();

  /// Moves a file into another folder. The old one goes away only when the copy is whole.
  /// Returns its name there (" (2)" when another file had it); null = not moved.
  static Future<String?> move(FolderFile f, String dir) async {
    try {
      return await _ch.invokeMethod<String>('move', {'uri': f.uri, 'name': f.name, 'tree': dir});
    } catch (e) {
      Faults.add('save', e);
      return null;
    }
  }

  /// The name of a file with the same start in its name and the very same size, if there is one.
  static Future<String?> twin(String fileName, int size, {String? dir}) async {
    final m = minuteOf(FolderFile(fileName, '', DateTime(0), size));
    if (m == null || size <= 0) return null;
    try {
      for (final f in await list(dir: dir)) {
        if (f.size == size && minuteOf(f) == m && p.extension(f.name) == p.extension(fileName)) return f.name;
      }
    } catch (e) {
      Faults.add('folder', e);
    }
    return null;
  }

  /// A file of the folder by exact name, if present.
  static Future<FolderFile?> find(String fileName, {String? dir}) async {
    try {
      for (final f in await list(all: true, dir: dir)) {
        if (f.name == fileName) return f;
      }
    } catch (e) {
      Faults.add('folder', e);
    } // the folder did not answer
    return null;
  }
}
