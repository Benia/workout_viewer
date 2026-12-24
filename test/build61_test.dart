import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workout_viewer/models/hr_zones.dart';
import 'package:workout_viewer/services/archive_import.dart';
import 'package:workout_viewer/services/series_processor.dart';
import 'package:workout_viewer/services/workout_loader.dart';
import 'package:workout_viewer/widgets/track_map.dart';
import 'package:workout_viewer/widgets/workout_chart.dart';
import 'package:workout_viewer/widgets/zoom_pan.dart';

void main() {
  test('heart-rate scale fits the workout, at least 60 tall', () {
    expect(fitHrScale([62, double.nan, 131]), (60.0, 140.0));
    final (lo, hi) = fitHrScale([118, 122]);
    expect(hi - lo, 60);
    expect(lo <= 118 && hi >= 122, isTrue);
    expect(fitHrScale([double.nan]), (hrScaleLo, hrScaleHi));
  });

  test('speed scale: up to 5, from 30 to 80', () {
    double p(double kmh) => 60 / kmh;
    expect(fitSpeedScale([p(16.6), double.infinity]), 30);
    expect(fitSpeedScale([p(31.1)]), 35);
    expect(fitSpeedScale([p(120)]), 80);
  });

  test('duplicates: 2 minutes and 5 % for a ZIP, the exact minute for Connect', () {
    final k = <int, List<double>>{};
    final m = stampMinute('2026-12-08 15-36')!;
    addKnown(k, m, 13.77);
    expect(isKnown(k, m, 0), isTrue);
    expect(isKnown(k, m + 2, 13.60, loose: true), isTrue);
    expect(isKnown(k, m - 2, 14.0, loose: true), isTrue);
    expect(isKnown(k, m + 3, 13.77, loose: true), isFalse);
    expect(isKnown(k, m + 1, 13.40, loose: true), isTrue); // 2.7 %
    expect(isKnown(k, m + 1, 12.90, loose: true), isFalse); // 6.3 %
    expect(isKnown(k, m + 1, 13.77), isFalse);
    expect(isKnown(k, null, 13.77, loose: true), isFalse);
  });

  test('pace scale: running only, at least 2:00 tall', () {
    // even running at 5:40-6:20, a stop, and speeding up through every slow pace
    final p = [for (var i = 0; i < 300; i++) 5.7 + (i % 7) * 0.1, for (var i = 0; i < 8; i++) 7.0 + i * 0.4, for (var i = 0; i < 80; i++) 14.0];
    expect(fitPaceScale(p), (5.0, 7.0));
    expect(fitPaceScale([for (var i = 0; i < 100; i++) 12.0 + (i % 5) * 0.5]).$1, 12.0); // a walk
    expect(paceScale, (3.0, 16.0)); // the same for every run
    expect(fitPaceScale([5, 6]), paceScale);
  });

  test('track colour by pace zones: the same pace, the same colour', () {
    final b = const HrZones().paceBoundsSec; // 6:54, 6:06, 5:40, 5:18
    expect(paceRamp(b, 600), 0);
    expect(paceRamp(b, 438), closeTo(0, 0.01));
    expect(paceRamp(b, (b[0] + b[1]) / 2), closeTo(0.25, 0.01));
    expect(paceRamp(b, (b[2] + b[3]) / 2), closeTo(0.75, 0.01));
    expect(paceRamp(b, 280), 1);
    for (var s = 260.0; s < 460; s += 5) {
      expect(paceRamp(b, s), greaterThanOrEqualTo(paceRamp(b, s + 5)));
    }
  });

  test('track colour: a short heart-rate gap takes the neighbours, a long one stays empty', () {
    const n = double.nan;
    final t = [for (var i = 0; i < 20; i++) i.toDouble()];
    final v = <double>[n, 120, n, n, n, n, 130, 131, n, n, n, n, n, n, n, n, n, n, n, 140];
    final o = fillShortGaps(v, t);
    expect(o[0].isNaN, true);
    expect(o.sublist(1, 8), [120, 120, 120, 130, 130, 130, 131]);
    expect(o.sublist(8, 19).every((x) => x.isNaN), true);
  });

  test('Strava table in any language', () {
    String t(String head, String run, String hike) => '$head\n'
        '"1","d","Morning ride, ""old"" loop","$run","text","activities/11.gpx.gz"\n'
        '"2","d","B","$hike","","activities/12.tcx"\n'
        '"3","d","C","$run","","activities/13.fit.gz"\n';
    for (final (head, run, hike) in [
      ('Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Filename', 'Run', 'Hike'),
      ('ID тренировки,Дата,Название,Тип,Описание,Имя файла', 'Забег', 'Поход'),
      ('Aktivitäts-ID,Datum,Name,Art,Beschreibung,Dateiname', 'Lauf', 'Wanderung'),
      ('a,b,c,d,e,f', 'Course à pied', 'Randonnée'),
      ('a,b,c,d,e,f', 'ランニング', 'ハイキング'),
    ]) {
      final m = stravaCsv(t(head, run, hike));
      expect(m.length, 3, reason: head);
      expect(m['11.gpx'], [run, 'Morning ride, "old" loop'], reason: head);
      expect(WorkoutLoader.sportOf(m['11.gpx']![0]), 1, reason: run);
      expect(WorkoutLoader.sportOf(m['12.tcx']![0]), 17, reason: hike);
    }
    for (final (w, n) in [('Ride', 2), ('Заезд', 2), ('Radfahrt', 2), ('Vélo', 2), ('Rower', 2), ('Walk', 11), ('Прогулка', 11), ('Ходьба', 11), ('Spaziergang', 11), ('Marche', 11), ('Caminhada', 11), ('Swim', 5), ('Плавание', 5), ('Natation', 5), ('Skilanglauf', 0), ('Workout', 0)]) {
      expect(WorkoutLoader.sportOf(w), n, reason: w);
    }
  });

  testWidgets('scales: a tap folds, a long press fits, folded or not', (t) async {
    SharedPreferences.setMockInitialValues({});
    final d = (await t.runAsync(() => WorkoutLoader.load('assets/sample_run.fit')))!;
    final s = SeriesProcessor.process(d);
    var off = false, auto = false, sel = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, set) => WorkoutChart(
            series: s,
            zones: const HrZones(),
            leftOff: off,
            leftAuto: auto,
            onSelect: (_) => sel++,
            onToggleScale: (l) => set(() => off = l ? !off : off),
            onAutoScale: (l) => set(() => auto = l ? !auto : auto),
          ),
        ),
      ),
    ));
    const at = Offset(5, 300);
    Future<void> hold() async {
      final g = await t.startGesture(at);
      await t.pump(const Duration(milliseconds: 1500));
      await g.up();
      await t.pump();
    }

    await t.tapAt(at);
    await t.pump();
    expect((off, auto), (true, false));
    await hold();
    expect((off, auto), (true, true)); // folded and fitted
    await t.tapAt(at);
    await t.pump();
    expect((off, auto), (false, true)); // unfolding keeps it
    await t.tapAt(at);
    await t.pump();
    expect((off, auto), (true, true)); // and so does folding
    await hold();
    expect((off, auto), (true, false));
    expect(sel, 0); // the chart did not take it for a selection
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('pinch stretches, one finger moves; page and tabs keep working', (t) async {
    ZoomView v = const ZoomView();
    var taps = 0;
    final page = ScrollController();
    late TabController tabs;
    await t.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        child: Builder(builder: (c) {
          tabs = DefaultTabController.of(c);
          return Scaffold(
            body: TabBarView(children: [
              ListView(controller: page, children: [
                ZoomPan(
                    height: 200,
                    plotLeft: 0,
                    plotRight: 0,
                    onTap: (_, __, ___) => taps++,
                    builder: (_, x) {
                      v = x;
                      return const SizedBox.expand();
                    }),
                const SizedBox(height: 2000),
              ]),
              const SizedBox(),
            ]),
          );
        }),
      ),
    ));
    // not stretched: a vertical drag scrolls the page
    await t.dragFrom(const Offset(400, 150), const Offset(0, -60));
    await t.pumpAndSettle();
    expect(page.offset, greaterThan(20));
    page.jumpTo(0);
    await t.pump();
    // two fingers apart
    final a = await t.startGesture(const Offset(350, 100), pointer: 1);
    final b = await t.startGesture(const Offset(450, 100), pointer: 2);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-10, 0));
      await b.moveBy(const Offset(10, 0));
      await t.pump();
    }
    await a.up();
    await b.up();
    await t.pumpAndSettle();
    expect(v.zoom, greaterThan(2));
    expect(tabs.index, 0);
    // the middle stayed in the middle
    expect(v.shift + 0.5 / v.zoom, closeTo(0.5, 0.05));
    final before = v.shift;
    // one finger sideways moves the window, not the tabs
    await t.dragFrom(const Offset(400, 100), const Offset(-150, 0));
    await t.pumpAndSettle();
    expect(v.shift, greaterThan(before));
    expect(tabs.index, 0);
    // a vertical drag still scrolls the page
    await t.dragFrom(const Offset(400, 150), const Offset(0, -60));
    await t.pumpAndSettle();
    expect(page.offset, greaterThan(20));
    page.jumpTo(0);
    await t.pump();
    await t.tapAt(const Offset(300, 100));
    await t.pump();
    expect(taps, 1);
  });
}
