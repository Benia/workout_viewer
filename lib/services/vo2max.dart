import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'faults.dart';
import 'folder_store.dart';
import 'workout_loader.dart';

/// A step of the 0–100 scale.
class Vo2Cat {
  final int id; // 0 low … 4 top
  final String ru, en;
  final int from, to; // scores
  final int color; // ARGB
  const Vo2Cat(this.id, this.ru, this.en, this.from, this.to, this.color);
}

/// The relative level of a VO₂max: where the figure stands among people of the
/// same sex and exact age. Input: the finished figure of the watch; nothing is measured here.
class Vo2Calc {
  static const cats = [
    Vo2Cat(0, 'Низкий', 'Low', 1, 39, 0xFFE02C2D),
    Vo2Cat(1, 'Приемлемо', 'Acceptable', 40, 59, 0xFFEA670D),
    Vo2Cat(2, 'Хорошо', 'Good', 60, 79, 0xFF0C9640),
    Vo2Cat(3, 'Отлично', 'Excellent', 80, 94, 0xFF1976D3),
    Vo2Cat(4, 'Топ', 'Top', 95, 100, 0xFF825AF8),
  ];

  /// Band mid-points of the decade tables (20–29 … 70–79).
  static const mids = [24.5, 34.5, 44.5, 54.5, 64.5, 74.5];

  /// Per band: VO₂max at scores 40, 60, 80, 95.
  static const men = [
    [41.7, 45.4, 51.1, 55.4],
    [40.5, 44.0, 48.3, 54.0],
    [38.5, 42.4, 46.4, 52.5],
    [35.6, 39.2, 43.4, 48.9],
    [32.3, 35.5, 39.5, 45.7],
    [29.4, 32.3, 36.7, 42.1],
  ];
  static const women = [
    [36.1, 39.5, 43.9, 49.6],
    [34.4, 37.8, 42.4, 47.4],
    [33.0, 36.3, 39.7, 45.3],
    [30.1, 33.0, 36.7, 41.1],
    [27.5, 30.0, 33.0, 37.8],
    [25.9, 28.1, 30.9, 36.7],
  ];

  static const bandNames = ['20–29', '30–39', '40–49', '50–59', '60–69', '70–79'];

  static List<List<double>> table(bool male) => male ? men : women;

  /// Thresholds (scores 40, 60, 80, 95) for the exact age: linear between the band mid-points.
  static List<double> thresholds(bool male, double age) {
    final t = table(male);
    if (age <= mids.first) return List<double>.of(t.first);
    if (age >= mids.last) return List<double>.of(t.last);
    for (var i = 0; i < mids.length - 1; i++) {
      if (age >= mids[i] && age <= mids[i + 1]) {
        final k = (age - mids[i]) / (mids[i + 1] - mids[i]);
        return [for (var j = 0; j < 4; j++) t[i][j] + (t[i + 1][j] - t[i][j]) * k];
      }
    }
    return List<double>.of(t.last);
  }

  /// The same, the way the usual tables do it: by decade only.
  static List<double> bandThresholds(bool male, double age) {
    final t = table(male);
    var i = ((age - 20) / 10).floor();
    if (i < 0) i = 0;
    if (i > 5) i = 5;
    return List<double>.of(t[i]);
  }

  static double _max(double a, double b) => a > b ? a : b;

  /// 1…100 (not rounded).
  static double score(double v, List<double> th) {
    final p40 = th[0], p60 = th[1], p80 = th[2], p95 = th[3];
    double s;
    if (v < p40) {
      s = 40 - (p40 - v) / _max(0.1, p60 - p40) * 20;
    } else if (v < p60) {
      s = 40 + (v - p40) / _max(0.1, p60 - p40) * 20;
    } else if (v < p80) {
      s = 60 + (v - p60) / _max(0.1, p80 - p60) * 20;
    } else if (v < p95) {
      s = 80 + (v - p80) / _max(0.1, p95 - p80) * 15;
    } else {
      s = 95 + (v - p95) / _max(0.1, p95 - p80) * 15;
    }
    if (s < 1) s = 1;
    if (s > 100) s = 100;
    return s;
  }

  static int shown(double s) => s.round().clamp(1, 100);

  static Vo2Cat catOf(int shownScore) {
    for (var i = cats.length - 1; i >= 0; i--) {
      if (shownScore >= cats[i].from) return cats[i];
    }
    return cats.first;
  }

  /// The next step up: its category and the VO₂max that reaches it; null at the top.
  static (Vo2Cat, double)? nextGoal(int shownScore, List<double> th) {
    if (shownScore < 40) return (cats[1], th[0]);
    if (shownScore < 60) return (cats[2], th[1]);
    if (shownScore < 80) return (cats[3], th[2]);
    if (shownScore < 95) return (cats[4], th[3]);
    return null;
  }

  /// Age at which this figure would be exactly in the middle (score 50);
  /// `lo` / `hi` mark a result outside the 20–79 tables.
  static ({double age, bool lo, bool hi}) fitnessAge(double v, bool male) {
    double at(double a) => score(v, thresholds(male, a));
    // the score grows with age (the norms fall), so look for the age where it crosses 50
    if (at(20) >= 50) return (age: 20, lo: true, hi: false);
    if (at(79) < 50) return (age: 79, lo: false, hi: true);
    var a = 20.0, b = 79.0;
    for (var i = 0; i < 40; i++) {
      final m = (a + b) / 2;
      if (at(m) < 50) {
        a = m;
      } else {
        b = m;
      }
    }
    return (age: (a + b) / 2, lo: false, hi: false);
  }
}

/// What is typed on the screen; kept on the phone.
class Vo2Profile {
  bool male = true;
  int? birthYear, birthMonth;
  double? value;

  static const _kSex = 'vo2_sex', _kBy = 'vo2_by', _kBm = 'vo2_bm', _kVal = 'vo2_val';

  static Future<Vo2Profile> load() async {
    final p = await SharedPreferences.getInstance();
    final r = Vo2Profile();
    r.male = (p.getString(_kSex) ?? 'm') != 'f';
    r.birthYear = p.getInt(_kBy);
    r.birthMonth = p.getInt(_kBm);
    r.value = p.getDouble(_kVal);
    return r;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSex, male ? 'm' : 'f');
    if (birthYear != null) await p.setInt(_kBy, birthYear!);
    if (birthMonth != null) await p.setInt(_kBm, birthMonth!);
    if (value != null) {
      await p.setDouble(_kVal, value!);
    } else {
      await p.remove(_kVal);
    }
  }

  bool get hasBirth => birthYear != null && birthMonth != null;

  /// Exact age on a date (the 15th of the birth month stands for the birthday).
  double? ageAt(DateTime d) {
    if (!hasBirth) return null;
    final b = DateTime(birthYear!, birthMonth!, 15);
    return d.difference(b).inDays / 365.25;
  }
}

/// A point of the history: the VO₂max the watch wrote into a run.
class VoPoint {
  final DateTime t;
  final double v;
  const VoPoint(this.t, this.v);
}

/// What the VO₂max screen shows of the history: the points kept so far and the reading of
/// new workouts, if one goes on.
class Vo2State {
  final List<VoPoint> points;
  final bool busy;
  final int done, total; // new files only
  const Vo2State(this.points, {this.busy = false, this.done = 0, this.total = 0});
}

/// The VO₂max of every running file of the Tracks folder, read once and kept.
/// Only runs count: other sports carry other estimates of the watch.
/// New files are looked for in the background: once after the app starts, and right after a
/// workout or an archive comes into the folder. The screen only shows [state].
class Vo2History {
  static const _k = 'vo2_hist';
  static final ValueNotifier<Vo2State> state = ValueNotifier(const Vo2State([]));

  static Map<String, List<dynamic>>? _cache; // uri|modified -> [startMs, vo2 or null]
  static bool _busy = false, _again = false;

  static String _keyOf(FolderFile f) => '${f.uri}|${f.modified.millisecondsSinceEpoch}';

  static Future<Map<String, List<dynamic>>> _load() async {
    final had = _cache;
    if (had != null) return had;
    final c = <String, List<dynamic>>{};
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_k);
      if (raw != null) {
        (jsonDecode(raw) as Map<String, dynamic>).forEach((k, v) => c[k] = List<dynamic>.from(v as List));
      }
    } catch (_) {}
    return _cache ??= c;
  }

  static Future<void> _save(Map<String, List<dynamic>> c) async =>
      (await SharedPreferences.getInstance()).setString(_k, jsonEncode(c));

  /// The kept figures, at once: no folder is asked.
  static Future<void> showKept() async {
    final c = await _load();
    if (state.value.points.isEmpty && FolderStore.uri != null) {
      final s = state.value;
      state.value = Vo2State(_points(c), busy: s.busy, done: s.done, total: s.total);
    }
  }

  /// Reads the workouts that are new in the folder.
  static Future<void> refresh() async {
    if (_busy) {
      _again = true; // something came in meanwhile: one more look afterwards
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _scan();
      } while (_again);
    } catch (e) {
      Faults.add('vo2', e);
    } finally {
      _busy = false;
      state.value = Vo2State(state.value.points);
    }
  }

  static Future<void> _scan() async {
    final cache = await _load();
    final dir = FolderStore.uri;
    if (dir == null) {
      state.value = const Vo2State([]);
      return;
    }
    final List<FolderFile> files;
    try {
      files = await FolderStore.list(dir: dir);
    } catch (e) {
      Faults.add('folder', e);
      // the folder did not answer: everything read before stays
      state.value = Vo2State(_points(cache));
      return;
    }
    final fits = files.where((f) => f.name.toLowerCase().endsWith('.fit')).toList();
    final live = {for (final f in fits) _keyOf(f)};
    final before = cache.length;
    cache.removeWhere((k, _) => !live.contains(k));
    if (cache.length != before) await _save(cache);
    final fresh = [for (final f in fits) if (!cache.containsKey(_keyOf(f))) f];
    state.value = Vo2State(_points(cache), busy: fresh.isNotEmpty, total: fresh.length);
    var done = 0;
    for (final f in fresh) {
      if (FolderStore.uri != dir) {
        _again = true; // another folder was chosen
        break;
      }
      String? path;
      try {
        path = await FolderStore.read(f, own: true);
        if (path != null) {
          final r = await _probe(path);
          cache[_keyOf(f)] = [r[0], r[1]];
        }
      } catch (e) {
        Faults.add('vo2', e);
        cache[_keyOf(f)] = [null, null]; // cannot be read: not tried again
      }
      if (path != null) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
      done++;
      if (done % 10 == 0) await _save(cache);
      // the curve grows by tens, the count goes one by one
      final pts = done % 10 == 0 || done == fresh.length ? _points(cache) : state.value.points;
      state.value = Vo2State(pts, busy: true, done: done, total: fresh.length);
    }
    if (fresh.isNotEmpty) await _save(cache);
  }

  /// What is kept of a file, [start in ms, VO₂max or null]; null when it was not read yet.
  static Future<List<dynamic>?> kept(FolderFile f) async => (await _load())[_keyOf(f)];

  /// Keeps the figures of a file read elsewhere; [keptAll] writes them down and shows them.
  static Future<void> keep(FolderFile f, int? startMs, double? vo2) async {
    final c = await _load();
    c[_keyOf(f)] = [startMs, vo2];
  }

  static Future<void> keptAll() async {
    final c = await _load();
    await _save(c);
    if (!_busy) state.value = Vo2State(_points(c));
  }

  /// One point per day: the last run of the day.
  static List<VoPoint> _points(Map<String, List<dynamic>> cache) {
    final pts = <VoPoint>[];
    for (final e in cache.values) {
      if (e.length < 2 || e[0] == null || e[1] == null) continue;
      pts.add(VoPoint(DateTime.fromMillisecondsSinceEpoch((e[0] as num).toInt()), (e[1] as num).toDouble()));
    }
    pts.sort((a, b) => a.t.compareTo(b.t));
    final byDay = <String, VoPoint>{};
    for (final q in pts) {
      byDay['${q.t.year}-${q.t.month}-${q.t.day}'] = q;
    }
    return byDay.values.toList()..sort((a, b) => a.t.compareTo(b.t));
  }

  /// For tests.
  @visibleForTesting
  static void reset() {
    _cache = null;
    state.value = const Vo2State([]);
  }
}

/// Start time and VO₂max of one file; the second is null unless it is a run. Runs in an isolate.
Future<List<double?>> _probe(String path) => Isolate.run(() async {
      final d = await WorkoutLoader.load(path);
      final st = d.startTime ?? (d.points.isNotEmpty ? d.points.first.timestamp : null);
      return <double?>[st?.millisecondsSinceEpoch.toDouble(), d.sport == 1 ? d.garmin['vo2max'] : null];
    });
