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

/// Weather the watch recorded (FIT weather_conditions, from the phone).
class WeatherObs {
  final DateTime time;
  final double temp; // °C
  final double? feels, humidity, windMps, windFrom;
  final int? condition; // FIT enum: 0 clear, 1 partly cloudy, 2 mostly cloudy, 3 rain, …
  const WeatherObs({
    required this.time,
    required this.temp,
    this.feels,
    this.humidity,
    this.windMps,
    this.windFrom,
    this.condition,
  });
}

class WorkoutData {
  final String sourceName;
  final DateTime? startTime;
  final List<WorkoutPoint> points;
  final List<Lap> laps;
  final String? name; // activity / workout name from the file
  final String? device; // the watch that wrote it, see FitParser.idOf; null = not known
  /// What the watch itself computed: te, anaerobicTe, load, vo2max, recoveryMin.
  final Map<String, double> garmin;

  /// Totals of the workout as the watch wrote them: timer (s, without the pauses), avgHr, maxHr,
  /// kcal, up (m), effect (what the workout trained: 1 recovery, 2 base, 3 tempo, 4 threshold,
  /// 5 VO2max, 6 anaerobic, 7 sprint). Only those that are in the file.
  final Map<String, double> totals;
  final List<WeatherObs> weatherObs;

  /// HR zones the watch wrote (Garmin time_in_zone): zone bounds, max, rest
  /// and threshold HR. Empty / null when the file has none.
  final List<int> watchZones;
  final int? watchMax, watchRest, watchLthr;

  /// FIT sport / sub-sport of the session (1 running, 2 cycling, ...).
  final int? sport, subSport;

  /// The runner is a woman (FIT user profile): the figure on the map gets a braid.
  final bool female;

  const WorkoutData({
    required this.sourceName,
    this.name,
    this.device,
    this.garmin = const {},
    this.totals = const {},
    this.weatherObs = const [],
    this.watchZones = const [],
    this.watchMax,
    this.watchRest,
    this.watchLthr,
    this.sport,
    this.subSport,
    this.female = false,
    required this.points,
    this.startTime,
    this.laps = const [],
  });

  WorkoutData withMeta({String? name, int? sport}) => WorkoutData(
        sourceName: sourceName,
        name: name ?? this.name,
        device: device,
        garmin: garmin,
        totals: totals,
        weatherObs: weatherObs,
        watchZones: watchZones,
        watchMax: watchMax,
        watchRest: watchRest,
        watchLthr: watchLthr,
        sport: sport ?? this.sport,
        subSport: subSport,
        female: female,
        points: points,
        startTime: startTime,
        laps: laps,
      );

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
