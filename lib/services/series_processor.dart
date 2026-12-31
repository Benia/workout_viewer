import 'dart:math' as math;

import '../models/workout_point.dart';
import 'loops.dart';

/// Per-lap figures computed from the records inside the lap.
class LapStats {
  final int index; // 1-based
  final double startSec;
  final double endSec;
  final double distanceM;
  final double timeSec;
  final double? avgHr;
  final double? maxHr;
  final double? avgCad;
  final double? ascentM;
  final double? descentM;

  const LapStats({
    required this.index,
    required this.startSec,
    required this.endSec,
    required this.distanceM,
    required this.timeSec,
    this.avgHr,
    this.maxHr,
    this.avgCad,
    this.ascentM,
    this.descentM,
  });

  /// min/km
  double? get pace =>
      distanceM > 20 ? (timeSec / 60.0) / (distanceM / 1000.0) : null;
}

/// Recording pause (watch stopped): real span and its width on the chart.
class Pause {
  final double start;
  final double end;
  final double shown; // seconds of chart width it gets
  const Pause(this.start, this.end, this.shown);
  double get len => end - start;
}

/// A stop (standing, watch running) or a pause (watch stopped) and how the
/// heart rate came down over it.
class Recovery {
  final double start;
  final double end;
  final bool paused; // watch was paused: only HR before and after are known
  final double? hr0; // HR when stopping
  final double? hr30; // 30 s later (stops only)
  final double? hr60; // 60 s later (stops only)
  final double? hrEnd; // when moving on again
  const Recovery(this.start, this.end, this.paused, this.hr0, this.hr30, this.hr60, this.hrEnd);
  double get len => end - start;
}

/// Smoothed series ready for painting.
class ProcessedSeries {
  final List<double> t;
  final List<double> hr; // NaN where missing
  final List<double> paceMin; // NaN where missing
  final List<double> cad; // NaN where missing
  final List<double> ele;
  final List<double> dist;
  final List<double?> power;

  /// Power with NaN for missing samples (what the chart lines take).
  late final List<double> pow = power.map((e) => e ?? double.nan).toList();
  bool get hasPower => power.any((e) => e != null && e > 0);
  late final bool hasCadence = cad.any((e) => e.isFinite);
  late final bool hasEffAny = eff.any((e) => e.isFinite);

  /// Indices of the peaks and troughs.
  late final Set<int> hrExtSet = {for (final e in hrExt) e.abs() - 1};
  late final Set<int> paceExtSet = {for (final e in paceExt) e.abs() - 1};

  /// Lowest and highest ground for the chart; a flat one gets a range of its own.
  late final (double, double) eleRange = () {
    var lo = double.infinity, hi = -double.infinity;
    for (final e in ele) {
      if (e < lo) lo = e;
      if (e > hi) hi = e;
    }
    if (lo.isFinite && hi - lo >= 1) return (lo, hi);
    lo = (lo.isFinite ? lo : 0) - 5;
    return (lo, lo + 10);
  }();

  /// Slope of the ground, %, over 25 m of the way on each side (up +, down -).
  late final List<double> slope = _slope();
  List<double> _slope() {
    final n = dist.length;
    final out = List<double>.filled(n, 0);
    var l = 0, r = 0;
    for (var i = 0; i < n; i++) {
      while (l < i && dist[i] - dist[l + 1] >= 25) {
        l++;
      }
      if (r < i) r = i;
      while (r < n - 1 && dist[r] - dist[i] < 25) {
        r++;
      }
      final d = dist[r] - dist[l], e = ele[r] - ele[l];
      if (d >= 10 && e.isFinite) out[i] = e / d * 100;
    }
    return out;
  }

  final List<double?> lat;
  final List<double?> lon;
  final List<double> hrRaw; // NaN where missing
  final List<double> cadRaw;
  final List<LapStats> laps;
  final bool lapsFromDevice;
  /// Local extrema: +(i+1) = peak, -(i+1) = trough.
  final List<int> hrExt;
  final List<int> paceExt;
  /// Long pauses, squeezed to [Pause.shown] seconds on the chart.
  final List<Pause> pauses;
  /// Metres per heartbeat (speed / HR), smoothed; NaN where missing.
  final List<double> eff;
  /// Stops and pauses with heart-rate recovery.
  final List<Recovery> recoveries;

  ProcessedSeries({
    required this.t,
    required this.hr,
    required this.paceMin,
    required this.cad,
    required this.ele,
    required this.dist,
    required this.power,
    required this.lat,
    required this.lon,
    required this.hrRaw,
    required this.cadRaw,
    required this.laps,
    required this.lapsFromDevice,
    required this.hrExt,
    required this.paceExt,
    this.pauses = const [],
    this.eff = const [],
    this.recoveries = const [],
  });

  /// Real loops, by the track, in groups (found in the background when a file is opened).
  late final List<Loops> loops = Loops.groups(this);

  // ---- chart time ("display" time: pauses squeezed) ------------------------

  /// Real elapsed seconds -> chart seconds.
  /// Chart x by distance instead of time (stops take no room).
  /// One chart unit = [metresPerUnit] metres, so zoom feels the same.
  bool byDistance = false;
  static const metresPerUnit = 3.0;

  double _distAtTime(double time) {
    if (dist.isEmpty) return 0;
    final i = lowerBound(time);
    if (i <= 0) return dist.first;
    if (i >= t.length) return dist.last;
    final a = t[i - 1], b = t[i];
    final u = b > a ? (time - a) / (b - a) : 0.0;
    final da = dist[i - 1].isNaN ? 0.0 : dist[i - 1];
    final db = dist[i].isNaN ? da : dist[i];
    return da + (db - da) * u;
  }

  /// Distance in metres at the real elapsed time [t], whatever the chart axis is.
  double distAt(double t) => _distAtTime(t);

  double toD(double t) {
    if (byDistance) return _distAtTime(t) / metresPerUnit;
    var off = 0.0;
    for (final p in pauses) {
      if (t >= p.end) {
        off += p.len - p.shown;
      } else if (t > p.start) {
        return p.start - off + (t - p.start) * p.shown / p.len;
      } else {
        break;
      }
    }
    return t - off;
  }

  /// Chart seconds -> real elapsed seconds.
  double fromD(double d) {
    if (byDistance) {
      final m = d * metresPerUnit;
      if (dist.isEmpty) return tMin;
      if (m <= dist.first) return tMin;
      if (m >= dist.last) return tMax;
      return timeAtDist(m) ?? tMin;
    }
    var off = 0.0;
    for (final p in pauses) {
      final ds = p.start - off;
      if (d <= ds) break;
      if (d < ds + p.shown) return p.start + (d - ds) * p.len / p.shown;
      off += p.len - p.shown;
    }
    return d + off;
  }

  double get dMin => toD(tMin);
  double get dMax => toD(tMax);

  Pause? pauseAt(double t) {
    for (final p in pauses) {
      if (t > p.start && t < p.end) return p;
    }
    return null;
  }

  /// Figures for any time range [a, b).
  LapStats rangeStats(double a, double b, {int index = 0, Lap? device}) {
    final n = t.length;
    final i0 = math.min(n - 1, lowerBound(a));
    final i1 = math.max(i0, lowerBound(b) - 1);
    double hs = 0, hw = 0, hmax = 0, cs = 0, cw = 0, up = 0, down = 0;
    for (var i = i0; i <= i1 && i < n; i++) {
      final dt = i + 1 < n ? math.min(5.0, t[i + 1] - t[i]) : 1.0;
      final h = hrRaw[i];
      if (!h.isNaN && h > 0) {
        hs += h * dt;
        hw += dt;
        if (h > hmax) hmax = h;
      }
      final c = cadRaw[i];
      if (!c.isNaN && c > 20) {
        cs += c * dt;
        cw += dt;
      }
      if (i > i0) {
        final de = ele[i] - ele[i - 1];
        if (de > 0) {
          up += de;
        } else {
          down -= de;
        }
      }
    }
    final dM = dist[math.min(i1 + 1, n - 1)] - dist[i0];
    return LapStats(
      index: index,
      startSec: a,
      endSec: b,
      distanceM: device?.distanceM ?? dM,
      timeSec: device?.timerSec ?? (t[math.min(i1 + 1, n - 1)] - t[i0]),
      avgHr: hw > 0 ? hs / hw : null,
      maxHr: hmax > 0 ? hmax : null,
      avgCad: cw > 0 ? cs / cw : null,
      ascentM: device?.ascentM ?? up,
      descentM: device?.descentM ?? down,
    );
  }

  int get length => t.length;
  double get tMin => t.isEmpty ? 0 : t.first;
  double get tMax => t.isEmpty ? 1 : t.last;

  /// First index with t[i] >= time (binary search).
  int lowerBound(double time) {
    var lo = 0, hi = t.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (t[mid] < time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int indexNearTime(double elapsed) {
    if (t.isEmpty) return 0;
    final i = lowerBound(elapsed);
    if (i <= 0) return 0;
    if (i >= t.length) return t.length - 1;
    return (elapsed - t[i - 1]) <= (t[i] - elapsed) ? i - 1 : i;
  }

  /// Time at a cumulative distance (linear interpolation), or null.
  double? timeAtDist(double meters) {
    if (dist.isEmpty || meters < dist.first || meters > dist.last) return null;
    var lo = 0, hi = dist.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (dist[mid] < meters) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == 0) return t[0];
    final a = dist[lo - 1], b = dist[lo];
    if (b <= a) return t[lo];
    final u = (meters - a) / (b - a);
    return t[lo - 1] + u * (t[lo] - t[lo - 1]);
  }

  LapStats? lapAt(double time) {
    for (final l in laps) {
      if (time >= l.startSec && time < l.endSec) return l;
    }
    return laps.isNotEmpty && time >= laps.last.endSec ? laps.last : null;
  }
}

class SeriesProcessor {
  /// Centered rolling mean over [roll] samples; gaps (null/NaN) stay NaN.
  static List<double> smooth(List<double?> raw, {int roll = 5}) {
    final n = raw.length;
    final out = List<double>.filled(n, double.nan);
    final half = roll ~/ 2;
    for (var i = 0; i < n; i++) {
      final v = raw[i];
      if (v == null || v.isNaN) continue;
      var s = 0.0;
      var c = 0;
      final a = math.max(0, i - half);
      final b = math.min(n - 1, i + half);
      for (var j = a; j <= b; j++) {
        final w = raw[j];
        if (w != null && !w.isNaN) {
          s += w;
          c++;
        }
      }
      out[i] = s / c;
    }
    return out;
  }

  static List<double> _fill(List<double?> raw) {
    final n = raw.length;
    final out = List<double>.filled(n, 0);
    double? last;
    for (var i = 0; i < n; i++) {
      if (raw[i] != null && !raw[i]!.isNaN) last = raw[i];
      out[i] = last ?? double.nan;
    }
    // back-fill the head
    final first = out.indexWhere((v) => !v.isNaN);
    for (var i = 0; i < n; i++) {
      if (!out[i].isNaN) break;
      out[i] = first >= 0 ? out[first] : 0;
    }
    return out;
  }

  /// Rolling windows (samples) for HR and pace per smoothing level 0..4.
  static const hrRoll = [1, 3, 7, 15, 25];
  static const paceRoll = [3, 9, 15, 25, 41];

  static ProcessedSeries process(WorkoutData data, {int smoothing = 1}) {
    final lvl = smoothing.clamp(0, 4);
    final pts = data.points;
    final n = pts.length;
    final t = pts.map((p) => p.elapsedSec).toList();

    final hr = smooth(pts.map((p) => p.hr).toList(), roll: hrRoll[lvl]);
    // a ride goes up to 80 km/h (0:45 min/km); a run is cut at 2:30 min/km
    final bike = data.sport == 2;
    final pace = smooth(
        pts.map((p) {
          final v = p.paceMinPerKm;
          return v == null ? null : v.clamp(bike ? 0.75 : 2.5, 20.0).toDouble();
        }).toList(),
        roll: paceRoll[lvl]);
    final cad = smooth(
        pts.map((p) {
          // the file stores revolutions; the parser doubles them for running steps
          final c = bike && p.cadenceSpm != null ? p.cadenceSpm! / 2 : p.cadenceSpm;
          return (c == null || c < (bike ? 10 : 20)) ? null : c;
        }).toList(),
        roll: 5);
    final ele = smooth(_fill(pts.map((p) => p.elevationM).toList()), roll: 9);
    final dist = _fill(pts.map((p) => p.distanceM).toList());

    final lapsFromDevice = data.laps.isNotEmpty;
    final ranges = lapsFromDevice ? _contiguous(data.laps, t) : _kmSplits(t, dist);

    final hrRaw = pts.map((p) => p.hr ?? double.nan).toList();
    final cadRaw = pts.map((p) => p.cadenceSpm == null ? double.nan : (bike ? p.cadenceSpm! / 2 : p.cadenceSpm!)).toList();

    final out = ProcessedSeries(
      t: t,
      hr: hr,
      paceMin: pace,
      cad: cad,
      ele: ele,
      dist: dist,
      power: pts.map((p) => p.powerW).toList(),
      lat: pts.map((p) => p.lat).toList(),
      lon: pts.map((p) => p.lon).toList(),
      hrRaw: hrRaw,
      cadRaw: cadRaw,
      laps: <LapStats>[],
      lapsFromDevice: lapsFromDevice,
      pauses: _pauses(t),
      eff: smooth(
          [
            for (final p in pts)
              (p.speedMps == null || p.hr == null || p.hr! < 60 || p.speedMps! < 0.8)
                  ? null
                  : p.speedMps! * 60 / p.hr!
          ],
          roll: 31),
      recoveries: _recoveries(pts, t),
      hrExt: extrema(hr, t, win: 25, prom: 5),
      paceExt: extrema(pace, t, win: 25, prom: 0.4),
    );
    for (var k = 0; k < ranges.length; k++) {
      final r = ranges[k];
      if (_lower(t, r.startSec) >= n) continue;
      out.laps.add(out.rangeStats(r.startSec, r.endSec,
          index: out.laps.length + 1, device: lapsFromDevice ? r : null));
    }
    return out;
  }

  /// Stops (speed under 0.5 m/s for 15 s or more, watch still recording)
  /// and pauses (gaps over 30 s), with heart rate before / during / after.
  static List<Recovery> _recoveries(List<WorkoutPoint> pts, List<double> t) {
    final n = pts.length;
    final out = <Recovery>[];
    double? hrBefore(int i) {
      double? m;
      for (var j = i; j >= 0 && t[i] - t[j] <= 5; j--) {
        final h = pts[j].hr;
        if (h != null && (m == null || h > m)) m = h;
      }
      return m;
    }

    double? hrAt(double time, int from) {
      for (var j = from; j < n; j++) {
        if (t[j] >= time) return pts[j].hr;
      }
      return null;
    }

    var i = 1;
    while (i < n) {
      // pause: gap in the records
      if (t[i] - t[i - 1] > 30) {
        out.add(Recovery(t[i - 1], t[i], true, hrBefore(i - 1), null, null, pts[i].hr));
        i++;
        continue;
      }
      // stop: standing while recording
      final sp = pts[i].speedMps;
      if (sp != null && sp < 0.5) {
        var j = i;
        while (j + 1 < n &&
            (pts[j + 1].speedMps ?? 0) < 0.5 &&
            t[j + 1] - t[j] <= 30) {
          j++;
        }
        if (t[j] - t[i] >= 15) {
          final s0 = t[i];
          out.add(Recovery(
            s0,
            t[j],
            false,
            hrBefore(i),
            t[j] >= s0 + 30 ? hrAt(s0 + 30, i) : null,
            t[j] >= s0 + 60 ? hrAt(s0 + 60, i) : null,
            pts[j].hr,
          ));
        }
        i = j + 1;
        continue;
      }
      i++;
    }
    return out;
  }

  /// Gaps in the records longer than 30 s are pauses; each is drawn
  /// at most one minute wide.
  static List<Pause> _pauses(List<double> t) {
    final out = <Pause>[];
    for (var i = 1; i < t.length; i++) {
      final g = t[i] - t[i - 1];
      if (g > 30) out.add(Pause(t[i - 1], t[i], math.min(g, 60.0)));
    }
    return out;
  }

  /// Signed indices of local extrema: the point is the strict max (min) within
  /// ±[win] seconds and stands out from that window by at least [prom].
  static List<int> extrema(List<double> v, List<double> t,
      {required double win, required double prom}) {
    final n = v.length;
    final out = <int>[];
    var a = 0, b = 0;
    for (var i = 0; i < n; i++) {
      final x = v[i];
      while (t[a] < t[i] - win) {
        a++;
      }
      while (b + 1 < n && t[b + 1] <= t[i] + win) {
        b++;
      }
      if (x.isNaN) continue;
      var isMax = true, isMin = true;
      var lo = x, hi = x;
      for (var j = a; j <= b; j++) {
        final y = v[j];
        if (y.isNaN || j == i) continue;
        if (j < i ? y >= x : y > x) isMax = false;
        if (j < i ? y <= x : y < x) isMin = false;
        if (y < lo) lo = y;
        if (y > hi) hi = y;
      }
      if (isMax && x - lo >= prom) out.add(i + 1);
      if (isMin && hi - x >= prom) out.add(-(i + 1));
    }
    return out;
  }

  static int _lower(List<double> t, double time) {
    var lo = 0, hi = t.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (t[mid] < time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Device laps: each lap runs from its start to the next lap's start
  /// (the last one to the end of the records).
  static List<Lap> _contiguous(List<Lap> laps, List<double> t) {
    final out = <Lap>[];
    for (var k = 0; k < laps.length; k++) {
      final l = laps[k];
      final end = k + 1 < laps.length ? laps[k + 1].startSec : t.last + 1;
      out.add(Lap(
        startSec: l.startSec,
        endSec: end,
        distanceM: l.distanceM,
        timerSec: l.timerSec,
        ascentM: l.ascentM,
        descentM: l.descentM,
      ));
    }
    return out;
  }

  /// Fallback when the file has no laps: 1 km splits.
  static List<Lap> _kmSplits(List<double> t, List<double> dist) {
    if (t.isEmpty) return const [];
    final out = <Lap>[];
    var start = t.first;
    var nextKm = 1000.0;
    for (var i = 1; i < t.length; i++) {
      if (!dist[i].isNaN && dist[i] >= nextKm) {
        out.add(Lap(startSec: start, endSec: t[i]));
        start = t[i];
        nextKm += 1000.0;
      }
    }
    if (t.last - start > 5) out.add(Lap(startSec: start, endSec: t.last + 1));
    return out;
  }
}
