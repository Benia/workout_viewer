import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'faults.dart';
import '../models/workout_point.dart';

/// Weather at one moment. What the source does not give is null and is not shown.
class WeatherPoint {
  final double temp; // °C
  final double? feels; // °C
  final double? humidity; // %
  final double? precip; // mm/h
  final double? cloud; // %
  final double? wind; // m/s
  final double? gusts; // m/s
  final double? windFrom; // degrees, where the wind comes from
  final int? condition; // the watch's own word for the sky, FIT weather_status
  const WeatherPoint(this.temp,
      {this.feels,
      this.humidity,
      this.precip,
      this.cloud,
      this.wind,
      this.gusts,
      this.windFrom,
      this.condition});

  Map<String, double> toJson() => {
        't': temp,
        if (feels != null) 'f': feels!,
        if (humidity != null) 'h': humidity!,
        if (precip != null) 'p': precip!,
        if (cloud != null) 'c': cloud!,
        if (wind != null) 'w': wind!,
        if (gusts != null) 'g': gusts!,
        if (windFrom != null) 'd': windFrom!,
      };
  factory WeatherPoint.fromJson(Map<String, dynamic> j) {
    double? n(String k) => (j[k] as num?)?.toDouble();
    return WeatherPoint(n('t')!,
        feels: n('f'),
        humidity: n('h'),
        precip: n('p'),
        cloud: n('c'),
        wind: n('w'),
        // before Build 67 missing gusts were saved as the wind itself
        gusts: n('g') == n('w') ? null : n('g'),
        windFrom: n('d'));
  }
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
      // the watch writes no gusts, millimetres or share of clouds
      return WeatherPoint(best.temp,
          feels: best.feels,
          humidity: best.humidity,
          wind: best.windMps,
          windFrom: best.windFrom,
          condition: best.condition);
    }

    return WorkoutWeather(at(startUtc), at(endUtc), 'watch');
  }

  /// [provider]: 'open-meteo' (Runkee Lab) or 'visualcrossing' (Play, needs [vcKey]).
  static Future<WorkoutWeather?> get(
      String key, double lat, double lon, DateTime startUtc, DateTime endUtc,
      {String provider = 'open-meteo'}) async {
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
          ? await _fetchVc(lat, lon, startUtc, endUtc)
          : await _fetch(lat, lon, startUtc, endUtc);
      if (w != null) {
        await prefs.setString('wx_$key',
            jsonEncode({'s': w.start.toJson(), 'e': w.end.toJson(), 'src': w.source}));
      }
      return w;
    } catch (e) {
      Faults.add('weather', e);
      return null;
    }
  }

  static String _dt(DateTime t) =>
      '${_d(t)}T${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

  /// Visual Crossing timeline API: only the hours of the workout (few records).
  static Future<WorkoutWeather?> _fetchVc(double lat, double lon, DateTime s, DateTime e) async {
    final from = DateTime.utc(s.year, s.month, s.day, s.hour);
    final to = DateTime.utc(e.year, e.month, e.day, e.hour).add(const Duration(hours: 1));
    // the developer's Worker holds the key and passes the request on to Visual Crossing
    final uri = Uri.https('runkee.runkee-app.workers.dev', '/weather', {
      'lat': lat.toStringAsFixed(4),
      'lon': lon.toStringAsFixed(4),
      'from': _dt(from),
      'to': _dt(to),
    });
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
      double? n(Map<String, dynamic> h, String k) => (h[k] as num?)?.toDouble();
      hours.removeWhere((h) => n(h, 'datetimeEpoch') == null || n(h, 'temp') == null);
      if (hours.isEmpty) return null;
      WeatherPoint at(DateTime t) {
        var best = hours.first;
        for (final h in hours) {
          final ht = DateTime.fromMillisecondsSinceEpoch((n(h, 'datetimeEpoch')! * 1000).round(), isUtc: true);
          final bt = DateTime.fromMillisecondsSinceEpoch((n(best, 'datetimeEpoch')! * 1000).round(), isUtc: true);
          if (ht.difference(t).abs() < bt.difference(t).abs()) best = h;
        }
        double? ms(String k) => n(best, k) == null ? null : n(best, k)! / 3.6; // km/h -> m/s
        return WeatherPoint(n(best, 'temp')!,
            feels: n(best, 'feelslike'),
            humidity: n(best, 'humidity'),
            precip: n(best, 'precip'),
            cloud: n(best, 'cloudcover'),
            wind: ms('windspeed'),
            gusts: ms('windgust'),
            windFrom: n(best, 'winddir'));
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
      List<double?> col(String k) =>
          (h[k] as List? ?? List.filled(times.length, null)).map((x) => (x as num?)?.toDouble()).toList();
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
      WeatherPoint? at(DateTime t) {
        // linear interpolation between the two neighbouring hours
        var i = times.lastIndexWhere((x) => !x.isAfter(t));
        if (i < 0) i = 0;
        final j = (i + 1).clamp(0, times.length - 1);
        final span = times[j].difference(times[i]).inSeconds;
        final u = span == 0 ? 0.0 : t.difference(times[i]).inSeconds / span;
        double? v(int c) {
          final a = cols[c][i], b = cols[c][j];
          return a == null || b == null ? a ?? b : a + (b - a) * u.clamp(0.0, 1.0);
        }

        // wind direction: take the nearer hour (angles do not average linearly)
        final dir = u < 0.5 ? cols[7][i] : cols[7][j];
        final temp = v(0);
        if (temp == null) return null;
        return WeatherPoint(temp,
            feels: v(1), humidity: v(2), precip: v(3), cloud: v(4), wind: v(5), gusts: v(6), windFrom: dir);
      }

      if (times.isEmpty) return null;
      final a = at(s), b = at(e);
      return a == null || b == null ? null : WorkoutWeather(a, b);
    } finally {
      client.close();
    }
  }
}
