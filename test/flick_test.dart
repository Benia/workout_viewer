import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/widgets/zoom_pan.dart';

void main() {
  testWidgets('a quick flick over a chart scrolls the page', (t) async {
    for (final step in [6.0, 20.0, 45.0, 90.0]) {
      final c = ScrollController();
      await t.pumpWidget(MaterialApp(
          home: SingleChildScrollView(
              key: ValueKey(step),
              controller: c,
              child: Column(children: [
                ZoomPan(
                    height: 500,
                    plotLeft: 0,
                    plotRight: 0,
                    onTap: (_, __, ___) {},
                    onScrub: (_, __, ___) {},
                    builder: (_, __) => const SizedBox.expand()),
                const SizedBox(height: 3000),
              ]))));
      final g = await t.startGesture(const Offset(200, 400));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(Offset(0, -step));
        await t.pump(const Duration(milliseconds: 8));
      }
      expect(c.offset, greaterThan(0), reason: 'step $step');
      await g.up();
      await t.pumpAndSettle();
    }
  });

  testWidgets('two fingers still stretch the chart', (t) async {
    ZoomView v = const ZoomView();
    await t.pumpWidget(MaterialApp(
        home: SingleChildScrollView(
            child: ZoomPan(
                height: 400,
                plotLeft: 0,
                plotRight: 0,
                builder: (_, x) {
                  v = x;
                  return const SizedBox.expand();
                }))));
    final a = await t.startGesture(const Offset(300, 200)), b = await t.startGesture(const Offset(400, 200));
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-10, 0));
      await b.moveBy(const Offset(10, 0));
      await t.pump();
    }
    await a.up();
    await b.up();
    expect(v.zoom, greaterThan(1.5));
  });
}
