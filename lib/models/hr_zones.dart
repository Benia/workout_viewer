import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Heart-rate and pace zones.
///
/// Heart rate: [count] zones (3–7). [uppers] holds the upper bound of every
/// zone but the last (bpm). The bounds are either typed in ([method] 'manual')
/// or worked out from one figure: % of threshold HR ('lthr'), % of max HR
/// ('max') or % of heart-rate reserve, Karvonen ('hrr').
///
/// Pace: [paceCount] zones from the threshold pace [ltPaceSec] (s/km);
/// [pacePct] are the bounds in % of the threshold pace time, slowest first.
class HrZones {
  final int count;
  final List<int> uppers;
  final int hrMax; // dashed line on the chart, and the base for 'max' / 'hrr'
  final String method; // manual | lthr | max | hrr
  final int lthr;
  final int rest;
  final List<double> pct; // the method's bounds, % (count-1 values)

  final int ltPaceSec;
  final int paceCount;
  final List<double> pacePct;

  /// Use the zones the watch wrote into the file when there are any.
  final bool useWatch;

  /// Where these zones came from: 'mine' or 'watch'.
  final String source;

  const HrZones({
    this.count = 5,
    this.uppers = const [129, 143, 153, 161],
    this.hrMax = 178,
    this.method = 'lthr',
    this.lthr = 161,
    this.rest = 47,
    this.pct = const [80, 89, 95, 100],
    this.ltPaceSec = 321,
    this.paceCount = 5,
    this.pacePct = const [129, 114, 106, 99],
    this.useWatch = true,
    this.source = 'mine',
  });

  // ---- presets: upper bounds in %, for 3..7 zones -------------------------
  static const lthrPresets = {
    // Garmin's %LTHR scheme for running: 65-80 / 80-89 / 89-95 / 95-100 / >100
    3: [89.0, 100.0],
    4: [80.0, 89.0, 100.0],
    5: [80.0, 89.0, 95.0, 100.0],
    6: [80.0, 89.0, 95.0, 100.0, 103.0],
    7: [80.0, 89.0, 95.0, 100.0, 103.0, 106.0],
  };
  // Garmin's %HRmax and %HRR schemes: 50-60 / 60-70 / 70-80 / 80-90 / 90-100
  static const maxPresets = {
    3: [80.0, 90.0],
    4: [70.0, 80.0, 90.0],
    5: [60.0, 70.0, 80.0, 90.0],
    6: [60.0, 70.0, 80.0, 90.0, 95.0],
    7: [60.0, 70.0, 80.0, 90.0, 93.0, 96.0],
  };
  static const hrrPresets = {
    3: [80.0, 90.0],
    4: [70.0, 80.0, 90.0],
    5: [60.0, 70.0, 80.0, 90.0],
    6: [60.0, 70.0, 80.0, 90.0, 95.0],
    7: [60.0, 70.0, 80.0, 90.0, 93.0, 96.0],
  };

  /// Pace bounds, % of threshold pace time (bigger = slower), slowest first.
  static const pacePresets = {
    3: [114.0, 99.0],
    4: [120.0, 106.0, 99.0],
    5: [129.0, 114.0, 106.0, 99.0],
    6: [129.0, 114.0, 106.0, 99.0, 95.0],
    7: [129.0, 114.0, 106.0, 100.0, 97.0, 90.0],
  };

  static List<double> presetFor(String method, int n) => switch (method) {
        'lthr' => lthrPresets[n]!,
        'max' => maxPresets[n]!,
        'hrr' => hrrPresets[n]!,
        _ => const [],
      };

  /// Bounds in bpm worked out from [method] and [pct].
  static List<int> compute(String method, List<double> pct, {required int lthr, required int max, required int rest}) {
    int r(double x) => x.round();
    return switch (method) {
      'lthr' => [for (final p in pct) r(lthr * p / 100)],
      'max' => [for (final p in pct) r(max * p / 100)],
      'hrr' => [for (final p in pct) r(rest + (max - rest) * p / 100)],
      _ => const [],
    };
  }

  /// Zones the watch wrote into a FIT file: [bounds] are Garmin's
  /// hr_zone_high_boundary values (zone k runs from bounds[k-1] to bounds[k]).
  HrZones fromWatch(List<int> bounds, {int? max, int? lthr, int? rest}) {
    final n = (bounds.length - 1).clamp(3, 7);
    final up = [for (var k = 1; k < n; k++) bounds[k]];
    return copyWith(
      count: n,
      uppers: up,
      hrMax: max ?? bounds.last,
      lthr: lthr ?? this.lthr,
      rest: rest ?? this.rest,
      source: 'watch',
    );
  }

  HrZones copyWith({
    int? count,
    List<int>? uppers,
    int? hrMax,
    String? method,
    int? lthr,
    int? rest,
    List<double>? pct,
    int? ltPaceSec,
    int? paceCount,
    List<double>? pacePct,
    bool? useWatch,
    String? source,
  }) =>
      HrZones(
        count: count ?? this.count,
        uppers: uppers ?? this.uppers,
        hrMax: hrMax ?? this.hrMax,
        method: method ?? this.method,
        lthr: lthr ?? this.lthr,
        rest: rest ?? this.rest,
        pct: pct ?? this.pct,
        ltPaceSec: ltPaceSec ?? this.ltPaceSec,
        paceCount: paceCount ?? this.paceCount,
        pacePct: pacePct ?? this.pacePct,
        useWatch: useWatch ?? this.useWatch,
        source: source ?? this.source,
      );

  // kept for older code paths
  int get z1Max => uppers.isNotEmpty ? uppers[0] : 128;
  int get z4Max => uppers.isNotEmpty ? uppers.last : 161;

  List<ZoneBand> get bands {
    final out = <ZoneBand>[];
    var lo = 0;
    for (var k = 0; k < count; k++) {
      final hi = k < uppers.length ? uppers[k] : 240;
      out.add(ZoneBand(lo, hi, Colors.transparent,
          k == 0 ? 'Z1 <$hi' : (k == count - 1 ? 'Z${k + 1} >$lo' : 'Z${k + 1} $lo–$hi')));
      lo = hi;
    }
    return out;
  }

  /// Zone index (0-based) of a heart rate.
  int zoneOf(double hr) {
    var z = 0;
    for (var k = 0; k < uppers.length; k++) {
      if (hr >= uppers[k]) z = k + 1;
    }
    return math.min(z, count - 1);
  }

  /// Pace zone index (0 = slowest) of a pace in min/km.
  int paceZoneOf(double paceMin) {
    final p = paceMin * 60 / ltPaceSec * 100;
    var z = 0;
    for (final b in pacePct) {
      if (p <= b) z++;
    }
    return math.min(z, paceCount - 1);
  }

  /// Pace bounds in s/km, slowest first.
  List<int> get paceBoundsSec => [for (final p in pacePct) (ltPaceSec * p / 100).round()];

  /// Five-zone thresholds from the threshold HR (for the workout type).
  List<double> get friel5 => [for (final p in lthrPresets[5]!) lthr * p / 100];

  Map<String, dynamic> toJson() => {
        'v': 3,
        'count': count,
        'uppers': uppers,
        'hrMax': hrMax,
        'method': method,
        'lthr': lthr,
        'rest': rest,
        'pct': pct,
        'ltPace': ltPaceSec,
        'paceCount': paceCount,
        'pacePct': pacePct,
        'useWatch': useWatch,
      };

  factory HrZones.fromJson(Map<String, dynamic> j) {
    if (j['v'] == null) {
      // old format: four upper bounds
      return HrZones(
        uppers: [
          j['z1Max'] as int? ?? 128,
          j['z2Max'] as int? ?? 142,
          j['z3Max'] as int? ?? 152,
          j['z4Max'] as int? ?? 161,
        ],
        hrMax: j['hrMax'] as int? ?? 178,
      );
    }
    List<double> d(String k, List<double> def) =>
        (j[k] as List?)?.map((e) => (e as num).toDouble()).toList() ?? def;
    final n = (j['count'] as int? ?? 5).clamp(3, 7);
    final up = (j['uppers'] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [128, 142, 152, 161];
    final pn = (j['paceCount'] as int? ?? 5).clamp(3, 7);
    final ok = up.length == n - 1;
    return HrZones(
      count: ok ? n : 5,
      uppers: ok ? up : const [128, 142, 152, 161],
      hrMax: j['hrMax'] as int? ?? 178,
      method: j['method'] as String? ?? 'manual',
      lthr: j['lthr'] as int? ?? 161,
      rest: j['rest'] as int? ?? 47,
      pct: d('pct', const [85, 90, 95, 100]),
      ltPaceSec: j['ltPace'] as int? ?? 321,
      paceCount: pn,
      pacePct: d('pacePct', pacePresets[pn]!),
      useWatch: j['useWatch'] as bool? ?? true,
    );
  }
}

class ZoneBand {
  final int low;
  final int high;
  final Color color;
  final String label;
  const ZoneBand(this.low, this.high, this.color, this.label);
}

/// Colour of zone [k] out of [n], spread over the five base zone colours.
Color zoneColorOf(List<Color> base, int k, int n) {
  if (n <= 1 || base.length < 2) return base.first;
  final t = k / (n - 1) * (base.length - 1);
  final i = t.floor().clamp(0, base.length - 2);
  return Color.lerp(base[i], base[i + 1], t - i)!;
}
