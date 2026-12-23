import 'package:path/path.dart' as p;

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/workout_point.dart';
import '../widgets/workout_chart.dart' show fmtKm;
import 'series_processor.dart';

/// Workout type and the readable file name used in the folder. Shared by the
/// viewer and the archive import.
class WorkoutNaming {
  static DateTime? firstTime(WorkoutData d) {
    for (final p in d.points) {
      if (p.timestamp != null) return p.timestamp;
    }
    return null;
  }

  /// Zones to judge a workout by: the watch's zones from the file when the
  /// user wants them, else the user's own.
  static HrZones zonesFor(WorkoutData d, HrZones mine) =>
      mine.useWatch && d.watchZones.length >= 4
          ? mine.fromWatch(d.watchZones, max: d.watchMax, lthr: d.watchLthr, rest: d.watchRest)
          : mine;

  /// Name of a workout type by its code ([kindCode]).
  static String kindName(String? code) => switch (code) {
        'int' => tr('Интервалы', 'Intervals'),
        'thr' => tr('Порог', 'Threshold'),
        'tempo' => tr('Темп', 'Tempo'),
        'rec' => tr('Восстановление', 'Recovery'),
        'base' => tr('База', 'Base'),
        _ => tr('Тренировка', 'Workout'),
      };

  static String kindOf(ProcessedSeries s, HrZones zones, Set<int> excluded) =>
      kindName(kindCode(s, zones, excluded));

  /// Workout type from the time the working laps spent in the HR zones.
  /// Judged on five zones from the threshold HR (Friel), whatever the user's
  /// own zone scheme looks like. Null when the pulse says nothing. The code, unlike the name,
  /// does not depend on the language.
  static String? kindCode(ProcessedSeries s, HrZones zones, Set<int> excluded) {
    final fb = zones.friel5;
    final lows = [0, for (var k = 0; k < 4; k++) fb[k].round()];
    bool working(double t) {
      for (final l in s.laps) {
        if (t >= l.startSec && t < l.endSec) return !excluded.contains(l.index);
      }
      return true;
    }

    final sec = List<double>.filled(5, 0);
    var bouts = 0;
    var inZ5 = false, z5Run = 0.0;
    for (var i = 1; i < s.t.length; i++) {
      final dt = s.t[i] - s.t[i - 1];
      final h = s.hr[i];
      if (dt <= 0 || dt > 30 || h.isNaN || !working(s.t[i])) continue;
      var z = 0;
      for (var k = 1; k < 5; k++) {
        if (h >= lows[k]) z = k;
      }
      sec[z] += dt;
      // count separate stretches of at least 30 s in zone 5
      if (z == 4) {
        z5Run += dt;
        if (!inZ5 && z5Run >= 30) {
          bouts++;
          inZ5 = true;
        }
      } else if (h < lows[3]) {
        inZ5 = false;
        z5Run = 0;
      }
    }
    final tot = sec.reduce((a, c) => a + c);
    if (tot <= 0) return null;
    final f = sec.map((x) => x / tot).toList();
    if (f[4] >= 0.08 && bouts >= 3) return 'int';
    if (f[3] + f[4] >= 0.30) return 'thr';
    if (f[2] + f[3] + f[4] >= 0.35) return 'tempo';
    if (f[0] >= 0.60) return 'rec';
    return 'base';
  }

  /// "2026-12-08 15-36" in local time, or null without a start time.
  static String? stamp(DateTime? t) {
    final st = t?.toLocal();
    if (st == null) return null;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${st.year}-${two(st.month)}-${two(st.day)} ${two(st.hour)}-${two(st.minute)}';
  }

  /// Sport name for the file name.
  static String sportName(int? sport) => switch (categoryOf(sport)) {
        'run' => tr('Бег', 'Run'),
        'bike' => tr('Велосипед', 'Ride'),
        'hike' => tr('Поход', 'Hike'),
        'walk' => tr('Ходьба', 'Walk'),
        'swim' => tr('Плавание', 'Swim'),
        _ => tr('Тренировка', 'Workout'),
      };

  /// Example of the file name, for the settings.
  static String get example => '2026-02-01 16-10 · ${tr('Бег', 'Run')} ${tr('Порог', 'Threshold')} · ${Lang.num('10.62')} ${tr('км', 'km')}';

  /// "2026-02-01 16-10 · Бег Порог · 10,62 км.fit".
  static String folderName(String path, WorkoutData d, ProcessedSeries s, HrZones zones, Set<int> excluded) {
    var ext = p.extension(path).toLowerCase();
    if (ext.isEmpty) ext = '.fit';
    final when = stamp(d.startTime ?? firstTime(d)) ??
        p.basenameWithoutExtension(path).replaceFirst(RegExp(r'^(\d{12,}_)+'), '');
    final km = '${fmtKm(d.totalDistanceM)} ${tr('км', 'km')}';
    final kind = kindOf(s, zones, excluded);
    final sport = sportName(d.sport);
    var n = kind == tr('Тренировка', 'Workout') ? '$when · $sport · $km' : '$when · $sport $kind · $km';
    n = n.replaceAll(RegExp(r'[\\/:*?"<>|\n\r]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (n.length > 120) n = n.substring(0, 120).trim();
    return '$n$ext';
  }

  /// run, bike, hike, walk, swim, other — from the FIT sport.
  static String categoryOf(int? sport) => switch (sport) {
        1 => 'run',
        2 => 'bike',
        17 => 'hike',
        11 => 'walk',
        5 => 'swim',
        _ => 'other',
      };
}
