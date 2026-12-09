import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Weather at one moment.
class WeatherPoint {
  final double temp; // °C
  final double feels; // °C
  final double humidity; // %
  final double precip; // mm/h
  final double cloud; // %
  final double wind; // m/s
  final double gusts; // m/s
  final double windFrom; // degrees, where the wind comes from
  const WeatherPoint(this.temp, this.feels, this.humidity, this.precip, this.cloud, this.wind,
      this.gusts, this.windFrom);

  Map<String, double> toJson() => {
        't': temp,
        'f': feels,
        'h': humidity,
        'p': precip,
        'c': cloud,
        'w': wind,
        'g': gusts,
        'd': windFrom,
      };
  factory WeatherPoint.fromJson(Map<String, dynamic> j) => WeatherPoint(
        (j['t'] as num).toDouble(),
        (j['f'] as num).toDouble(),
        (j['h'] as num).toDouble(),
        (j['p'] as num).toDouble(),
        (j['c'] as num).toDouble(),
        (j['w'] as num).toDouble(),
        (j['g'] as num).toDouble(),
        (j['d'] as num).toDouble(),
      );
}

/// Weather at the start and at the end of a workout.
class WorkoutWeather {
  final WeatherPoint start;
  final WeatherPoint end;
  const WorkoutWeather(this.start, this.end);
}

/// Historical weather from Open-Meteo (free, no key), cached per workout.
class WeatherService {
  static const _vars = 'temperature_2m,apparent_temperature,relative_humidity_2m,'
      'precipitation,cloud_cover,wind_speed_10m,wind_gusts_10m,wind_direction_10m';

  static Future<WorkoutWeather?> get(
      String key, double lat, double lon, DateTime startUtc, DateTime endUtc) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('wx_$key');
    if (cached != null) {
      try {
        final j = jsonDecode(cached) as Map<String, dynamic>;
        return WorkoutWeather(WeatherPoint.fromJson(j['s'] as Map<String, dynamic>),
            WeatherPoint.fromJson(j['e'] as Map<String, dynamic>));
      } catch (_) {}
    }
    try {
      final w = await _fetch(lat, lon, startUtc, endUtc);
      if (w != null) {
        await prefs.setString(
            'wx_$key', jsonEncode({'s': w.start.toJson(), 'e': w.end.toJson()}));
      }
      return w;
    } catch (_) {
      return null;
    }
  }

  static String _d(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  static Future<WorkoutWeather?> _fetch(
      double lat, double lon, DateTime s, DateTime e) async {
    // recent days are only in the forecast service, older ones in the archive
    final recent = DateTime.now().toUtc().difference(s).inDays < 60;
    final uri = Uri.https(
      recent ? 'api.open-meteo.com' : 'archive-api.open-meteo.com',
      recent ? '/v1/forecast' : '/v1/archive',
      {
        'latitude': lat.toStringAsFixed(4),
        'longitude': lon.toStringAsFixed(4),
        'start_date': _d(s),
        'end_date': _d(e),
        'hourly': _vars,
        'wind_speed_unit': 'ms',
        'timezone': 'UTC',
      },
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) return null;
      final h = (jsonDecode(body) as Map<String, dynamic>)['hourly'] as Map<String, dynamic>;
      final times = (h['time'] as List).map((x) => DateTime.parse('${x}Z')).toList();
      List<double> col(String k) =>
          (h[k] as List).map((x) => (x as num?)?.toDouble() ?? 0).toList();
      final cols = [
        col('temperature_2m'),
        col('apparent_temperature'),
        col('relative_humidity_2m'),
        col('precipitation'),
        col('cloud_cover'),
        col('wind_speed_10m'),
        col('wind_gusts_10m'),
        col('wind_direction_10m'),
      ];
      WeatherPoint at(DateTime t) {
        // linear interpolation between the two neighbouring hours
        var i = times.lastIndexWhere((x) => !x.isAfter(t));
        if (i < 0) i = 0;
        final j = (i + 1).clamp(0, times.length - 1);
        final span = times[j].difference(times[i]).inSeconds;
        final u = span == 0 ? 0.0 : t.difference(times[i]).inSeconds / span;
        double v(int c) => cols[c][i] + (cols[c][j] - cols[c][i]) * u.clamp(0.0, 1.0);
        // wind direction: take the nearer hour (angles do not average linearly)
        final dir = u < 0.5 ? cols[7][i] : cols[7][j];
        return WeatherPoint(v(0), v(1), v(2), v(3), v(4), v(5), v(6), dir);
      }

      if (times.isEmpty) return null;
      return WorkoutWeather(at(s), at(e));
    } finally {
      client.close();
    }
  }
}
