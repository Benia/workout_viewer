import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/models/hr_zones.dart';
import 'package:workout_viewer/models/palette.dart';
import 'package:workout_viewer/services/series_processor.dart';
import 'package:workout_viewer/services/workout_loader.dart';
import 'package:workout_viewer/widgets/workout_chart.dart';

/// The screen around the chart: hears of a move after the frame, as the real one does.
class _Host extends StatefulWidget {
  final ProcessedSeries s;
  const _Host(this.s);
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final vp = ValueNotifier(const ViewRange(0, 60));
  double cur = 0;
  ViewRange window(double m) => ViewRange(math.max(widget.s.tMin, m - 30), math.min(widget.s.tMax, m + 30));

  @override
  void initState() {
    super.initState();
    vp.addListener(() => setState(() => cur = WorkoutChartState.midTime(widget.s, (vp.value.d0! + vp.value.d1!) / 2)));
  }

  @override
  Widget build(BuildContext context) => WorkoutChart(
        series: widget.s,
        zones: const HrZones(),
        palette: Palette.of(true),
        viewport: vp,
        cursorT: cur,
        overscroll: true,
        selection: window(cur),
        selectionSlide: true,
        slideAt: window,
      );
}

void main() {
  for (final byDistance in [false, true]) {
    testWidgets('pinned cursor and sliding selection stay still while the chart is dragged and flung, by ${byDistance ? 'distance' : 'time'}',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(393, 500);
      addTearDown(t.view.reset);
      final d = (await t.runAsync(() => WorkoutLoader.load('assets/sample_run.fit')))!;
      final s = SeriesProcessor.process(d)..byDistance = byDistance;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: _Host(s))));
      await t.pump();
      final st = t.state<WorkoutChartState>(find.byType(WorkoutChart));
      st.centerOn(900);
      await t.pump();
      await t.pump();

      (double, double) at() {
        final p = t
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .firstWhere((p) => p.runtimeType.toString() == '_ChartPainter') as dynamic;
        double x(double time) => (s.toD(time) - (p.d0 as double)) * (p.pps as double);
        return (x(p.cursorT as double), byDistance ? 0 : x((p.selection as ViewRange).t0));
      }

      final first = at();
      var worst = 0.0;
      void look() {
        final now = at();
        worst = math.max(worst, math.max((now.$1 - first.$1).abs(), (now.$2 - first.$2).abs()));
      }

      final g = await t.startGesture(const Offset(200, 250));
      for (var i = 0; i < 12; i++) {
        await g.moveBy(Offset(i.isEven ? -3.0 * i : -1, 0)); // faster and faster, unevenly
        await t.pump(const Duration(milliseconds: 16));
        look();
      }
      await g.up();
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
        look();
      }
      await t.pumpAndSettle();
      expect(worst, lessThan(byDistance ? 3.1 : 0.6));
    });
  }
}
