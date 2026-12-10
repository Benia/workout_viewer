import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/workout_point.dart';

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

  /// 'watch', 'open-meteo' or 'visualcrossing'
  final String source;
  const WorkoutWeather(this.start, this.end, [this.source = 'open-meteo']);
}

/// Historical weather from Open-Meteo (free, no key), cached per workout.
class WeatherService {
  static const _vars = 'temperature_2m,apparent_temperature,relative_humidity_2m,'
      'precipitation,cloud_cover,wind_speed_10m,wind_gusts_10m,wind_direction_10m';

  /// Weather the watch wrote into the file, if any.
  static WorkoutWeather? fromFit(WorkoutData d, DateTime startUtc, DateTime endUtc) {
    final obs = d.weatherObs;
    if (obs.isEmpty) return null;
    WeatherPoint at(DateTime t) {
      var best = obs.first;
      for (final o in obs) {
        if ((o.time.difference(t)).abs() < (best.time.difference(t)).abs()) best = o;
      }
      final c = best.condition ?? 0;
      const cloudOf = {0: 0.0, 1: 40.0, 2: 75.0, 5: 100.0, 8: 60.0, 9: 50.0, 13: 20.0, 14: 50.0, 15: 85.0, 16: 85.0};
      const wet = {3, 4, 6, 7, 10, 11, 12, 17, 18, 19, 20, 21, 22};
      final w = best.windMps ?? 0;
      return WeatherPoint(best.temp, best.feels ?? best.temp, best.humidity ?? 0,
          wet.contains(c) ? 1.0 : 0.0, wet.contains(c) ? 90.0 : (cloudOf[c] ?? 50.0), w, w, best.windFrom ?? 0);
    }

    return WorkoutWeather(at(startUtc), at(endUtc), 'watch');
  }

  /// [provider]: 'open-meteo' (Runkee Lab) or 'visualcrossing' (Play, needs [vcKey]).
  static Future<WorkoutWeather?> get(
      String key, double lat, double lon, DateTime startUtc, DateTime endUtc,
      {String provider = 'open-meteo', String vcKey = ''}) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('wx_$key');
    if (cached != null) {
      try {
        final j = jsonDecode(cached) as Map<String, dynamic>;
        final src = j['src'] as String? ?? 'open-meteo';
        if (src == provider) {
          return WorkoutWeather(WeatherPoint.fromJson(j['s'] as Map<String, dynamic>),
              WeatherPoint.fromJson(j['e'] as Map<String, dynamic>), src);
        }
      } catch (_) {}
    }
    try {
      final w = provider == 'visualcrossing'
          ? await _fetchVc(vcKey, lat, lon, startUtc, endUtc)
          : await _fetch(lat, lon, startUtc, endUtc);
      if (w != null) {
        await prefs.setString('wx_$key',
            jsonEncode({'s': w.start.toJson(), 'e': w.end.toJson(), 'src': w.source}));
      }
      return w;
    } catch (_) {
      return null;
    }
  }

  static String _dt(DateTime t) =>
      '${_d(t)}T${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

  /// Visual Crossing timeline API: only the hours of the workout (few records).
  static Future<WorkoutWeather?> _fetchVc(
      String apiKey, double lat, double lon, DateTime s, DateTime e) async {
    if (apiKey.isEmpty) return null;
    final from = DateTime.utc(s.year, s.month, s.day, s.hour);
    final to = DateTime.utc(e.year, e.month, e.day, e.hour).add(const Duration(hours: 1));
    final uri = Uri.https(
      'weather.visualcrossing.com',
      '/VisualCrossingWebServices/rest/services/timeline/'
          '${lat.toStringAsFixed(4)},${lon.toStringAsFixed(4)}/${_dt(from)}/${_dt(to)}',
      {
        'unitGroup': 'metric',
        'include': 'hours',
        'timezone': 'Z',
        'elements': 'datetimeEpoch,temp,feelslike,humidity,precip,cloudcover,windspeed,windgust,winddir',
        'key': apiKey,
        'contentType': 'json',
      },
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) return null;
      final hours = <Map<String, dynamic>>[];
      for (final day in (jsonDecode(body) as Map<String, dynamic>)['days'] as List) {
        for (final h in ((day as Map<String, dynamic>)['hours'] as List? ?? const [])) {
          hours.add(h as Map<String, dynamic>);
        }
      }
      if (hours.isEmpty) return null;
      double n(Map<String, dynamic> h, String k) => (h[k] as num?)?.toDouble() ?? 0;
      WeatherPoint at(DateTime t) {
        var best = hours.first;
        for (final h in hours) {
          final ht = DateTime.fromMillisecondsSinceEpoch((n(h, 'datetimeEpoch') * 1000).round(), isUtc: true);
          final bt = DateTime.fromMillisecondsSinceEpoch((n(best, 'datetimeEpoch') * 1000).round(), isUtc: true);
          if (ht.difference(t).abs() < bt.difference(t).abs()) best = h;
        }
        final wind = n(best, 'windspeed') / 3.6; // km/h -> m/s
        final gust = best['windgust'] == null ? wind : n(best, 'windgust') / 3.6;
        return WeatherPoint(n(best, 'temp'), n(best, 'feelslike'), n(best, 'humidity'),
            n(best, 'precip'), n(best, 'cloudcover'), wind, gust, n(best, 'winddir'));
      }

      return WorkoutWeather(at(s), at(e), 'visualcrossing');
    } finally {
      client.close();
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
