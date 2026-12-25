import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import 'fit_parser.dart';
import 'folder_store.dart';
import 'garmin_client.dart';
import 'owners.dart';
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
  bool guests = false; // someone else's archive: into the Guests folder
}

/// What one file turned out to be.
class _Info {
  final String path;
  final String? name; // file name for the folder; null = skip
  final String? stamp;
  final String cat;
  final bool bad;
  final bool skip; // a planned route, not a workout
  final bool defer; // GPX/TCX without a sport: wait for Strava's activities.csv
  final double km;
  final String? device; // the watch
  final DateTime? start;
  const _Info(this.path,
      {this.name,
      this.stamp,
      this.cat = 'other',
      this.bad = false,
      this.skip = false,
      this.defer = false,
      this.km = 0,
      this.device,
      this.start});
}

/// Workouts already in the folder: start minute -> distances, km (0 = not known).
typedef KnownWorkouts = Map<int, List<double>>;

/// Minute of a start stamp "2026-12-08 15-36".
int? stampMinute(String? s) {
  if (s == null || s.length < 16) return null;
  final v = [for (final m in RegExp(r'\d+').allMatches(s.substring(0, 16))) int.parse(m.group(0)!)];
  return v.length < 5 ? null : DateTime(v[0], v[1], v[2], v[3], v[4]).millisecondsSinceEpoch ~/ 60000;
}

void addKnown(KnownWorkouts known, int? minute, double km) {
  if (minute != null) (known[minute] ??= []).add(km);
}

/// Is this workout in the folder already? The same start to the minute always counts. With
/// [loose] (a ZIP) also a start within 2 minutes when the distance is within 5 %: the same
/// run saved by two services (one of them may measure it by the GPS track).
bool isKnown(KnownWorkouts known, int? minute, double km, {bool loose = false}) {
  if (minute == null) return false;
  if (known.containsKey(minute)) return true;
  if (!loose || km <= 0) return false;
  for (final m in [minute - 1, minute + 1, minute - 2, minute + 2]) {
    for (final k in known[m] ?? const <double>[]) {
      if (k > 0 && (k - km).abs() <= 0.05 * (k > km ? k : km)) return true;
    }
  }
  return false;
}

/// Runs in a background isolate: parses the files, works out sport, start
/// stamp and folder name; skips duplicates and other sports.
/// Key of an archive file for Strava's activities.csv: "12345.gpx" from
/// "a17_12345.gpx.gz" (our counter prefix and .gz removed).
String _metaKey(String path) {
  var n = p.basename(path).replaceFirst(RegExp(r'^a\d+_'), '').toLowerCase();
  if (n.endsWith('.gz')) n = n.substring(0, n.length - 3);
  return n;
}

List<_Info> _inspect(List<(String, String?)> files, Map<String, dynamic> zonesJson, String lang,
    Set<String> cats, KnownWorkouts known, String ext,
    {Map<String, List<String>> meta = const {}, bool canDefer = false, bool loose = false}) {
  Lang.code.value = lang;
  final mine = HrZones.fromJson(zonesJson);
  final out = <_Info>[];
  for (final (path, title) in files) {
    try {
      final bytes = File(path).readAsBytesSync();
      var d = WorkoutLoader.fromBytes(bytes, p.basename(path).replaceFirst(RegExp(r'^a\d+_'), ''));
      final stamp = WorkoutNaming.stamp(d.startTime ?? WorkoutNaming.firstTime(d));
      if (stamp == null) {
        out.add(_Info(path, skip: true)); // no times at all: a planned route
        continue;
      }
      if (d.points.length < 10) {
        out.add(_Info(path, bad: true));
        continue;
      }
      final m = meta[_metaKey(path)];
      int? told; // the sport the file does not name itself
      if (m != null) {
        // Strava: type and title from activities.csv
        if (d.sport == null || d.sport == 0) told = WorkoutLoader.sportOf(m[0]);
        d = d.withMeta(
          sport: told,
          name: (d.name ?? '').isEmpty && m[1].trim().isNotEmpty ? m[1].trim() : null,
        );
      } else if (d.sport == null && canDefer) {
        out.add(_Info(path, defer: true));
        continue;
      }
      final cat = WorkoutNaming.categoryOf(d.sport);
      if (cats.isNotEmpty && !cats.contains(cat)) {
        out.add(_Info(path, cat: cat, stamp: stamp));
        continue;
      }
      final km = d.totalDistanceM / 1000;
      if (isKnown(known, stampMinute(stamp), km, loose: loose)) {
        out.add(_Info(path, cat: cat, stamp: stamp, km: km, device: d.device)); // already in the folder
        continue;
      }
      if (title != null && title.trim().isNotEmpty && (d.name ?? '').isEmpty) {
        d = d.withMeta(name: title.trim());
      }
      final s = SeriesProcessor.process(d);
      var e = ext;
      if (e.isEmpty) {
        e = p.extension(_metaKey(path));
        if (e.isEmpty) e = '.fit';
      }
      final name = WorkoutNaming.folderName('x$e', d, s, WorkoutNaming.zonesFor(d, mine), const {});
      final tidy = tidyFile(bytes, e, told);
      if (tidy != null) File(path).writeAsBytesSync(tidy);
      out.add(_Info(path, name: name, stamp: stamp, cat: cat, km: km, device: d.device, start: d.startTime));
    } catch (_) {
      out.add(_Info(path, bad: true));
    }
  }
  return out;
}

/// The file as it goes into the folder: unpacked when it is a .gz, and with the sport written
/// in when only the archive's table knew it ([told], FIT number), so that the Analysis and
/// other apps see it too. Null = nothing to change.
Uint8List? tidyFile(Uint8List bytes, String ext, int? told) {
  var b = bytes;
  var changed = false;
  while (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b) {
    b = Uint8List.fromList(gzip.decode(b));
    changed = true;
  }
  if (told != null && (ext == '.gpx' || ext == '.tcx')) {
    try {
      var s = utf8.decode(b);
      final was = s;
      if (ext == '.gpx') {
        final word = switch (told) { 1 => 'running', 2 => 'cycling', 5 => 'swimming', 11 => 'walking', 17 => 'hiking', _ => null };
        final trk = s.indexOf(RegExp(r'<trk[\s>]'));
        final seg = trk < 0 ? -1 : s.indexOf(RegExp(r'<trkseg[\s>/]'), trk);
        if (word != null && seg > 0) {
          final head = s.substring(trk, seg);
          final type = RegExp(r'<type>[^<]*</type>|<type\s*/>');
          final put = '<type>$word</type>';
          s = type.hasMatch(head)
              ? s.replaceRange(trk, seg, head.replaceFirst(type, put))
              : s.replaceRange(seg, seg, put);
        }
      } else {
        // TCX knows only these two
        final word = switch (told) { 1 => 'Running', 2 => 'Biking', _ => null };
        if (word != null) {
          s = s.replaceFirstMapped(
              RegExp(r'(<Activity\b[^>]*\bSport=")[^"]*(")'), (m) => '${m[1]}$word${m[2]}');
        }
      }
      if (s != was) {
        b = Uint8List.fromList(utf8.encode(s));
        changed = true;
      }
    } catch (_) {} // not UTF-8: left as it is
  }
  return changed ? b : null;
}

/// Top-level so the closure sent to the isolate carries nothing else.
Future<List<_Info>> _inspectBg(List<(String, String?)> files, Map<String, dynamic> zones, String lang,
    Set<String> cats, KnownWorkouts known, String ext, Map<String, List<String>> meta, bool canDefer,
    bool loose) async {
  try {
    return await Isolate.run(
        () => _inspect(files, zones, lang, cats, known, ext, meta: meta, canDefer: canDefer, loose: loose));
  } catch (_) {
    return _inspect(files, zones, lang, cats, known, ext, meta: meta, canDefer: canDefer, loose: loose);
  }
}

/// Strava's activities.csv: file name -> [type, title].
Map<String, List<String>> stravaCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var q = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (q) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          q = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"') {
      q = true;
    } else if (c == ',') {
      row.add(cell.toString());
      cell.clear();
    } else if (c == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else if (c != '\r') {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  if (rows.isEmpty) return {};
  // Strava writes the headings and the kinds in the language of the account, so the columns
  // are found by what is in them: the path of the file, then the kind; the name stands
  // before the kind (id, date, name, kind, …)
  final path = RegExp(r'^activities/.+\.(fit|gpx|tcx)(\.gz)?$', caseSensitive: false);
  int best(bool Function(String) ok, int from, int to) {
    final n = <int, int>{};
    for (final r in rows.skip(1)) {
      for (var i = from; i < r.length && i < to; i++) {
        if (ok(r[i].trim())) n[i] = (n[i] ?? 0) + 1;
      }
    }
    if (n.isEmpty) return -1;
    return n.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  final h = [for (final x in rows.first) x.trim().toLowerCase()];
  final iF = best(path.hasMatch, 0, 1 << 20);
  if (iF < 0) return {};
  var iT = h.indexOf('activity type'), iN = h.indexOf('activity name');
  if (iT < 0) {
    // names hold such words too ("Morning run"): the third column is the name
    iT = best((v) => (WorkoutLoader.sportOf(v) ?? 0) > 0, 3, 6);
    if (iT < 0) iT = 3;
    iN = iT - 1;
  }
  final out = <String, List<String>>{};
  for (final r in rows.skip(1)) {
    if (r.length <= iF || r[iF].trim().isEmpty) continue;
    var n = p.basename(r[iF].trim()).toLowerCase();
    if (n.endsWith('.gz')) n = n.substring(0, n.length - 3);
    out[n] = [iT >= 0 && iT < r.length ? r[iT] : '', iN >= 0 && iN < r.length ? r[iN] : ''];
  }
  return out;
}

/// Imports a Garmin data-export ZIP, or every activity of a Garmin Connect
/// account, into the workouts folder under the usual readable names.
/// A workout that is already in the folder is skipped (see [isKnown]).
class ArchiveImport {
  static const _zip = MethodChannel('runkee/zip');

  final Set<String> cats; // run, bike, hike, walk, swim, other; empty = all
  final void Function(ImportStats) onProgress;
  final stats = ImportStats();
  bool _cancel = false;
  KnownWorkouts _known = {};
  late Map<String, dynamic> _zones;
  Map<String, List<String>> _meta = {};
  final List<String> _deferred = [];

  /// Asks whose the archive is, by its name: true = own, false = someone else's, null = not
  /// told, nothing is taken. Without it the workouts are own.
  final Future<bool?> Function(String archive)? ask;
  bool? own; // null = not decided yet
  final Set<String> _watches = {};

  ArchiveImport({required this.cats, required this.onProgress, this.ask});

  String? get _dir => own == false ? FolderStore.guestsUri : FolderStore.uri;

  void cancel() => _cancel = true;

  static Future<String?> pickZip() => _zip.invokeMethod<String>('pick');

  static Future<void> keepScreenOn(bool on) async {
    try {
      await _zip.invokeMethod('keepOn', {'on': on});
    } catch (_) {}
  }

  static final _stampRe = RegExp(r'^\d{4}-\d\d-\d\d \d\d-\d\d');
  static final _kmRe = RegExp(r'(\d+[.,]\d+) (?:км|km)');

  Future<void> _prepare() async {
    _known = {};
    // files under names of their own (renaming off, other apps): what the Analysis learned
    var learned = const <String, dynamic>{};
    try {
      final raw = (await SharedPreferences.getInstance()).getString('an_cache');
      if (raw != null) learned = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {}
    for (final f in await FolderStore.list(all: true, dir: _dir)) {
      final m = _stampRe.firstMatch(f.name);
      if (m != null) {
        final km = _kmRe.firstMatch(f.name)?.group(1);
        addKnown(_known, stampMinute(m.group(0)), double.tryParse(km?.replaceAll(',', '.') ?? '') ?? 0);
        continue;
      }
      final e = learned['${f.uri}|${f.modified.millisecondsSinceEpoch}'];
      if (e is Map && e['s'] is num) {
        addKnown(_known, (e['s'] as num).toInt() ~/ 60000, (e['km'] as num?)?.toDouble() ?? 0);
      }
    }
    _zones = (await SettingsStore.loadZones()).toJson();
  }

  /// Whose is it? A watch already known decides at once; otherwise the person is asked, as soon
  /// as something that may be a workout comes. False = not told.
  Future<bool> _decide(List<(String, String?)> files, String archive) async {
    var workout = false;
    for (final (path, _) in files) {
      var b = await File(path).readAsBytes();
      while (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b) {
        try {
          b = Uint8List.fromList(gzip.decode(b));
        } catch (_) {
          break;
        }
      }
      final id = FitParser.idOf(b);
      own = await Owners.ofWatch(id.device);
      if (own != null) break;
      if (id.type == null || id.type == 4 || id.type == 6) workout = true;
    }
    if (own == null && workout) {
      own = await ask!(archive);
      if (own == null) return false;
    }
    if (own != null) await _prepare();
    stats.guests = own == false;
    return true;
  }

  /// Inspects a batch in the background and saves what is new.
  /// [filter]: sort out other sports here (the ZIP); Connect sorts by its own
  /// activity type before downloading.
  Future<void> _take(List<(String, String?)> files, String ext,
      {bool filter = true, bool canDefer = false}) async {
    if (files.isEmpty) return;
    final loose = filter; // a ZIP; Garmin Connect goes by the minute, as it always did
    final cs = filter ? Set<String>.from(cats) : <String>{};
    final infos =
        await _inspectBg(files, _zones, Lang.code.value, cs, _known, ext, _meta, canDefer, loose);
    for (final i in infos) {
      if (i.defer) {
        _deferred.add(i.path);
        continue;
      }
      if (i.skip) {
        try {
          await File(i.path).delete();
        } catch (_) {}
        continue;
      }
      stats.seen++;
      if (i.device != null) _watches.add(i.device!);
      if (i.bad) {
        stats.failed++;
      } else if (cs.isNotEmpty && !cs.contains(i.cat)) {
        stats.otherSport++;
      } else if (i.name == null ||
          isKnown(_known, stampMinute(i.stamp), i.km, loose: loose) ||
          // moved to the other folder by hand: not brought back
          await Owners.movedByHand(i.start, i.device) == !own!) {
        stats.duplicate++;
      } else if (await _saveUnpacked(i.path, i.name!, _dir)) {
        stats.saved++;
        addKnown(_known, stampMinute(i.stamp), i.km);
      } else {
        stats.duplicate++; // a file of that name is already there
      }
      try {
        await File(i.path).delete();
      } catch (_) {}
    }
    onProgress(stats);
  }

  /// Into the workouts folder unpacked: a ZIP with one workout (Garmin's
  /// original download) goes in as that workout file, not as the ZIP.
  static Future<bool> _saveUnpacked(String path, String name, String? dir) async {
    if (p.extension(path).toLowerCase() == '.zip') {
      try {
        final (n, inner, bytes) = WorkoutLoader.zipContent(await File(path).readAsBytes());
        if (n == 1 && inner != null && bytes != null) {
          final tmp = '${p.withoutExtension(path)}_${p.basename(inner)}';
          await File(tmp).writeAsBytes(tidyFile(bytes, '', null) ?? bytes);
          var e = p.extension(inner).toLowerCase();
          if (e == '.gz') e = p.extension(p.withoutExtension(inner)).toLowerCase();
          final ok = await FolderStore.save(tmp, '${p.withoutExtension(name)}$e', dir: dir);
          try {
            await File(tmp).delete();
          } catch (_) {}
          return ok;
        }
      } catch (_) {}
    }
    return FolderStore.save(path, name, dir: dir);
  }

  /// Any export ZIP: Garmin (FIT inside nested ZIPs), Strava (activities/
  /// with .fit/.gpx/.tcx, often .gz, plus activities.csv with type and
  /// title), Coros, Suunto, Wahoo… Read as a stream, nothing is unpacked
  /// to storage as a whole.
  Future<void> fromZip(String uri) async {
    await keepScreenOn(true);
    var held = <(String, String?)>[]; // nothing tells yet whose they are
    try {
      if (ask == null) {
        own = true;
        await _prepare();
      } else {
        await Owners.learn();
      }
      final info = Map<String, dynamic>.from(await _zip.invokeMethod('open', {'uri': uri}) as Map);
      final size = (info['size'] as num?)?.toDouble() ?? -1;
      var archive = info['name'] as String? ?? '';
      if (archive.isEmpty) archive = p.basename(Uri.decodeFull(uri));
      while (!_cancel) {
        final r = Map<String, dynamic>.from(await _zip.invokeMethod('next', {'max': 12}) as Map);
        var files = <(String, String?)>[];
        for (final f in (r['files'] as List).cast<String>()) {
          if (f.toLowerCase().endsWith('activities.csv')) {
            try {
              _meta = stravaCsv(await File(f).readAsString());
              await File(f).delete();
            } catch (_) {}
          } else {
            files.add((f, null));
          }
        }
        if (size > 0) stats.progress = ((r['read'] as num).toDouble() / size).clamp(0.0, 1.0);
        if (own == null) {
          if (!await _decide(files, archive)) {
            held.addAll(files);
            break;
          }
          held.addAll(files);
          if (own == null) {
            if (r['done'] == true) {
              own = true; // no workouts in it at all: only counted
              await _prepare();
            } else {
              onProgress(stats);
              continue;
            }
          }
          files = held;
          held = [];
        }
        // GPX/TCX without a sport wait until activities.csv is read (or the end)
        await _take(files, '', canDefer: _meta.isEmpty);
        if (_meta.isNotEmpty && _deferred.isNotEmpty) await _flushDeferred();
        if (r['done'] == true) break;
      }
      if (own != null) await _flushDeferred();
      if (!_cancel) stats.progress = 1;
    } catch (e) {
      stats.error = '$e';
    } finally {
      try {
        await _zip.invokeMethod('close');
      } catch (_) {}
      if (own != null) await Owners.mark(_watches, mine: own!, onlyNew: true);
      for (final f in [..._deferred, for (final h in held) h.$1]) {
        try {
          await File(f).delete();
        } catch (_) {}
      }
      _deferred.clear();
      await keepScreenOn(false);
      stats.done = true;
      onProgress(stats);
    }
  }

  /// Every activity of the signed-in Garmin Connect account, newest first,
  /// one at a time with a pause so Garmin does not block the account.
  Future<void> fromConnect(GarminClient gc) async {
    await keepScreenOn(true);
    own = true; // the person's own account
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
          } else if (isKnown(_known, stampMinute(st), 0)) {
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
      await Owners.mark(_watches, mine: true, onlyNew: true);
      await keepScreenOn(false);
      stats.done = true;
      onProgress(stats);
    }
  }

  Future<void> _flushDeferred() async {
    while (_deferred.isNotEmpty && !_cancel) {
      final n = _deferred.length < 12 ? _deferred.length : 12;
      final batch = [for (final f in _deferred.take(n)) (f, null as String?)];
      _deferred.removeRange(0, n);
      await _take(batch, '');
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
