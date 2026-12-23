import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/services/archive_import.dart';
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

  test('duplicates: 2 minutes and 2 % for a ZIP, the exact minute for Connect', () {
    final k = <int, List<double>>{};
    final m = stampMinute('2026-12-08 15-36')!;
    addKnown(k, m, 13.77);
    expect(isKnown(k, m, 0), isTrue);
    expect(isKnown(k, m + 2, 13.60, loose: true), isTrue);
    expect(isKnown(k, m - 2, 14.0, loose: true), isTrue);
    expect(isKnown(k, m + 3, 13.77, loose: true), isFalse);
    expect(isKnown(k, m + 1, 13.40, loose: true), isFalse); // 2.7 %
    expect(isKnown(k, m + 1, 13.77), isFalse);
    expect(isKnown(k, null, 13.77, loose: true), isFalse);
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
