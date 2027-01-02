import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'faults.dart';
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

/// Two files with the same start: as long as each other (within 5 %), so one workout; not known: yes.
bool sameWay(double? a, double? b) =>
    a == null || b == null || (a - b).abs() <= math.max(.02, .05 * math.max(a, b));

/// Thins the points of a workout to one per 10 m and writes them as JSON; null without a usable GPS track.
String? trackJson(WorkoutData d) {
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
      return trackJson(d);
    });

/// Cache of the thinned routes (one small file per workout) and the search itself.
class SegService {
  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/segtracks');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static const _noTrack = '{"n":0,"v":2}';

  static String keyOf(FolderFile f) => '${f.uri}|${f.modified.millisecondsSinceEpoch}';

  static String _name(String key) => md5.convert(utf8.encode(key)).toString();

  /// The workout was looked into, with a track or without one.
  static Future<bool> known(FolderFile f) async => File('${(await _dir()).path}/${_name(keyOf(f))}.json').exists();

  /// Path of the cached route of the workout (made on the first call); null if it has no track.
  static Future<String?> ensure(FolderFile f) async {
    final dir = await _dir();
    final cache = File('${dir.path}/${_name(keyOf(f))}.json');
    if (await cache.exists()) {
      if (await cache.length() >= 20) return cache.path;
      // up to build 83 a workout read by two searches at once was marked as one without a track:
      // such marks are checked once more
      if (await cache.readAsString() == _noTrack) return null;
    }
    String? local;
    String? json;
    try {
      local = await FolderStore.read(f, own: true);
      if (local != null) json = await _extract(local);
    } catch (e) {
      Faults.add('stretches', e);
    }
    if (local != null) {
      try {
        await File(local).delete();
      } catch (_) {}
    }
    if (local == null) return null; // not read: another time
    await cache.writeAsString(json ?? _noTrack);
    return json == null ? null : cache.path;
  }

  /// What is kept of the workout as it is; null when nothing is.
  static Future<String?> kept(FolderFile f) async {
    final c = File('${(await _dir()).path}/${_name(keyOf(f))}.json');
    return await c.exists() ? c.readAsString() : null;
  }

  /// Keeps the route [json] (null: no track) of the workout; the path of it.
  static Future<String?> keep(FolderFile f, String? json) async {
    final c = File('${(await _dir()).path}/${_name(keyOf(f))}.json');
    await c.writeAsString(json ?? _noTrack);
    return json == null ? null : c.path;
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
    } catch (e) {
      Faults.add('stretches', e);
      return null;
    }
  }

  /// All common stretches of the given cached routes (newest first in the result's order of use).
  static Future<List<SegRaw>> find(List<String> paths) => Isolate.run(() async {
        final trs = <SegTrack>[];
        final idx = <int>[]; // index in [paths]
        final seen = <int, List<double>>{}; // the minute of the start: metres
        for (var i = 0; i < paths.length; i++) {
          final t = SegTrack.fromJson(await File(paths[i]).readAsString());
          if (t == null) continue;
          // a copy of a workout that is there already: another file, the same minute of the start, as long
          final there = seen[t.startMs ~/ 60000] ??= [];
          if (t.startMs == 0 || !there.any((m) => sameWay(m, t.dist.last))) {
            there.add(t.dist.last);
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
  final Float64List ux, uy; // the way it goes there, of length 1
  final Map<int, List<int>> cells = {};
  double minX = 1e18, maxX = -1e18, minY = 1e18, maxY = -1e18;
  _T(this.tr, this.x, this.y)
      : ux = Float64List(tr.n),
        uy = Float64List(tr.n);

  void ways() {
    for (var i = 0; i < tr.n; i++) {
      final a = math.max(0, i - 2), b = math.min(tr.n - 1, i + 2);
      final dx = x[b] - x[a], dy = y[b] - y[a], l = math.sqrt(dx * dx + dy * dy);
      if (l > 0) {
        ux[i] = dx / l;
        uy[i] = dy / l;
      }
    }
  }
}

const double _cell = 18, _tol = 18, _minLen = 300;

int _ck(int cx, int cy) => cx * 4000037 + cy;

/// The points of [j] near a place that go the way ([ux], [uy]): of every time the route passes it, the
/// nearest one, in the order of the route.
final _near = <int>[];
List<int> _passes(_T j, double px, double py, double ux, double uy) {
  final cx = (px / _cell).floor(), cy = (py / _cell).floor();
  _near.clear();
  for (var a = cx - 1; a <= cx + 1; a++) {
    for (var b = cy - 1; b <= cy + 1; b++) {
      final l = j.cells[_ck(a, b)];
      if (l == null) continue;
      for (final i in l) {
        final dx = j.x[i] - px, dy = j.y[i] - py;
        if (dx * dx + dy * dy > _tol * _tol || j.ux[i] * ux + j.uy[i] * uy < 0) continue;
        // few of them, nearly in order already
        var k = _near.length;
        _near.add(i);
        while (k > 0 && _near[k - 1] > i) {
          _near[k] = _near[k - 1];
          k--;
        }
        _near[k] = i;
      }
    }
  }
  if (_near.isEmpty) return const [];
  final out = <int>[];
  var last = -100;
  var bd = 0.0;
  for (final i in _near) {
    final dx = j.x[i] - px, dy = j.y[i] - py;
    final d = dx * dx + dy * dy;
    if (i - last > 4) {
      out.add(i);
      bd = d;
    } else if (d <= bd) {
      out.last = i;
      bd = d;
    }
    last = i;
  }
  return out;
}

/// Where the route of [b] goes along with that of [a], the same way, 300 m or more. Each pass of a
/// place is followed on its own: on loops run several times the nearest points alone would jump from
/// one loop to another.
List<_PR> _along(_T a, _T b, int j) {
  final n = a.tr.n, done = <_PR>[];
  var live = <_PR>[];
  void end(_PR r) {
    final la = a.tr.dist[r.k1] - a.tr.dist[r.k0], lb = b.tr.dist[r.m.last] - b.tr.dist[r.m.first];
    if (la < _minLen) return;
    if (lb / la > 0.75 && lb / la < 1.33) {
      done.add(r);
      return;
    }
    // one of them went round somewhere (a block, a loop more) and came back to the way: what is before
    // that and what is after it are two stretches
    var at = r.k0, most = 0.0;
    final w = math.min(4, r.k1 - r.k0);
    for (var k = r.k0; k + w <= r.k1; k++) {
      final more = ((b.tr.dist[r.at(k + w)] - b.tr.dist[r.at(k)]) - (a.tr.dist[k + w] - a.tr.dist[k])).abs();
      if (more > most) {
        most = more;
        at = k;
      }
    }
    if (most < 60) return;
    end(_PR(j, r.k0, at, r.m.sublist(0, at - r.k0 + 1)));
    end(_PR(j, at + w, r.k1, r.m.sublist(at + w - r.k0)));
  }

  for (var k = 0; k < n; k++) {
    final near = _passes(b, a.x[k], a.y[k], a.ux[k], a.uy[k]);
    if (near.isEmpty && live.isEmpty) continue;
    final next = <_PR>[];
    var taken = 0; // bits of [near]
    // the longest goes on first: they stand in the order of their beginnings
    for (final r in live) {
      var best = -1;
      final hole = k - r.k1, last = r.m.last;
      for (var i = 0; i < near.length; i++) {
        final q = near[i];
        if (q < last || q - last > 25 * hole || taken & (1 << i) != 0) continue;
        if (best < 0 || (q - last - hole).abs() < (near[best] - last - hole).abs()) best = i;
      }
      if (best >= 0) {
        taken |= 1 << best;
        // a short hole (a bend, a moment of weak GPS) is closed
        for (var h = 1; h < hole; h++) {
          r.m.add(last + ((near[best] - last) * h / hole).round());
        }
        r.m.add(near[best]);
        r.k1 = k;
        next.add(r);
      } else if (hole <= 3) {
        next.add(r);
      } else {
        end(r);
      }
    }
    for (var i = 0; i < near.length; i++) {
      if (taken & (1 << i) == 0) next.add(_PR(j, k, k, [near[i]]));
    }
    live = next;
  }
  live.forEach(end);

  // one and the same stretch of [a]: the pass that is clearly the longest, otherwise the one at about
  // the same distance from the start
  double len(_PR r) => a.tr.dist[r.k1] - a.tr.dist[r.k0];
  double off(_PR r) => (a.tr.dist[r.k0] - b.tr.dist[r.m.first]).abs();
  bool better(_PR p, _PR q) => len(p) > len(q) * 1.1 || (len(p) > len(q) / 1.1 && off(p) < off(q));
  return [
    for (final r in done)
      if (!done.any((o) {
        if (identical(o, r)) return false;
        final both = a.tr.dist[math.max(r.k0, math.min(r.k1, o.k1))] - a.tr.dist[math.min(r.k1, math.max(r.k0, o.k0))];
        return both >= .8 * len(r) && better(o, r);
      }))
        r
  ];
}

/// The points [k0]..[k1] of the reference and, for each, the point of the workout [j].
class _PR {
  final int j, k0;
  int k1;
  final List<int> m;
  _PR(this.j, this.k0, this.k1, this.m);

  int at(int k) => m[k - k0];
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
    ts.add(o..ways());
  }
  final covered = List.generate(ts.length, (_) => <List<double>>[]);
  final out = <SegRaw>[];
  final met = <int>{}; // pairs of workouts that are together in some stretch
  final n = ts.length;

  for (var r = 0; r < ts.length - 1; r++) {
    final R = ts[r];
    final runs = <_PR>[];
    for (var j = r + 1; j < ts.length; j++) {
      final J = ts[j];
      if (R.maxX + _tol < J.minX || J.maxX + _tol < R.minX || R.maxY + _tol < J.minY || J.maxY + _tol < R.minY) continue;
      runs.addAll(_along(R, J, j));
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
        if (mem.any((e) => e.j == o.j)) continue; // one pass of a workout in a stretch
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
      // (but not when a workout would be left without any stretch in common with this one)
      if (cov / len >= 0.6 && mem.every((o) => met.contains(r * n + o.j))) continue;
      covered[r].add([d0, d1]);
      final who = <int>[r];
      final tt = <int>[order[r]], a0 = <int>[g0], a1 = <int>[g1];
      for (final o in mem) {
        final x0 = o.at(g0), x1 = o.at(g1);
        if (x1 <= x0) continue;
        covered[o.j].add([ts[o.j].tr.dist[x0], ts[o.j].tr.dist[x1]]);
        who.add(o.j);
        tt.add(order[o.j]);
        a0.add(x0);
        a1.add(x1);
      }
      if (tt.length < 2) continue;
      for (final a in who) {
        for (final b in who) {
          met.add(a * n + b);
        }
      }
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
