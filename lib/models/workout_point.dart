class WorkoutPoint {
  final DateTime? timestamp;
  final double elapsedSec;
  final double? hr;
  final double? speedMps;
  final double? elevationM;
  final double? distanceM;
  final double? powerW;
  final double? cadenceSpm; // steps per minute (both legs)
  final double? lat;
  final double? lon;

  const WorkoutPoint({
    this.timestamp,
    required this.elapsedSec,
    this.hr,
    this.speedMps,
    this.elevationM,
    this.distanceM,
    this.powerW,
    this.cadenceSpm,
    this.lat,
    this.lon,
  });

  /// Pace in min/km (null if speed too low).
  double? get paceMinPerKm {
    final s = speedMps;
    if (s == null || s < 0.3) return null;
    return (1000.0 / s) / 60.0;
  }
}

/// Lap boundaries in elapsed seconds (from first record).
class Lap {
  final double startSec;
  final double endSec;
  final double? distanceM; // from device, if known
  final double? timerSec; // moving/timer time from device, if known
  final double? ascentM;
  final double? descentM;

  const Lap({
    required this.startSec,
    required this.endSec,
    this.distanceM,
    this.timerSec,
    this.ascentM,
    this.descentM,
  });
}

class WorkoutData {
  final String sourceName;
  final DateTime? startTime;
  final List<WorkoutPoint> points;
  final List<Lap> laps;
  final String? name; // activity / workout name from the file
  /// What the watch itself computed: te, anaerobicTe, load, vo2max, recoveryMin.
  final Map<String, double> garmin;

  const WorkoutData({
    required this.sourceName,
    this.name,
    this.garmin = const {},
    required this.points,
    this.startTime,
    this.laps = const [],
  });

  double get durationSec =>
      points.isEmpty ? 0 : points.last.elapsedSec - points.first.elapsedSec;

  double get totalDistanceM {
    for (var i = points.length - 1; i >= 0; i--) {
      final d = points[i].distanceM;
      if (d != null) return d;
    }
    return 0;
  }

  bool get hasGps => points.any((p) => p.lat != null && p.lon != null);
  bool get hasPower => points.any((p) => p.powerW != null && p.powerW! > 0);
  bool get hasCadence =>
      points.any((p) => p.cadenceSpm != null && p.cadenceSpm! > 0);
}
