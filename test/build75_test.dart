import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/models/hr_zones.dart';
import 'package:workout_viewer/models/palette.dart';
import 'package:workout_viewer/models/workout_point.dart';
import 'package:workout_viewer/services/workout_stats.dart';
import 'package:workout_viewer/services/series_processor.dart';
import 'package:workout_viewer/services/workout_loader.dart';
import 'package:workout_viewer/widgets/loops_view.dart';

/// A run along [way] (metres), 3 m/s, a point a second, the GPS off by up to 4 m.
ProcessedSeries run(List<(double, double)> way, {bool gps = true}) {
  final rnd = math.Random(7);
  final pts = <WorkoutPoint>[];
  final start = DateTime.utc(2026, 7, 28, 12);
  var dist = 0.0, t = 0;
  void put(double x, double y) {
    double off() => (rnd.nextDouble() - .5) * 8;
    pts.add(WorkoutPoint(
      timestamp: start.add(Duration(seconds: t)),
      elapsedSec: (t++).toDouble(),
      lat: gps ? 47 + (y + off()) / 111320 : null,
      lon: gps ? 28.8 + (x + off()) / (111320 * math.cos(47 * math.pi / 180)) : null,
      distanceM: dist,
      hr: 140,
      speedMps: 3,
    ));
  }

  put(way.first.$1, way.first.$2);
  for (var k = 1; k < way.length; k++) {
    final (ax, ay) = way[k - 1];
    final (bx, by) = way[k];
    final len = math.sqrt(math.pow(bx - ax, 2) + math.pow(by - ay, 2));
    final n = math.max(1, (len / 3).round());
    for (var i = 1; i <= n; i++) {
      dist += len / n;
      put(ax + (bx - ax) * i / n, ay + (by - ay) * i / n);
    }
  }
  return SeriesProcessor.process(WorkoutData(points: pts, laps: const [], sourceName: 'x'));
}

void main() {
  // 300 x 200 m: a loop of 1000 m
  const ring = [(300.0, 0.0), (300.0, 200.0), (0.0, 200.0), (0.0, 0.0)];
  const there = [(-900.0, -400.0), (0.0, 0.0)], back = [(-900.0, -400.0)];

  test('two loops joined from a side path and left by it', () {
    // a square of 2000 m; the path comes to its corner from outside
    const sq = [(0.0, 0.0), (0.0, 500.0), (-500.0, 500.0), (-500.0, 0.0), (0.0, 0.0)];
    final g = run([(90, -70), ...sq, ...sq.skip(1), (90, -70)]).loops;
    expect(g, hasLength(1));
    expect(g.single.all.where((q) => q.whole), hasLength(2));
    expect(g.single.length, closeTo(2000, 60));
  });

  testWidgets('the loops: two fingers stretch them, a double tap brings all back, a finger moves the cursor', (w) async {
    const sq = [(0.0, 0.0), (0.0, 500.0), (-500.0, 500.0), (-500.0, 0.0), (0.0, 0.0)];
    final s = run([...sq, ...sq.skip(1), ...sq.skip(1)]), g = s.loops.single;
    double? at = g.all.first.t0 + 200;
    var scales = (true, true);
    await w.pumpWidget(MaterialApp(
        home: StatefulBuilder(
            builder: (_, set) => LoopsChart(
                series: s,
                loops: g,
                zones: const HrZones(),
                pal: Palette.of(true),
                hot: const {0, 1},
                cursorT: at,
                scales: scales,
                onScale: (l) => set(() => scales = l ? (!scales.$1, scales.$2) : (scales.$1, !scales.$2)),
                onSeek: (t) => set(() => at = t)))));
    (double, double) view() => (w
            .widgetList<CustomPaint>(find.descendant(of: find.byType(LoopsChart), matching: find.byType(CustomPaint)))
            .first
            .painter as dynamic)
        .view as (double, double);
    expect(view(), (0.0, g.length));
    final c = w.getCenter(find.byType(LoopsChart));
    final a = await w.startGesture(c - const Offset(60, 0), pointer: 1), b = await w.startGesture(c + const Offset(60, 0), pointer: 2);
    await a.moveBy(const Offset(-60, 0));
    await b.moveBy(const Offset(60, 0));
    await a.up();
    await b.up();
    await w.pump();
    final (from, to) = view();
    expect(to - from, closeTo(g.length / 2, 5));
    expect((from + to) / 2, closeTo(g.length / 2, 60));
    // the same place of the screen is another moment now: the cursor is under the finger
    await w.tapAt(Offset(LoopsChart.left + 10, c.dy));
    await w.pump();
    final wide = w.getSize(find.byType(LoopsChart)).width - LoopsChart.left - LoopsChart.right;
    expect(LoopsChart.metres(s, g.all.first, at!), closeTo(from + 10 / wide * (to - from), 8));
    await w.pump(const Duration(milliseconds: 50));
    await w.tapAt(Offset(LoopsChart.left + 10, c.dy));
    await w.pump();
    expect(view(), (0.0, g.length));
    // the scales: each folds by itself, the cursor stays
    final was = at;
    await w.tapAt(Offset(8, c.dy));
    await w.pump();
    expect(scales, (false, true));
    await w.tapAt(Offset(c.dx * 2 - 8, c.dy));
    await w.pump();
    expect(scales, (false, false));
    await w.tapAt(Offset(8, c.dy));
    await w.pump();
    expect(scales, (true, false));
    expect(at, was);
    expect(w.takeException(), isNull);
  });

  test('strides of 73 m there and back: every one apart', () {
    final g = run([(-300, 0), for (var i = 0; i < 6; i++) ...[(0.0, 0.0), (0.0, 73.0)], (0, 0), (-300, 0)]).loops;
    expect(g, hasLength(1));
    expect(g.single.length, closeTo(146, 10));
    expect(g.single.all.length, greaterThanOrEqualTo(5));
  });

  test('three loops with a way there and back', () {
    final l = run([...there, ...ring, ...ring, ...ring, ...back]).loops.single;
    final whole = l.all.where((q) => q.whole).toList();
    expect(whole.length, 3);
    expect(l.length, closeTo(1000, 30));
    for (final q in whole) {
      expect(q.seconds, closeTo(1000 / 3, 15));
    }
    for (var k = 1; k < l.all.length; k++) {
      expect(l.all[k].t0, greaterThanOrEqualTo(l.all[k - 1].t1 - .01));
    }
  });

  test('a loop left early is not a whole one', () {
    final l = run([...there, ...ring, ...ring, (300, 0), (300, 200), (150, 200), (150, 900)]).loops.single;
    expect(l.all.where((q) => q.whole).length, 2);
    final last = l.all.last;
    expect(last.whole, isFalse);
    expect(last.to - last.from, lessThan(l.length * .9));
  });

  test('no loops: one time round, there and back, a straight way, no GPS', () {
    expect(run([...there, ...ring, ...back]).loops, isEmpty);
    expect(run([(0, 0), (1500, 0), (0, 0)]).loops, isEmpty);
    expect(run([(0, 0), (4000, 0)]).loops, isEmpty);
    expect(run([...there, ...ring, ...ring], gps: false).loops, isEmpty);
  });

  test('strides after the loops: a group of their own, by one', () {
    // 100 m there and 100 m back, five times
    final strides = [for (var k = 0; k < 5; k++) ...const [(100.0, -40.0), (0.0, -40.0)]];
    final g = run([...there, ...ring, ...ring, (0, -40), ...strides, ...back]).loops;
    expect(g.length, 2);
    expect(g[0].all.where((q) => q.whole).length, 2);
    expect(g[1].length, closeTo(200, 15));
    expect(g[1].all.where((q) => q.whole).length, inInclusiveRange(4, 5));
    expect(g[1].t0, greaterThanOrEqualTo(g[0].t1 - .01));
  });

  test('there and back once or twice is not strides', () {
    expect(run([...there, (100, 0), (0, 0), (100, 0), (0, 0), ...back]).loops, isEmpty);
  });

  test('two loops of different ways are not compared', () {
    expect(run([...ring, (300, 0), (300, -900), (0, -900), (0, 0)]).loops, isEmpty);
  });

  test('the sample workout does not fail', () async {
    final s = SeriesProcessor.process(await WorkoutLoader.load('assets/sample_run.fit'));
    for (final g in s.loops) {
      expect(g.all.where((q) => q.whole).length, greaterThan(1));
    }
  });

  test('place on the way and back to the time; the moment belongs to its loop', () {
    final s = run([...there, ...ring, ...ring, ...ring, ...back]);
    final l = s.loops.single;
    for (var k = 0; k < l.all.length; k++) {
      final q = l.all[k];
      for (final u in [0.0, .3, .5, .99, 1.0]) {
        final m = q.from + (q.to - q.from) * u;
        final t = LoopsChart.timeOf(s, q, m);
        expect(LoopsChart.loopAt(l, t), k);
        expect(LoopsChart.metres(s, q, t), closeTo(m, 5));
      }
    }
    expect(LoopsChart.loopAt(l, 0), -1);
    expect(LoopsChart.loopAt(l, null), -1);
  });

  test('colours: heart rate red, pace blue, all different', () {
    for (final n in [2, 3, 7, 12]) {
      for (final dark in [true, false]) {
        final hr = [for (var k = 0; k < n; k++) loopColor(dark, k, n, hr: true)];
        final pace = [for (var k = 0; k < n; k++) loopColor(dark, k, n, hr: false)];
        expect({...hr, ...pace}.length, 2 * n);
        for (var k = 0; k < n; k++) {
          expect(hr[k].red, greaterThan(hr[k].blue));
          expect(pace[k].blue, greaterThan(pace[k].red));
        }
      }
    }
  });

  test('totals of the window: from the file, else counted', () async {
    final d = await WorkoutLoader.load('assets/sample_run.fit');
    final s = SeriesProcessor.process(d);
    final t = InfoTotals.of(d, s);
    expect(t.moving, inInclusiveRange(1, d.durationSec));
    expect(t.pace! * d.totalDistanceM / 1000 * 60, closeTo(t.moving, 1));
    final bare = WorkoutData(points: d.points, laps: d.laps, sourceName: 'x');
    final c = InfoTotals.of(bare, SeriesProcessor.process(bare));
    if (d.totals['avgHr'] != null) expect(c.avgHr, closeTo(t.avgHr!, 3));
    if (d.totals['maxHr'] != null) expect(c.maxHr, closeTo(t.maxHr!, 2));
    expect(c.kcal, isNull);
    expect(c.effect, isNull);
  });
}
