import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../models/workout_point.dart';
import 'folder_store.dart';
import 'workout_loader.dart';

/// The route of one workout, thinned to a point every 10 m: what the search for
/// common stretches needs (place, distance, time, heart rate).
class SegTrack {
  final int startMs;
  final int? sport;
  final Float64List lat, lon, dist, t, hr; // degrees, metres, seconds, seconds, beats per minute
  SegTrack(this.startMs, this.sport, this.lat, this.lon, this.dist, this.t, this.hr);

  int get n => dist.length;

  static SegTrack? fromJson(String s) {
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      if (j['n'] == 0) return null;
      Float64List f(String k, double div) {
        final l = j[k] as List;
        final o = Float64List(l.length);
        for (var i = 0; i < l.length; i++) {
          o[i] = (l[i] as num) / div;
        }
        return o;
      }

      return SegTrack((j['s'] as num).toInt(), (j['sp'] as num?)?.toInt(), f('la', 1e6), f('lo', 1e6), f('di', 10), f('t', 10), f('h', 1));
    } catch (_) {
      return null;
    }
  }
}

/// A stretch that several workouts share: [t] are indexes into the list of tracks given
/// to the search (the first is the reference, the latest workout), [a0]..[a1] the point range in each.
class SegRaw {
  final List<int> t, a0, a1;
  final double refLen; // metres
  final int lastMs;
  const SegRaw(this.t, this.a0, this.a1, this.refLen, this.lastMs);
}

/// Thins the points of a workout to one per 10 m and writes them as JSON; null without a usable GPS track.
String? _trackJson(WorkoutData d) {
  final la = <int>[], lo = <int>[], di = <int>[], ts = <int>[], hr = <int>[];
  var lastD = -1e9, hrSum = 0.0, hrN = 0;
  for (final p in d.points) {
    if (p.hr != null && p.hr! > 0) {
      hrSum += p.hr!;
      hrN++;
    }
    if (p.lat == null || p.lon == null || p.distanceM == null) continue;
    if (la.isNotEmpty && p.distanceM! - lastD < 10) continue;
    la.add((p.lat! * 1e6).round());
    lo.add((p.lon! * 1e6).round());
    di.add((p.distanceM! * 10).round());
    ts.add((p.elapsedSec * 10).round());
    hr.add(hrN > 0 ? (hrSum / hrN).round() : 0);
    hrSum = 0;
    hrN = 0;
    lastD = p.distanceM!;
  }
  if (la.length < 20) return null;
  final st = d.startTime ?? d.points.first.timestamp;
  return jsonEncode({
    's': st?.millisecondsSinceEpoch ?? 0,
    if (d.sport != null) 'sp': d.sport,
    'la': la,
    'lo': lo,
    'di': di,
    't': ts,
    'h': hr,
  });
}

Future<String?> _extract(String path) => Isolate.run(() async {
      final d = await WorkoutLoader.load(path);
      return _trackJson(d);
    });

/// Cache of the thinned routes (one small file per workout) and the search itself.
class SegService {
  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/segtracks');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String keyOf(FolderFile f) => '${f.uri}|${f.modified.millisecondsSinceEpoch}';

  static String _name(String key) => md5.convert(utf8.encode(key)).toString();

  /// The workout was looked into, with a track or without one.
  static Future<bool> known(FolderFile f) async => File('${(await _dir()).path}/${_name(keyOf(f))}.json').exists();

  /// Path of the cached route of the workout (made on the first call); null if it has no track.
  static Future<String?> ensure(FolderFile f) async {
    final dir = await _dir();
    final cache = File('${dir.path}/${_name(keyOf(f))}.json');
    if (await cache.exists()) {
      return (await cache.length()) < 20 ? null : cache.path;
    }
    String? local;
    String? json;
    try {
      local = await FolderStore.read(f);
      if (local != null) json = await _extract(local);
    } catch (_) {}
    if (local != null) {
      try {
        await File(local).delete();
      } catch (_) {}
    }
    await cache.writeAsString(json ?? '{"n":0}');
    return json == null ? null : cache.path;
  }

  /// Removes cached routes of workouts that are no longer in the folder.
  static Future<void> prune(Iterable<FolderFile> live) async {
    try {
      final dir = await _dir();
      final keep = {for (final f in live) '${_name(keyOf(f))}.json'};
      await for (final e in dir.list()) {
        if (e is File && !keep.contains(e.uri.pathSegments.last)) await e.delete();
      }
    } catch (_) {}
  }

  static Future<SegTrack?> load(String path) async {
    try {
      return SegTrack.fromJson(await File(path).readAsString());
    } catch (_) {
      return null;
    }
  }

  /// All common stretches of the given cached routes (newest first in the result's order of use).
  static Future<List<SegRaw>> find(List<String> paths) => Isolate.run(() async {
        final trs = <SegTrack>[];
        final idx = <int>[]; // index in [paths]
        for (var i = 0; i < paths.length; i++) {
          final t = SegTrack.fromJson(await File(paths[i]).readAsString());
          if (t != null) {
            trs.add(t);
            idx.add(i);
          }
        }
        final raw = _find(trs);
        return [
          for (final s in raw) SegRaw([for (final k in s.t) idx[k]], s.a0, s.a1, s.refLen, s.lastMs),
        ];
      });
}

class _T {
  final SegTrack tr;
  final Float64List x, y;
  final Map<int, List<int>> cells = {};
  double minX = 1e18, maxX = -1e18, minY = 1e18, maxY = -1e18;
  _T(this.tr, this.x, this.y);
}

const double _cell = 18, _tol = 18, _minLen = 300;

int _ck(int cx, int cy) => cx * 4000037 + cy;

int _nearest(_T j, double px, double py) {
  final cx = (px / _cell).floor(), cy = (py / _cell).floor();
  var best = -1;
  var bd = _tol * _tol;
  for (var a = cx - 1; a <= cx + 1; a++) {
    for (var b = cy - 1; b <= cy + 1; b++) {
      final l = j.cells[_ck(a, b)];
      if (l == null) continue;
      for (final i in l) {
        final dx = j.x[i] - px, dy = j.y[i] - py;
        final d = dx * dx + dy * dy;
        if (d <= bd) {
          bd = d;
          best = i;
        }
      }
    }
  }
  return best;
}

class _PR {
  final int j, k0, k1;
  final List<int> m;
  _PR(this.j, this.k0, this.k1, this.m);
}

/// The search: the newest workout is taken as the reference and compared with every older one;
/// where the route repeats (within 18 m, same direction) for 300 m or more, the stretch is common.
/// The reference's range is narrowed to what all members share. A stretch is kept once:
/// ones already found through a newer workout are skipped.
List<SegRaw> _find(List<SegTrack> input) {
  if (input.length < 2) return const [];
  final order = List<int>.generate(input.length, (i) => i)..sort((a, b) => input[b].startMs.compareTo(input[a].startMs));
  final trs = [for (final i in order) input[i]];
  final lat0 = trs.first.lat.first, lon0 = trs.first.lon.first;
  final kx = 111320.0 * math.cos(lat0 * math.pi / 180), ky = 111320.0;
  final ts = <_T>[];
  for (final t in trs) {
    final x = Float64List(t.n), y = Float64List(t.n);
    final o = _T(t, x, y);
    for (var i = 0; i < t.n; i++) {
      x[i] = (t.lon[i] - lon0) * kx;
      y[i] = (t.lat[i] - lat0) * ky;
      o.minX = math.min(o.minX, x[i]);
      o.maxX = math.max(o.maxX, x[i]);
      o.minY = math.min(o.minY, y[i]);
      o.maxY = math.max(o.maxY, y[i]);
      (o.cells[_ck((x[i] / _cell).floor(), (y[i] / _cell).floor())] ??= []).add(i);
    }
    ts.add(o);
  }
  final covered = List.generate(ts.length, (_) => <List<double>>[]);
  final out = <SegRaw>[];

  for (var r = 0; r < ts.length - 1; r++) {
    final R = ts[r];
    final runs = <_PR>[];
    for (var j = r + 1; j < ts.length; j++) {
      final J = ts[j];
      if (R.maxX + _tol < J.minX || J.maxX + _tol < R.minX || R.maxY + _tol < J.minY || J.maxY + _tol < R.minY) continue;
      final n = R.tr.n;
      final m = List<int>.filled(n, -1);
      var any = false;
      for (var k = 0; k < n; k++) {
        final q = _nearest(J, R.x[k], R.y[k]);
        m[k] = q;
        if (q >= 0) any = true;
      }
      if (!any) continue;
      // close short holes (a bend, a moment of weak GPS)
      var i = 0;
      while (i < n) {
        if (m[i] >= 0) {
          i++;
          continue;
        }
        var e = i;
        while (e < n && m[e] < 0) {
          e++;
        }
        final len = e - i;
        if (i > 0 && e < n && len <= 3 && m[e] >= m[i - 1] && m[e] - m[i - 1] <= 40) {
          for (var q = 0; q < len; q++) {
            m[i + q] = m[i - 1] + ((m[e] - m[i - 1]) * (q + 1) / (len + 1)).round();
          }
        }
        i = e;
      }
      var s = -1;
      for (var k = 0; k <= n; k++) {
        final ok = k < n && m[k] >= 0 && (s < 0 || (m[k] >= m[k - 1] && m[k] - m[k - 1] <= 25));
        if (ok) {
          if (s < 0) s = k;
        } else {
          if (s >= 0) {
            final k1 = k - 1;
            final lr = R.tr.dist[k1] - R.tr.dist[s];
            final lj = J.tr.dist[m[k1]] - J.tr.dist[m[s]];
            if (lr >= _minLen && lj / lr > 0.75 && lj / lr < 1.33) runs.add(_PR(j, s, k1, m));
          }
          s = -1;
          if (k < n && m[k] >= 0) s = k;
        }
      }
    }
    if (runs.isEmpty) continue;
    runs.sort((a, b) => (R.tr.dist[b.k1] - R.tr.dist[b.k0]).compareTo(R.tr.dist[a.k1] - R.tr.dist[a.k0]));
    final used = List<bool>.filled(runs.length, false);
    for (var si = 0; si < runs.length; si++) {
      if (used[si]) continue;
      used[si] = true;
      var g0 = runs[si].k0, g1 = runs[si].k1;
      final mem = <_PR>[runs[si]];
      for (var oi = si + 1; oi < runs.length; oi++) {
        if (used[oi]) continue;
        final o = runs[oi];
        final n0 = math.max(g0, o.k0), n1 = math.min(g1, o.k1);
        if (n1 <= n0) continue;
        if (R.tr.dist[n1] - R.tr.dist[n0] >= _minLen) {
          used[oi] = true;
          g0 = n0;
          g1 = n1;
          mem.add(o);
        }
      }
      final d0 = R.tr.dist[g0], d1 = R.tr.dist[g1];
      final len = d1 - d0;
      if (len < _minLen) continue;
      // already found through a newer workout?
      var cov = 0.0;
      for (final c in covered[r]) {
        final a = math.max(d0, c[0]), b = math.min(d1, c[1]);
        if (b > a) cov += b - a;
      }
      if (cov / len >= 0.6) continue;
      covered[r].add([d0, d1]);
      final tt = <int>[order[r]], a0 = <int>[g0], a1 = <int>[g1];
      for (final o in mem) {
        final x0 = o.m[g0], x1 = o.m[g1];
        if (x1 <= x0) continue;
        covered[o.j].add([ts[o.j].tr.dist[x0], ts[o.j].tr.dist[x1]]);
        tt.add(order[o.j]);
        a0.add(x0);
        a1.add(x1);
      }
      if (tt.length < 2) continue;
      out.add(SegRaw(tt, a0, a1, len, R.tr.startMs));
    }
  }
  out.sort((a, b) {
    final c = b.t.length.compareTo(a.t.length);
    return c != 0 ? c : b.refLen.compareTo(a.refLen);
  });
  return out;
}

/// Figures of one workout on a stretch.
class SegStat {
  final double dist, time, stops, hr; // m, s, s standing (below 0.7 m/s), bpm
  const SegStat(this.dist, this.time, this.stops, this.hr);
  double get pace => dist > 0 ? time / (dist / 1000) : 0; // s/km
}

SegStat segStat(SegTrack t, int a0, int a1) {
  final dist = t.dist[a1] - t.dist[a0];
  final time = t.t[a1] - t.t[a0];
  var stops = 0.0, hs = 0.0, hw = 0.0;
  for (var i = a0 + 1; i <= a1; i++) {
    final dt = t.t[i] - t.t[i - 1];
    if (dt <= 0) continue;
    if ((t.dist[i] - t.dist[i - 1]) / dt < 0.7) stops += dt;
    if (t.hr[i] > 0) {
      hs += t.hr[i] * dt;
      hw += dt;
    }
  }
  return SegStat(dist, time, stops, hw > 0 ? hs / hw : 0);
}

/// Where the parts of the stretch end, as shares of its length: 200 m parts up to 1600 m
/// (what is left under 200 m joins the last part), 8 equal parts beyond.
List<double> partFractions(double refLen) {
  if (refLen <= 1600) {
    final n = math.max(1, (refLen / 200).floor());
    return [for (var i = 0; i < n; i++) i * 200 / refLen, 1.0];
  }
  return [for (var i = 0; i <= 8; i++) i / 8];
}

/// Time (s) and heart rate of each part of a stretch of a workout; its own distance is divided
/// in the same shares as the reference's.
List<SegStat> segParts(SegTrack t, int a0, int a1, List<double> fr) {
  final d0 = t.dist[a0], total = t.dist[a1] - d0;
  int idxAt(double d) {
    var lo = a0, hi = a1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (t.dist[mid] < d) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  double timeAt(double d) {
    final i = idxAt(d);
    if (i <= a0) return t.t[a0];
    final dd = t.dist[i] - t.dist[i - 1];
    if (dd <= 0) return t.t[i];
    return t.t[i - 1] + (t.t[i] - t.t[i - 1]) * ((d - t.dist[i - 1]) / dd);
  }

  final out = <SegStat>[];
  for (var p = 0; p + 1 < fr.length; p++) {
    final b0 = d0 + fr[p] * total, b1 = d0 + fr[p + 1] * total;
    final i0 = idxAt(b0), i1 = idxAt(b1);
    var hs = 0.0, hw = 0.0, stops = 0.0;
    for (var i = i0 + 1; i <= i1 && i <= a1; i++) {
      final dt = t.t[i] - t.t[i - 1];
      if (dt <= 0) continue;
      if ((t.dist[i] - t.dist[i - 1]) / dt < 0.7) stops += dt;
      if (t.hr[i] > 0) {
        hs += t.hr[i] * dt;
        hw += dt;
      }
    }
    out.add(SegStat(b1 - b0, timeAt(b1) - timeAt(b0), stops, hw > 0 ? hs / hw : 0));
  }
  return out;
}
