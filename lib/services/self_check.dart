import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/workout_point.dart';
import '../version.dart';
import '../widgets/analysis_view.dart' show AnItem, analyseWorkout, groupCopies, kAnalysisCache;
import 'archive_import.dart';
import 'faults.dart';
import 'folder_store.dart';
import 'segments.dart';
import 'settings_store.dart';
import 'vo2max.dart';
import 'workout_loader.dart';
import 'workout_naming.dart';

/// One workout of the report: what it is and what is the matter with it.
class CheckNote {
  final String title, text;
  final int ms; // start, for the order
  const CheckNote(this.title, this.text, this.ms);
}

class CheckReport {
  final int total, ok, fixed, odd, bad; // workouts
  final List<CheckNote> fixedNotes, oddNotes, badNotes;
  final List<String> lines; // every file, for the report that is sent
  final int seconds;
  const CheckReport(this.total, this.ok, this.fixed, this.odd, this.bad, this.fixedNotes, this.oddNotes,
      this.badNotes, this.lines, this.seconds);
}

/// What one file holds, read afresh.
class _Seen {
  final String? why; // could not be read
  final bool cut; // the end is missing
  final AnItem? item;
  final String? track;
  final int? start, sub;
  final double? vo2;
  final bool hr;
  const _Seen({this.why, this.cut = false, this.item, this.track, this.start, this.sub, this.vo2, this.hr = false});
}

/// Lab: reads every workout of the folder afresh and compares with what the pages of the app keep of it:
/// the analysis, the routes for common stretches, the history of VO₂max. What is spoilt is put right.
class SelfCheck {
  static String dayOf(int ms) {
    const ru = ['янв', 'фев', 'мар', 'апр', 'май', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
    const en = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day} ${(Lang.ru ? ru : en)[d.month - 1]}';
  }

  static String _km(double km, [int digits = 2]) => '${Lang.num(km.toStringAsFixed(digits))} ${tr('км', 'km')}';

  /// Null when [stop] said so. Throws when the folder does not answer.
  static Future<CheckReport?> run({required void Function(int done, int total) on, required bool Function() stop}) async {
    final watch = Stopwatch()..start();
    final files = [
      for (final f in await FolderStore.list())
        if (const ['.fit', '.gpx', '.tcx', '.gz'].any(f.name.toLowerCase().endsWith)) f
    ];
    final prefs = await SharedPreferences.getInstance();
    final zones = await SettingsStore.loadZones();
    final excl = <String, List<int>>{
      for (final k in prefs.getKeys())
        if (k.startsWith('excl_')) k.substring(5): [for (final v in prefs.getStringList(k) ?? const <String>[]) int.tryParse(v) ?? -1]
    };
    var figures = <String, dynamic>{};
    try {
      figures = jsonDecode(prefs.getString(kAnalysisCache) ?? '{}') as Map<String, dynamic>;
    } catch (e) {
      Faults.add('analysis', e);
    }
    Future<void> write() async {
      await prefs.setString(kAnalysisCache, jsonEncode(figures));
      await Vo2History.keptAll();
    }

    final seen = <FolderFile, _Seen>{}, paths = <FolderFile, String>{}, mended = <FolderFile, List<String>>{};
    await ArchiveImport.keepScreenOn(true);
    try {
      on(0, files.length);
      for (final f in files) {
        if (stop()) {
          await write();
          return null;
        }
        final s = seen[f] = await _look(f, zones, excl);
        if (s.item != null) {
          final said = await _mend(f, s, figures, paths);
          if (said.isNotEmpty) mended[f] = said;
        }
        on(seen.length, files.length);
        if (seen.length % 20 == 0) await write();
      }
      await write();
      final groups = groupCopies(files, (f) => seen[f]!.start, (f) => seen[f]!.item?.km);
      final missed = await _stretches(groups, seen, paths);
      if (stop()) return null;
      return _report(groups, seen, mended, missed, watch.elapsed.inSeconds);
    } finally {
      await ArchiveImport.keepScreenOn(false);
    }
  }

  static Future<_Seen> _look(FolderFile f, HrZones zones, Map<String, List<int>> excl) async {
    String? path;
    try {
      path = await FolderStore.read(f, own: true);
    } catch (e) {
      Faults.add('folder', e);
    }
    if (path == null) return _Seen(why: tr('Папка не отдала файл', 'The folder did not give the file'));
    final p = path;
    try {
      return await _inspect(p, zones, excl, Lang.code.value);
    } catch (e) {
      return _Seen(why: Faults.reason(e));
    } finally {
      try {
        await File(p).delete();
      } catch (_) {}
    }
  }

  static Future<_Seen> _inspect(String path, HrZones zones, Map<String, List<int>> excl, String lang) =>
      Isolate.run(() => inspect(File(path).readAsBytesSync(), path, zones, excl, lang));

  @visibleForTesting
  static bool cut(Uint8List b) {
    if (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b) {
      try {
        return cut(Uint8List.fromList(gzip.decode(b)));
      } catch (_) {
        return true;
      }
    }
    if (b.length < 14 || String.fromCharCodes(b, 8, 12) != '.FIT') return false;
    return b[0] + ByteData.sublistView(b).getUint32(4, Endian.little) > b.length;
  }

  static _Seen inspect(Uint8List b, String path, HrZones zones, Map<String, List<int>> excl, String lang) {
    Lang.code.value = lang;
    if (b.isEmpty) return _Seen(why: tr('Файл пустой', 'The file is empty'));
    final short = cut(b);
    final WorkoutData d;
    try {
      d = WorkoutLoader.fromBytes(b, path.split('/').last);
      if (d.points.isEmpty) throw const FormatException();
    } catch (e) {
      final ends = tr('Файл обрывается на середине', 'The file breaks off in the middle');
      return _Seen(why: short ? ends : '${tr('Внутри не тренировка', 'There is no workout inside')}: ${Faults.reason(e)}');
    }
    final st = d.startTime ?? d.points.first.timestamp;
    return _Seen(
      cut: short,
      item: analyseWorkout(d, zones, excl),
      track: trackJson(d),
      start: st?.millisecondsSinceEpoch,
      sub: d.subSport,
      vo2: d.sport == 1 ? d.garmin['vo2max'] : null,
      hr: d.points.any((p) => (p.hr ?? 0) > 0),
    );
  }

  /// Puts right what the pages keep of the workout; says what was wrong. What was not there yet (the page
  /// was not opened since) is filled in without a word: nothing was lost.
  static Future<List<String>> _mend(
      FolderFile f, _Seen s, Map<String, dynamic> figures, Map<FolderFile, String> paths) async {
    final said = <String>[], item = s.item!, key = SegService.keyOf(f);

    final was = figures[key];
    AnItem? old;
    try {
      if (was != null) old = AnItem.fromJson(Map<String, dynamic>.from(was as Map));
    } catch (_) {}
    final wrong = old == null
        ? was != null
        : old.v >= AnItem.version &&
            (old.start != item.start || old.sport != item.sport || (old.km - item.km).abs() > .02);
    if (old == null || wrong || old.v < AnItem.version) figures[key] = item.toJson();
    if (wrong) said.add(tr('В «Анализе» были неверные цифры', 'The figures in the analysis were wrong'));

    if (!f.name.toLowerCase().endsWith('.gz')) {
      final kept = await SegService.kept(f);
      final a = kept == null ? null : SegTrack.fromJson(kept), b = s.track == null ? null : SegTrack.fromJson(s.track!);
      final same = kept != null && a?.n == b?.n && a?.startMs == b?.startMs;
      String? path;
      if (kept != null && kept == s.track) {
        path = await SegService.ensure(f);
      } else {
        path = await SegService.keep(f, s.track);
      }
      if (path != null) paths[f] = path;
      if (kept != null && !same) {
        said.add(a == null
            ? tr('Не было в общих участках: трек есть, запись была испорчена',
                'Was missing from common stretches: there is a track, the record was spoilt')
            : tr('В общих участках был неверный трек', 'The track in common stretches was wrong'));
      }
    }

    if (f.name.toLowerCase().endsWith('.fit')) {
      final v = await Vo2History.kept(f);
      if (v == null || v[0] == null && s.start != null || (v[1] as num?)?.toDouble() != s.vo2) {
        await Vo2History.keep(f, s.start, s.vo2);
        if (v != null && s.vo2 != null) said.add(tr('Не было в истории VO₂max', 'Was missing from the VO₂max history'));
      }
    }
    return said;
  }

  /// Pairs of workouts that go the same paths without a stretch in common.
  static Future<List<(FolderFile, FolderFile, double)>> _stretches(
      List<List<FolderFile>> groups, Map<FolderFile, _Seen> seen, Map<FolderFile, String> paths) async {
    final kinds = <String, List<FolderFile>>{};
    for (final g in groups) {
      final f = g.where(paths.containsKey).firstOrNull;
      if (f != null) (kinds[WorkoutNaming.categoryOf(seen[f]!.item!.sport)] ??= []).add(f);
    }
    final out = <(FolderFile, FolderFile, double)>[];
    for (final l in kinds.values) {
      if (l.length < 2) continue;
      try {
        final ps = [for (final f in l) paths[f]!];
        final found = await SegService.find(ps);
        for (final (i, j, m) in await missed(ps, [for (final s in found) s.t])) {
          out.add((l[i], l[j], m));
        }
      } catch (e) {
        Faults.add('stretches', e);
      }
    }
    return out;
  }

  /// Of the routes [paths], the pairs that plainly go together for 600 m or more while none of the
  /// stretches [found] holds both; with the metres. Looked for another way than the search itself does.
  @visibleForTesting
  static Future<List<(int, int, double)>> missed(List<String> paths, List<List<int>> found) => Isolate.run(() {
        final ts = [for (final p in paths) SegTrack.fromJson(File(p).readAsStringSync())];
        final n = ts.length, has = <int>{};
        for (final s in found) {
          for (final a in s) {
            for (final b in s) {
              has.add(a * n + b);
            }
          }
        }
        final first = ts.whereType<SegTrack>().firstOrNull;
        if (first == null) return const [];
        final rs = [for (final t in ts) t == null ? null : _Route(t, first.lat[0], first.lon[0])];
        final out = <(int, int, double)>[];
        for (var a = 0; a < n; a++) {
          for (var b = a + 1; b < n; b++) {
            final x = rs[a], y = rs[b];
            if (x == null || y == null || has.contains(a * n + b)) continue;
            final m = x.along(y);
            if (m >= 600) out.add((a, b, m));
          }
        }
        return out;
      });

  static CheckReport _report(List<List<FolderFile>> groups, Map<FolderFile, _Seen> seen,
      Map<FolderFile, List<String>> mended, List<(FolderFile, FolderFile, double)> missed, int seconds) {
    String title(FolderFile f) {
      final s = seen[f]!;
      if (s.item == null || s.start == null) return f.name;
      final ms = s.start!;
      return '${dayOf(ms)} ${DateTime.fromMillisecondsSinceEpoch(ms).year} · ${_km(s.item!.km)}';
    }

    int ms(FolderFile f) => seen[f]!.start ?? f.modified.millisecondsSinceEpoch;
    final withHr = seen.values.where((s) => s.hr).length, read = seen.values.where((s) => s.item != null).length;
    final fixed = <CheckNote>[], odd = <CheckNote>[], bad = <CheckNote>[];
    final pairs = <FolderFile, List<(FolderFile, double)>>{};
    for (final (a, b, m) in missed) {
      final late = ms(a) >= ms(b);
      (pairs[late ? a : b] ??= []).add((late ? b : a, m));
    }
    var nOk = 0, nFixed = 0, nOdd = 0, nBad = 0;
    for (final g in groups) {
      var isFixed = false, isOdd = false, isBad = false;
      for (final f in g) {
        final s = seen[f]!;
        if (s.why != null) {
          bad.add(CheckNote(f.name, s.why!, ms(f)));
          isBad = true;
          continue;
        }
        final m = mended[f];
        if (m != null) {
          fixed.add(CheckNote(title(f), m.join('\n'), ms(f)));
          isFixed = true;
        }
        final doubts = <String>[
          if (s.cut) tr('Файл обрывается, прочитано только начало', 'The file breaks off, only the beginning is read'),
          if (s.track == null && _outside(f, s)) tr('Нет трека', 'No track'),
          if (!s.hr && f.name.toLowerCase().endsWith('.fit') && withHr * 2 > read) tr('Нет пульса', 'No heart rate'),
        ];
        if (doubts.isNotEmpty) {
          odd.add(CheckNote(title(f), doubts.join('\n'), ms(f)));
          isOdd = true;
        }
        final with_ = pairs[f];
        if (with_ != null) {
          with_.sort((a, b) => b.$2.compareTo(a.$2));
          final (o, m) = with_.first;
          final y = DateTime.fromMillisecondsSinceEpoch(ms(f)).year, yo = DateTime.fromMillisecondsSinceEpoch(ms(o)).year;
          final more = with_.length > 1 ? ' (${tr('и ещё пар', 'more pairs')}: ${with_.length - 1})' : '';
          odd.add(CheckNote(
              '${dayOf(ms(o))}${y == yo ? '' : ' $yo'} ${tr('и', 'and')} ${dayOf(ms(f))} $y',
              tr('По одним дорожкам около ${_km(m / 1000, 1)}, а общего участка нет',
                      'The same paths for about ${_km(m / 1000, 1)}, but no stretch in common') +
                  more,
              ms(f)));
          isOdd = true;
        }
      }
      if (isBad) {
        nBad++;
      } else if (isOdd) {
        nOdd++;
      } else if (isFixed) {
        nFixed++;
      } else {
        nOk++;
      }
    }
    for (final l in [fixed, odd, bad]) {
      l.sort((a, b) => b.ms.compareTo(a.ms));
    }
    final lines = [
      for (final f in seen.keys)
        if (seen[f]!.item case final it?)
          '${f.name} | ${_km(it.km)} | sport ${it.sport ?? '-'}/${seen[f]!.sub ?? '-'} | track ${seen[f]!.track == null ? '-' : '+'}'
              ' | hr ${seen[f]!.hr ? '+' : '-'} | vo2 ${seen[f]!.vo2?.toStringAsFixed(1) ?? '-'}'
        else
          '${f.name} | ${seen[f]!.why}'
    ];
    return CheckReport(groups.length, nOk, nFixed, nOdd, nBad, fixed, odd, bad, lines, seconds);
  }

  /// A run, a ride or a walk of more than a kilometre that the watch did not call an indoor one.
  static bool _outside(FolderFile f, _Seen s) =>
      f.name.toLowerCase().endsWith('.fit') &&
      const [1, 2, 11, 17].contains(s.item!.sport) &&
      s.item!.km > 1 &&
      !const [1, 5, 6, 27, 45, 58].contains(s.sub); // on a machine, indoors, virtual

  /// The report as a text to be sent: with the journal of failures, without places on the map and keys.
  static String text(CheckReport? r) {
    String two(int v) => '$v'.padLeft(2, '0');
    String when(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    }

    final out = StringBuffer('Runkee Lab $appVersion ($appBuild), ${when(DateTime.now().millisecondsSinceEpoch)}\n'
        'Android: ${Platform.operatingSystemVersion}\n');
    if (r != null) {
      out.writeln('\n${tr('Тренировок', 'Workouts')}: ${r.total}, ${tr('в порядке', 'all right')} ${r.ok}, '
          '${tr('исправлено', 'put right')} ${r.fixed}, ${tr('подозрительно', 'doubtful')} ${r.odd}, '
          '${tr('не читается', 'cannot be read')} ${r.bad}; ${r.seconds} ${tr('с', 's')}');
      for (final (t, l) in [
        (tr('Исправлено', 'Put right'), r.fixedNotes),
        (tr('Подозрительно', 'Doubtful'), r.oddNotes),
        (tr('Не читается', 'Cannot be read'), r.badNotes)
      ]) {
        if (l.isEmpty) continue;
        out.writeln('\n== $t');
        for (final n in l) {
          out.writeln('${n.title} — ${n.text.replaceAll('\n', '; ')}');
        }
      }
      out.writeln('\n== ${tr('Все файлы', 'All files')}');
      r.lines.forEach(out.writeln);
    }
    out.writeln('\n== ${tr('Журнал сбоев', 'Journal of failures')}');
    for (final f in Faults.all.reversed) {
      out.writeln('${when(f.last)} ×${f.n} ${f.place}: ${f.why}');
      if (f.stack != null) out.writeln(f.stack);
    }
    return '$out';
  }
}

/// A route in metres from a common point, to see whether two of them go together.
class _Route {
  final Float64List x, y, d;
  final Map<int, List<int>> cells = {};
  double minX = 1e18, maxX = -1e18, minY = 1e18, maxY = -1e18;

  static const _size = 20.0, _near = 12.0, _step = 50.0, _steps = 12;

  _Route(SegTrack t, double lat0, double lon0)
      : x = Float64List(t.n),
        y = Float64List(t.n),
        d = t.dist {
    final kx = 111320 * math.cos(lat0 * math.pi / 180);
    for (var i = 0; i < t.n; i++) {
      x[i] = (t.lon[i] - lon0) * kx;
      y[i] = (t.lat[i] - lat0) * 111320;
      minX = math.min(minX, x[i]);
      maxX = math.max(maxX, x[i]);
      minY = math.min(minY, y[i]);
      maxY = math.max(maxY, y[i]);
      (cells[_cell(x[i], y[i])] ??= []).add(i);
    }
  }

  static int _cell(double x, double y) => (x / _size).floor() * 4000037 + (y / _size).floor();

  /// The first point at [m] metres or later.
  int _at(double m) {
    var a = 0, b = d.length;
    while (a < b) {
      final c = (a + b) >> 1;
      d[c] < m ? a = c + 1 : b = c;
    }
    return a;
  }

  double _far(int i, _Route o, int j) {
    final dx = x[i] - o.x[j], dy = y[i] - o.y[j];
    return math.sqrt(dx * dx + dy * dy);
  }

  /// The longest way, in metres, that both go side by side: pieces of 600 m, each of which [o] passes
  /// from the beginning to the end with the distance growing alike.
  double along(_Route o) {
    if (maxX + _near < o.minX || o.maxX + _near < minX || maxY + _near < o.minY || o.maxY + _near < minY) return 0;
    const len = _step * _steps;
    var best = 0.0, from = -1.0, till = -1.0;
    for (var s = d.first; s + len <= d.last; s += 100) {
      final i = _at(s);
      var ok = false;
      for (var cx = -1; cx <= 1 && !ok; cx++) {
        for (var cy = -1; cy <= 1 && !ok; cy++) {
          for (final j in o.cells[_cell(x[i] + cx * _size, y[i] + cy * _size)] ?? const <int>[]) {
            if (_far(i, o, j) <= _near && _together(i, o, j)) {
              ok = true;
              break;
            }
          }
        }
      }
      if (!ok) continue;
      if (s > till) from = s;
      till = s + len;
      best = math.max(best, till - from);
    }
    return best;
  }

  bool _together(int i, _Route o, int j) {
    for (var k = 1; k <= _steps; k++) {
      final a = _at(d[i] + k * _step);
      if (a >= d.length) return false;
      final m = o.d[j] + k * _step;
      var ok = false;
      for (var b = o._at(m - 40); b < o.d.length && o.d[b] <= m + 40; b++) {
        if (_far(a, o, b) <= _near) {
          ok = true;
          break;
        }
      }
      if (!ok) return false;
    }
    return true;
  }
}
