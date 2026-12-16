import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/services/series_processor.dart';
import 'package:workout_viewer/services/workout_loader.dart';

void main() {
  late ProcessedSeries s;

  setUpAll(() async {
    final d = await WorkoutLoader.load('assets/sample_run.fit');
    s = SeriesProcessor.process(d);
  });

  setUp(() => s.byDistance = false);

  test('sample loads: laps, distance, time', () {
    expect(s.t.length, greaterThan(1000));
    expect(s.laps.length, 6);
    expect(s.dist.last, closeTo(4909, 5));
    expect(s.tMax - s.tMin, closeTo(1920, 5));
  });

  test('distance is monotonic and finite', () {
    for (var i = 1; i < s.dist.length; i++) {
      expect(s.dist[i].isNaN, isFalse);
      expect(s.dist[i], greaterThanOrEqualTo(s.dist[i - 1] - 1e-6));
    }
  });

  for (final byDist in [false, true]) {
    final name = byDist ? 'distance axis' : 'time axis';

    test('toD/fromD round trip on $name', () {
      s.byDistance = byDist;
      for (var t = s.tMin; t <= s.tMax; t += 37.3) {
        final back = s.fromD(s.toD(t));
        if (byDist) {
          // stops: many moments share one distance, so compare distance
          expect(s.distAt(back), closeTo(s.distAt(t), 0.5), reason: 't=$t');
        } else {
          expect(back, closeTo(t, 0.6), reason: 't=$t');
        }
      }
    });

    test('toD is monotonic on $name', () {
      s.byDistance = byDist;
      var prev = s.toD(s.tMin);
      for (var t = s.tMin + 1; t <= s.tMax; t += 1) {
        final v = s.toD(t);
        expect(v, greaterThanOrEqualTo(prev - 1e-9));
        prev = v;
      }
    });
  }

  test('axis unit on distance axis is metresPerUnit metres', () {
    s.byDistance = true;
    final t = (s.tMin + s.tMax) / 2;
    expect(s.toD(t) * ProcessedSeries.metresPerUnit, closeTo(s.distAt(t), 1e-6));
  });

  test('distAt matches dist at sample points and clamps ends', () {
    for (final i in [0, 10, s.t.length ~/ 2, s.t.length - 1]) {
      expect(s.distAt(s.t[i]), closeTo(s.dist[i], 1e-6));
    }
    expect(s.distAt(s.tMin - 100), closeTo(s.dist.first, 1e-9));
    expect(s.distAt(s.tMax + 100), closeTo(s.dist.last, 1e-9));
  });

  test('timeAtDist is the inverse of distAt', () {
    for (var m = 100.0; m < s.dist.last; m += 333) {
      final t = s.timeAtDist(m)!;
      expect(s.distAt(t), closeTo(m, 1.0), reason: 'm=$m');
    }
    expect(s.timeAtDist(-1), isNull);
    expect(s.timeAtDist(s.dist.last + 1), isNull);
  });

  test('fixed distance window (slide on distance axis) keeps its length', () {
    const w = 500.0;
    for (var mid = 400.0; mid < s.dist.last - 300; mid += 250) {
      final a = s.timeAtDist(mid - w / 2)!;
      final b = s.timeAtDist(mid + w / 2)!;
      expect(s.distAt(b) - s.distAt(a), closeTo(w, 1.0));
    }
  });
}
