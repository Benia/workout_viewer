import 'dart:math' as math;

import '../models/hr_zones.dart';
import '../models/workout_point.dart';
import 'series_processor.dart';

/// Figures for the summary, from the working laps only (no stops, no walking
/// home): time in zones, stride length, efficiency per lap, heart-rate drift.
class WorkStats {
  final List<double> zoneSec; // one per HR zone
  final List<double> paceZoneSec; // one per pace zone (running only)
  final double? strideM; // average step length while running
  final List<(int, double)> lapEff; // lap number, metres per heart beat
  final double? driftPct; // how much speed per beat fell in the 2nd half

  const WorkStats(this.zoneSec, this.strideM, this.lapEff, this.driftPct, [this.paceZoneSec = const []]);

  static WorkStats of(ProcessedSeries s, Set<int> excluded, HrZones zones) {
    final b = zones.bands;
    bool working(double t) {
      for (final l in s.laps) {
        if (t >= l.startSec && t < l.endSec) return !excluded.contains(l.index);
      }
      return true;
    }

    final zoneSec = List<double>.filled(zones.count, 0);
    final paceZoneSec = List<double>.filled(zones.paceCount, 0);
    var strideSum = 0.0, strideT = 0.0;
    // running samples for the drift: time, grade-adjusted speed, hr
    final runT = <double>[], runV = <double>[], runH = <double>[], runDt = <double>[];
    for (var i = 1; i < s.length; i++) {
      final dt = s.t[i] - s.t[i - 1];
      if (dt <= 0 || dt > 30 || !working(s.t[i])) continue;
      final h = s.hr[i];
      if (!h.isNaN && b.isNotEmpty) zoneSec[zones.zoneOf(h)] += dt;
      final p = s.paceMin[i];
      if (!p.isFinite || p <= 0 || p >= 10) continue; // running only
      paceZoneSec[zones.paceZoneOf(p)] += dt;
      final v = 1000 / (p * 60); // m/s
      final c = s.cad[i];
      if (!c.isNaN && c > 100) {
        strideSum += v * 60 / c * dt;
        strideT += dt;
      }
      if (!h.isNaN && h > 60) {
        // grade over ±10 s: uphill costs about 3.3 % more per 1 % of grade
        final ia = s.indexNearTime(s.t[i] - 10), ib = s.indexNearTime(s.t[i] + 10);
        final dd = s.dist[ib] - s.dist[ia];
        final g = dd > 5 ? ((s.ele[ib] - s.ele[ia]) / dd).clamp(-0.15, 0.15) : 0.0;
        runT.add(s.t[i]);
        runV.add(v * (1 + 3.3 * g));
        runH.add(h);
        runDt.add(dt);
      }
    }

    double? drift;
    final total = runDt.fold(0.0, (a, x) => a + x);
    if (total >= 20 * 60) {
      var acc = 0.0, v1 = 0.0, h1 = 0.0, v2 = 0.0, h2 = 0.0;
      for (var k = 0; k < runT.length; k++) {
        final first = acc < total / 2;
        acc += runDt[k];
        if (first) {
          v1 += runV[k] * runDt[k];
          h1 += runH[k] * runDt[k];
        } else {
          v2 += runV[k] * runDt[k];
          h2 += runH[k] * runDt[k];
        }
      }
      if (h1 > 0 && h2 > 0 && v1 > 0) {
        final e1 = v1 / h1, e2 = v2 / h2;
        drift = (e1 - e2) / e1 * 100;
      }
    }

    final lapEff = <(int, double)>[];
    for (final l in s.laps) {
      if (excluded.contains(l.index)) continue;
      final hr = l.avgHr;
      if (hr == null || hr <= 0 || l.timeSec <= 30 || l.distanceM <= 50) continue;
      lapEff.add((l.index, l.distanceM / l.timeSec * 60 / hr));
    }

    return WorkStats(zoneSec, strideT > 60 ? strideSum / strideT : null, lapEff,
        drift == null ? null : math.max(-50.0, math.min(50.0, drift)), paceZoneSec);
  }
}

/// Totals for the window of a workout: the watch's own where the file has them, else counted.
class InfoTotals {
  final double moving; // seconds without the pauses
  final double? pace; // min/km over [moving]
  final double? avgHr, maxHr, up, kcal;
  final int? effect; // see [WorkoutData.totals]
  const InfoTotals({required this.moving, this.pace, this.avgHr, this.maxHr, this.up, this.kcal, this.effect});

  static InfoTotals of(WorkoutData d, ProcessedSeries s) {
    final g = d.totals;
    final still = s.pauses.fold(0.0, (a, p) => a + p.len);
    final moving = math.min(g['timer'] ?? math.max(0.0, d.durationSec - still), d.durationSec);
    var sum = 0.0, sec = 0.0, hi = 0.0;
    for (var i = 0; i < s.t.length; i++) {
      final v = s.hr[i];
      if (!v.isFinite) continue;
      final dt = i + 1 < s.t.length ? math.min(s.t[i + 1] - s.t[i], 30.0) : 0.0;
      sum += v * dt;
      sec += dt;
      hi = math.max(hi, v);
    }
    final km = d.totalDistanceM / 1000;
    final ups = [for (final l in s.laps) l.ascentM];
    return InfoTotals(
      moving: moving,
      pace: km > .05 && moving > 0 ? moving / 60 / km : null,
      avgHr: g['avgHr'] ?? (sec > 0 ? sum / sec : null),
      maxHr: g['maxHr'] ?? (hi > 0 ? hi : null),
      up: g['up'] ?? (ups.isNotEmpty && ups.every((v) => v != null) ? ups.fold(0.0, (a, v) => a! + v!) : null),
      kcal: g['kcal'],
      effect: g['effect']?.round(),
    );
  }
}
