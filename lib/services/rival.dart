import 'dart:math' as math;
import 'dart:typed_data';

import 'package:latlong2/latlong.dart';

import 'segments.dart';

/// An older workout beside the open one, on a stretch that both have run. Both start it together:
/// what was before (another start, a stop at the spring, more loops) does not count.
class Rival {
  final DateTime day;

  /// The same places in both: seconds of the open workout and of the older one, in the order of the way.
  final Float64List mine, its;

  /// What the older one had there: min/km and beats per minute (NaN: none).
  final Float64List pace, hr;
  final SegTrack _r;

  Rival._(this.day, this.mine, this.its, this.pace, this.hr, this._r);

  double get t0 => mine.first;
  double get t1 => mine.last;
  bool at(double? t) => t != null && t >= t0 && t <= t1;

  /// [a0]..[a1] of the open workout [a] are the same way as [b0]..[b1] of the older one [b].
  static Rival? of(SegTrack a, int a0, int a1, SegTrack b, int b0, int b1) {
    if (a1 - a0 < 2 || b1 - b0 < 2) return null;
    final kx = 111320 * math.cos(a.lat[a0] * math.pi / 180), n = a1 - a0 + 1;
    final mine = Float64List(n), its = Float64List(n), pace = Float64List(n), hr = Float64List(n);
    var at = b0 + 0.0; // the place on the way of the older one, points and their parts
    for (var k = 0; k < n; k++) {
      final i = a0 + k;
      if (k == n - 1) {
        at = math.max(at, b1 + 0.0);
      } else if (k > 0) {
        var best = at, bd = double.infinity;
        for (var q = at.floor(); q < math.min(b1, at.floor() + 12); q++) {
          // the nearest place between two points
          final x0 = (b.lon[q] - a.lon[i]) * kx, y0 = (b.lat[q] - a.lat[i]) * 111320;
          final dx = (b.lon[q + 1] - b.lon[q]) * kx, dy = (b.lat[q + 1] - b.lat[q]) * 111320, l = dx * dx + dy * dy;
          final u = l == 0 ? 0.0 : (-(x0 * dx + y0 * dy) / l).clamp(0.0, 1.0);
          final x = x0 + dx * u, y = y0 + dy * u, d = x * x + y * y;
          if (q + u >= at && d < bd - 1e-9) {
            bd = d;
            best = q + u;
          }
        }
        at = best;
      }
      final q = at.floor().clamp(b0, b1 - 1), u = at - q;
      mine[k] = a.t[i];
      its[k] = b.t[q] + (b.t[q + 1] - b.t[q]) * u;
      // over about 60 m
      final p0 = math.max(0, q - 3), p1 = math.min(b.n - 1, q + 3), way = b.dist[p1] - b.dist[p0];
      pace[k] = way > 0 ? (b.t[p1] - b.t[p0]) / 60 / (way / 1000) : double.nan;
      final h = u < .5 ? b.hr[q] : b.hr[q + 1];
      hr[k] = h > 0 ? h : double.nan;
    }
    return Rival._(DateTime.fromMillisecondsSinceEpoch(b.startMs), mine, its, pace, hr, b);
  }

  static int _before(Float64List l, double v) {
    var lo = 0, hi = l.length - 1;
    while (lo < hi) {
      final m = (lo + hi + 1) >> 1;
      l[m] <= v ? lo = m : hi = m - 1;
    }
    return math.min(lo, l.length - 2);
  }

  /// The index of the place at the second [t] of the open workout.
  int index(double t) {
    final k = _before(mine, t);
    return t - mine[k] < mine[k + 1] - t ? k : k + 1;
  }

  /// Seconds the older one is ahead at this place: above zero, the open workout is behind.
  double behind(double t) {
    final k = _before(mine, t), w = mine[k + 1] - mine[k], u = w > 0 ? ((t - mine[k]) / w).clamp(0.0, 1.0) : 0.0;
    return (t - t0) - (its[k] + (its[k + 1] - its[k]) * u - its.first);
  }

  /// Where the older one was after as many seconds from the beginning of the stretch, which way it
  /// went (to this place) and its pace, min/km.
  (LatLng, LatLng, double) ghost(double t) {
    final v = its.first + t - t0, k = _before(_r.t, v), w = _r.t[k + 1] - _r.t[k];
    final u = w > 0 ? ((v - _r.t[k]) / w).clamp(0.0, 1.0) : 0.0, way = _r.dist[k + 1] - _r.dist[k];
    final to = math.min(k + 2, _r.n - 1);
    return (
      LatLng(_r.lat[k] + (_r.lat[k + 1] - _r.lat[k]) * u, _r.lon[k] + (_r.lon[k + 1] - _r.lon[k]) * u),
      LatLng(_r.lat[to], _r.lon[to]),
      way > 0 && v <= _r.t.last ? w / 60 / (way / 1000) : double.infinity,
    );
  }
}
