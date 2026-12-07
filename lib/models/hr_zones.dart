import 'package:flutter/material.dart';

/// User-editable absolute HR zones (bpm).
class HrZones {
  /// Upper bounds: Z1 < z1Max, Z2 z1Max–z2Max, ... Z5 > z4Max
  final int z1Max; // default 128
  final int z2Max; // 142
  final int z3Max; // 152
  final int z4Max; // 161
  final int hrMax; // 178, dashed line on the chart

  const HrZones({
    this.z1Max = 128,
    this.z2Max = 142,
    this.z3Max = 152,
    this.z4Max = 161,
    this.hrMax = 178,
  });

  HrZones copyWith({int? z1Max, int? z2Max, int? z3Max, int? z4Max, int? hrMax}) =>
      HrZones(
        z1Max: z1Max ?? this.z1Max,
        z2Max: z2Max ?? this.z2Max,
        z3Max: z3Max ?? this.z3Max,
        z4Max: z4Max ?? this.z4Max,
        hrMax: hrMax ?? this.hrMax,
      );

  List<ZoneBand> get bands => [
        ZoneBand(0, z1Max, const Color(0xFFDDE5EE), 'Z1 <$z1Max'),
        ZoneBand(z1Max, z2Max, const Color(0xFFE6EDC2), 'Z2 $z1Max–$z2Max'),
        ZoneBand(z2Max, z3Max, const Color(0xFFF3E5B5), 'Z3 $z2Max–$z3Max'),
        ZoneBand(z3Max, z4Max, const Color(0xFFF5D3A8), 'Z4 $z3Max–$z4Max'),
        ZoneBand(z4Max, 240, const Color(0xFFF4C4C4), 'Z5 >$z4Max'),
      ];

  Map<String, int> toJson() => {
        'z1Max': z1Max,
        'z2Max': z2Max,
        'z3Max': z3Max,
        'z4Max': z4Max,
        'hrMax': hrMax,
      };

  factory HrZones.fromJson(Map<String, dynamic> j) => HrZones(
        z1Max: j['z1Max'] as int? ?? 128,
        z2Max: j['z2Max'] as int? ?? 142,
        z3Max: j['z3Max'] as int? ?? 152,
        z4Max: j['z4Max'] as int? ?? 161,
        hrMax: j['hrMax'] as int? ?? 178,
      );
}

class ZoneBand {
  final int low;
  final int high;
  final Color color;
  final String label;
  const ZoneBand(this.low, this.high, this.color, this.label);
}
