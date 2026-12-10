import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import 'folder_store.dart';
import 'garmin_client.dart';
import 'series_processor.dart';
import 'settings_store.dart';
import 'workout_loader.dart';
import 'workout_naming.dart';

/// Running totals of an import.
class ImportStats {
  int seen = 0, saved = 0, duplicate = 0, otherSport = 0, failed = 0;
  int total = 0; // Connect: activities in the account (when known)
  double progress = 0; // 0..1
  String? error;
  bool done = false;
}

/// What one file turned out to be.
class _Info {
  final String path;
  final String? name; // file name for the folder; null = skip
  final String? stamp;
  final String cat;
  final bool bad;
  const _Info(this.path, {this.name, this.stamp, this.cat = 'other', this.bad = false});
}

/// Runs in a background isolate: parses the files, works out sport, start
/// stamp and folder name; skips duplicates and other sports.
List<_Info> _inspect(List<(String, String?)> files, Map<String, dynamic> zonesJson, String lang,
    Set<String> cats, Set<String> known, String ext) {
  Lang.code.value = lang;
  final mine = HrZones.fromJson(zonesJson);
  final out = <_Info>[];
  for (final (path, title) in files) {
    try {
      final bytes = File(path).readAsBytesSync();
      var d = WorkoutLoader.fromBytes(bytes, p.basename(path));
      if (d.points.length < 10) {
        out.add(_Info(path, bad: true));
        continue;
      }
      final cat = WorkoutNaming.categoryOf(d.sport);
      final stamp = WorkoutNaming.stamp(d.startTime ?? WorkoutNaming.firstTime(d));
      if (cats.isNotEmpty && !cats.contains(cat)) {
        out.add(_Info(path, cat: cat, stamp: stamp));
        continue;
      }
      if (stamp != null && known.contains(stamp)) {
        out.add(_Info(path, cat: cat, stamp: stamp)); // already in the folder
        continue;
      }
      if (title != null && title.trim().isNotEmpty && (d.name ?? '').isEmpty) {
        d = d.withName(title.trim());
      }
      final s = SeriesProcessor.process(d);
      final name = WorkoutNaming.folderName('x$ext', d, s, WorkoutNaming.zonesFor(d, mine), const {});
      out.add(_Info(path, name: name, stamp: stamp, cat: cat));
    } catch (_) {
      out.add(_Info(path, bad: true));
    }
  }
  return out;
}

/// Top-level so the closure sent to the isolate carries nothing else.
Future<List<_Info>> _inspectBg(List<(String, String?)> files, Map<String, dynamic> zones, String lang,
    Set<String> cats, Set<String> known, String ext) async {
  try {
    return await Isolate.run(() => _inspect(files, zones, lang, cats, known, ext));
  } catch (_) {
    return _inspect(files, zones, lang, cats, known, ext);
  }
}

/// Imports a Garmin data-export ZIP, or every activity of a Garmin Connect
/// account, into the workouts folder under the usual readable names.
/// A workout whose start (to the minute) is already in the folder is skipped.
class ArchiveImport {
  static const _zip = MethodChannel('runkee/zip');

  final Set<String> cats; // run, bike, hike, walk, swim, other; empty = all
  final void Function(ImportStats) onProgress;
  final stats = ImportStats();
  bool _cancel = false;
  late Set<String> _known;
  late Map<String, dynamic> _zones;

  ArchiveImport({required this.cats, required this.onProgress});

  void cancel() => _cancel = true;

  static Future<String?> pickZip() => _zip.invokeMethod<String>('pick');

  static Future<void> keepScreenOn(bool on) async {
    try {
      await _zip.invokeMethod('keepOn', {'on': on});
    } catch (_) {}
  }

  static final _stampRe = RegExp(r'^\d{4}-\d\d-\d\d \d\d-\d\d');

  Future<void> _prepare() async {
    _known = {
      for (final f in await FolderStore.list(all: true))
        if (_stampRe.firstMatch(f.name) case final m?) m.group(0)!,
    };
    _zones = (await SettingsStore.loadZones()).toJson();
  }

  /// Inspects a batch in the background and saves what is new.
  /// [filter]: sort out other sports here (the ZIP); Connect sorts by its own
  /// activity type before downloading.
  Future<void> _take(List<(String, String?)> files, String ext, {bool filter = true}) async {
    if (files.isEmpty) return;
    final cs = filter ? Set<String>.from(cats) : <String>{};
    final infos = await _inspectBg(files, _zones, Lang.code.value, cs, Set<String>.from(_known), ext);
    for (final i in infos) {
      stats.seen++;
      if (i.bad) {
        stats.failed++;
      } else if (cs.isNotEmpty && !cs.contains(i.cat)) {
        stats.otherSport++;
      } else if (i.name == null || (i.stamp != null && _known.contains(i.stamp))) {
        stats.duplicate++;
      } else if (await FolderStore.save(i.path, i.name!)) {
        stats.saved++;
        if (i.stamp != null) _known.add(i.stamp!);
      } else {
        stats.duplicate++; // a file of that name is already there
      }
      try {
        await File(i.path).delete();
      } catch (_) {}
    }
    onProgress(stats);
  }

  /// Garmin "Export your data" ZIP: FIT files are inside nested ZIPs
  /// (DI_CONNECT/DI-Connect-Uploaded-Files/...). Read as a stream, nothing
  /// is unpacked to storage as a whole.
  Future<void> fromZip(String uri) async {
    await keepScreenOn(true);
    try {
      await _prepare();
      final info = Map<String, dynamic>.from(await _zip.invokeMethod('open', {'uri': uri}) as Map);
      final size = (info['size'] as num?)?.toDouble() ?? -1;
      while (!_cancel) {
        final r = Map<String, dynamic>.from(await _zip.invokeMethod('next', {'max': 12}) as Map);
        final files = [for (final f in (r['files'] as List)) (f as String, null as String?)];
        if (size > 0) stats.progress = ((r['read'] as num).toDouble() / size).clamp(0.0, 1.0);
        await _take(files, '.fit');
        if (r['done'] == true) break;
      }
      if (!_cancel) stats.progress = 1;
    } catch (e) {
      stats.error = '$e';
    } finally {
      try {
        await _zip.invokeMethod('close');
      } catch (_) {}
      await keepScreenOn(false);
      stats.done = true;
      onProgress(stats);
    }
  }

  /// Every activity of the signed-in Garmin Connect account, newest first,
  /// one at a time with a pause so Garmin does not block the account.
  Future<void> fromConnect(GarminClient gc) async {
    await keepScreenOn(true);
    try {
      await _prepare();
      final dir = (await getTemporaryDirectory()).path;
      var start = 0;
      while (!_cancel) {
        final page = await _retry(() => gc.activities(start: start, limit: 100));
        if (page.isEmpty) break;
        start += page.length;
        stats.total = start + (page.length == 100 ? 1 : 0);
        for (final a in page) {
          if (_cancel) break;
          final st = WorkoutNaming.stamp(a.start);
          if (cats.isNotEmpty && !cats.contains(a.category)) {
            stats.seen++;
            stats.otherSport++;
          } else if (st != null && _known.contains(st)) {
            stats.seen++;
            stats.duplicate++;
          } else {
            try {
              final path = await _retry(() => gc.download(a, dir));
              await _take([(path, a.name)], '.zip', filter: false);
            } on GarminException {
              rethrow;
            } catch (_) {
              stats.seen++;
              stats.failed++;
            }
            await Future.delayed(const Duration(milliseconds: 1200));
          }
          onProgress(stats);
        }
        if (page.length < 100) break;
      }
    } catch (e) {
      stats.error = '$e';
    } finally {
      await keepScreenOn(false);
      stats.done = true;
      onProgress(stats);
    }
  }

  /// Garmin answers 429 when asked too often: wait a minute, up to 3 times.
  Future<T> _retry<T>(Future<T> Function() f) async {
    for (var k = 0;; k++) {
      try {
        return await f();
      } on GarminException catch (e) {
        if (!e.message.contains('429') || k >= 3 || _cancel) rethrow;
        stats.error = tr('Garmin просит подождать, продолжу через минуту…', 'Garmin asks to wait, going on in a minute…');
        onProgress(stats);
        for (var s = 0; s < 60 && !_cancel; s++) {
          await Future.delayed(const Duration(seconds: 1));
        }
        stats.error = null;
      }
    }
  }
}
