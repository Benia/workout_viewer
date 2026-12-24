import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/l10n.dart';
import 'package:workout_viewer/models/palette.dart';
import 'package:workout_viewer/models/workout_point.dart';
import 'package:workout_viewer/services/weather.dart';
import 'package:workout_viewer/widgets/summary_view.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 24, 13, 20), t1 = DateTime.utc(2026, 12, 24, 14, 57);

  test('weather of the watch: only what the watch wrote', () {
    final d = WorkoutData(sourceName: 'a.fit', points: const [], laps: const [], weatherObs: [
      WeatherObs(time: t0, temp: 6, humidity: 96, windMps: 0.8, windFrom: 90, condition: 16),
      WeatherObs(time: t1, temp: 5, condition: 22),
    ]);
    final w = WeatherService.fromFit(d, t0, t1)!;
    expect([w.start.precip, w.start.cloud, w.start.gusts, w.start.feels], everyElement(isNull));
    expect(w.start.wind, 0.8);
    expect([w.end.wind, w.end.windFrom, w.end.humidity], everyElement(isNull));
    expect(weatherIcon(w.start), '🌧'); // light rain
    expect(weatherIcon(w.end), '☁'); // cloudy
    expect(weatherIcon(const WeatherPoint(5)), ''); // not known
  });

  test('weather kept on the phone: gaps stay gaps', () {
    const p = WeatherPoint(-1, wind: 2, precip: 0.3);
    final q = WeatherPoint.fromJson(p.toJson());
    expect([q.temp, q.wind, q.precip], [-1, 2, 0.3]);
    expect([q.gusts, q.cloud, q.feels, q.humidity, q.windFrom], everyElement(isNull));
    // written before Build 67: no gusts were known, the wind was put there
    expect(WeatherPoint.fromJson(const {'t': 1, 'w': 2.5, 'g': 2.5}).gusts, isNull);
  });

  testWidgets('weather window: no line for what is not known', (t) async {
    Lang.code.value = 'en';
    Future<void> show(WorkoutWeather w) => t.pumpWidget(MaterialApp(
        home: Material(child: WeatherCard(w: w, from: t0, to: t1, pal: Palette.of(true)))));
    await show(const WorkoutWeather(
        WeatherPoint(6, wind: 0.8, windFrom: 90, humidity: 96, condition: 3), WeatherPoint(5, humidity: 97), 'watch'));
    expect(find.text('Gusts, m/s'), findsNothing);
    expect(find.text('Precip., mm'), findsNothing);
    expect(find.text('Cloud cover'), findsNothing);
    expect(find.text('Feels like'), findsNothing);
    expect(find.text('E 0.8'), findsOneWidget);
    expect(find.text('—'), findsOneWidget); // the wind at the end
    expect(find.text('13:20'), findsOneWidget);
    await show(const WorkoutWeather(
        WeatherPoint(6, feels: 4, precip: 0, cloud: 0, gusts: 0, wind: 0, windFrom: 0, humidity: 50),
        WeatherPoint(6, feels: 4, precip: 0, cloud: 0, gusts: 0, wind: 0, windFrom: 0, humidity: 50)));
    expect(find.text('Gusts, m/s'), findsOneWidget); // a zero that is known is shown
    expect(find.text('Cloud cover'), findsOneWidget);
  });
}
