import 'dart:math' as math;
import 'dart:typed_data';

import 'series_processor.dart';

/// One time round the same way. A loop left early or joined on the way is not [whole]: it covers
/// the stretch from [from] to [to] metres of the way.
class Loop {
  final double t0, t1; // real elapsed seconds
  final double from, to; // metres from the place where the loops begin
  final bool whole;
  const Loop(this.t0, this.t1, this.from, this.to, this.whole);

  double get seconds => t1 - t0;
}

/// Real loops of a workout, found by its track, whatever laps the watch has made: a place that is
/// passed again and again in the same direction, with the same way between.
class Loops {
  static const _step = 10.0; // m between the points looked at
  static const _near = 25.0; // m: the same place
  static const _shortest = 400.0, _longest = 12000.0;

  /// Repeats there and back on a short stretch: from this long, and three of them at least, so
  /// that a walk to and fro is not taken for them.
  static const _repeat = 150.0;
  static const _slowest = .8; // m/s: slower is GPS wandering round a person who stands or sits
  static const _probes = 40; // places where two loops are compared

  final double length; // m, the middle one of the whole loops
  final List<Loop> all; // in time order
  const Loops(this.length, this.all);

  static const none = Loops(0, []);

  double get t0 => all.first.t0;
  double get t1 => all.last.t1;

  /// Every group of loops of a workout, in time order.
  static List<Loops> groups(ProcessedSeries s) {
    final out = <Loops>[];
    void look(double step, double least, double most, int times) {
      for (var k = 0; k < 6; k++) {
        final l = of(s, step: step, least: least, most: most, times: times, taken: out);
        if (l.all.isEmpty) return;
        out.add(l);
      }
    }

    // the short ones first: two strides in a row would do for one longer loop
    look(5, _repeat, _shortest, 3);
    look(_step, _shortest, _longest, 2);
    return out..sort((a, b) => a.t0.compareTo(b.t0));
  }

  static Loops of(ProcessedSeries s,
      {double step = _step,
      double least = _shortest,
      double most = _longest,
      int times = 2,
      List<Loops> taken = const []}) {
    // points every 10 m, in metres on the plane
    final xs = <double>[], ys = <double>[], ts = <double>[], ds = <double>[];
    double? lat0, lon0, kx, px, py, pt, pd;
    var next = 0.0;
    for (var i = 0; i < s.t.length; i++) {
      final la = s.lat[i], lo = s.lon[i], d = s.dist[i];
      if (la == null || lo == null || !d.isFinite) continue;
      if (lat0 == null) {
        lat0 = la;
        lon0 = lo;
        kx = 111320 * math.cos(la * math.pi / 180);
        next = d;
      }
      final x = (lo - lon0!) * kx!, y = (la - lat0) * 111320;
      if (pd != null && d > pd) {
        while (next <= d) {
          final u = ((next - pd) / (d - pd)).clamp(0.0, 1.0);
          xs.add(px! + (x - px) * u);
          ys.add(py! + (y - py) * u);
          ts.add(pt! + (s.t[i] - pt) * u);
          ds.add(next);
          next += step;
        }
      }
      if (pd == null || d >= pd) {
        px = x;
        py = y;
        pt = s.t[i];
        pd = d;
      }
    }
    final n = xs.length;
    if (n < times * least / step) return none;
    final X = Float64List.fromList(xs), Y = Float64List.fromList(ys);
    final hx = Float64List(n), hy = Float64List(n);
    for (var i = 0; i < n; i++) {
      final a = math.max(i - 3, 0), b = math.min(i + 3, n - 1);
      final dx = X[b] - X[a], dy = Y[b] - Y[a], h = math.sqrt(dx * dx + dy * dy) + 1e-9;
      hx[i] = dx / h;
      hy[i] = dy / h;
    }

    // how far apart two loops of p..p+a and q..q+b points are, on the average; null: too far
    bool alike(int p, int a, int q, int b) {
      if ((a - b).abs() > .1 * a) return false;
      var sum = 0.0;
      var off = 0;
      for (var k = 0; k < _probes; k++) {
        final u = k / (_probes - 1);
        final i = p + (u * a).toInt(), j = q + (u * b).toInt();
        final dx = X[i] - X[j], dy = Y[i] - Y[j], e = math.sqrt(dx * dx + dy * dy);
        sum += e;
        if (e > 70) off++;
      }
      return sum / _probes < 35 && off <= _probes ~/ 10;
    }

    final lo = least ~/ step, hi = most ~/ step;
    // points of the groups found before are out of the game
    final free = [for (final t in ts) !taken.any((g) => t > g.t0 && t < g.t1)];
    // is the whole of a..b free
    final busy = List<int>.filled(n + 1, 0);
    for (var i = 0; i < n; i++) {
      busy[i + 1] = busy[i] + (free[i] ? 0 : 1);
    }
    bool clear(int a, int b) => busy[b] == busy[a];
    var best = <(int, int)>[];
    var cover = 0;
    for (var g = 3; g < n - lo; g += 3) {
      if (!free[g]) continue;
      // when the place is passed in the same direction
      final pass = <int>[];
      var at = -1, last = -100;
      var far = double.infinity;
      void done() {
        if (at >= 0 && (pass.isEmpty || at - pass.last >= lo)) pass.add(at);
        at = -1;
        far = double.infinity;
      }

      for (var j = 0; j < n; j++) {
        final dx = X[j] - X[g], dy = Y[j] - Y[g], e = dx * dx + dy * dy;
        if (e >= _near * _near || hx[j] * hx[g] + hy[j] * hy[g] < .5) continue;
        if (j - last > 5) done();
        last = j;
        if (e < far) {
          far = e;
          at = j;
        }
      }
      done();
      final seg = [
        for (var k = 0; k + 1 < pass.length; k++)
          if (pass[k + 1] - pass[k] <= hi &&
              clear(pass[k], pass[k + 1]) &&
              (pass[k + 1] - pass[k]) * step >= _slowest * (ts[pass[k + 1]] - ts[pass[k]])) (pass[k], pass[k + 1])
      ];
      if (seg.length < times) continue;
      for (final r in seg) {
        final same = [
          for (final q in seg)
            if (alike(r.$1, r.$2 - r.$1, q.$1, q.$2 - q.$1)) q
        ];
        if (same.length < times) continue;
        final c = same.fold(0, (a, q) => a + q.$2 - q.$1);
        if (c > cover * 1.01) {
          cover = c;
          best = same;
        }
      }
    }
    if (best.isEmpty) return none;

    final sizes = [for (final q in best) q.$2 - q.$1]..sort();
    final size = sizes[sizes.length ~/ 2];
    final length = size * step;
    final out = [for (final q in best) Loop(ts[q.$1], ts[q.$2], 0, length, true)];
    // before the first and after the last: a loop that was joined on the way or left early
    final (p, e) = best.first;
    final way = e - p;
    int follow(int from, int dir, int Function(int k) onWay) {
      var good = 0, off = 0;
      for (var k = 1; k < size; k++) {
        final i = from + dir * k;
        if (i < 0 || i >= n || !free[i]) break;
        final j = onWay(k);
        final dx = X[i] - X[j], dy = Y[i] - Y[j];
        if (dx * dx + dy * dy < 40 * 40) {
          good = k;
          off = 0;
        } else if (++off > 5) {
          break;
        }
      }
      return good;
    }

    final end = best.last.$2;
    final after = follow(end, 1, (k) => p + (k / size * way).round());
    if (after >= size / 2) out.add(Loop(ts[end], ts[end + after], 0, after * step, false));
    final before = follow(p, -1, (k) => e - (k / size * way).round());
    if (before >= size / 2) out.insert(0, Loop(ts[p - before], ts[p], length - before * step, length, false));
    return Loops(length, out);
  }
}
