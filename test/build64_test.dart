import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/services/archive_import.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/services/series_processor.dart';
import 'package:workout_viewer/services/workout_loader.dart';
import 'package:workout_viewer/widgets/analysis_view.dart';
import 'package:workout_viewer/widgets/workout_chart.dart';
import 'package:workout_viewer/widgets/zoom_pan.dart';

String _gpx(String inTrk, {bool times = true}) => '<?xml version="1.0"?><gpx><metadata><name>x</name></metadata><trk><name>Утро</name>$inTrk<trkseg>'
    '${[for (var i = 0; i < 20; i++) '<trkpt lat="47.0${10 + i}" lon="28.8"><ele>${100 + i}</ele>${times ? '<time>2026-12-04T13:${10 + i}:00Z</time>' : ''}</trkpt>'].join()}'
    '</trkseg></trk></gpx>';

void main() {
  test('archive files go into the folder unpacked and with their sport', () {
    Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));
    int? sport(Uint8List x, String n) => WorkoutLoader.fromBytes(x, n).sport;
    // plain and complete: nothing to do
    expect(tidyFile(b(_gpx('<type>running</type>')), '.gpx', null), isNull);
    // .gz
    final fit = File('assets/sample_run.fit').readAsBytesSync();
    expect(tidyFile(Uint8List.fromList(gzip.encode(fit)), '.fit', null), fit);
    // the sport only in the table
    expect(sport(b(_gpx('')), 'a.gpx'), isNull);
    expect(sport(tidyFile(b(_gpx('')), '.gpx', 1)!, 'a.gpx'), 1);
    expect(sport(tidyFile(b(_gpx('<type>9999</type>')), '.gpx', 2)!, 'a.gpx'), 2);
    for (final k in [5, 11, 17]) {
      expect(sport(tidyFile(Uint8List.fromList(gzip.encode(b(_gpx('')))), '.gpx', k)!, 'a.gpx'), k);
    }
    expect(utf8.decode(tidyFile(b(_gpx('')), '.gpx', 1)!), contains('<name>Утро</name><type>running</type><trkseg>'));
    final tcx = b('<?xml version="1.0"?><TrainingCenterDatabase><Activities><Activity Sport="Other"><Id>1</Id></Activity></Activities></TrainingCenterDatabase>');
    expect(utf8.decode(tidyFile(tcx, '.tcx', 1)!), contains('<Activity Sport="Running">'));
    expect(tidyFile(tcx, '.tcx', 17), isNull);
    // a planned route has no times: this is how the import tells it
    final r = WorkoutLoader.fromBytes(b(_gpx('', times: false)), 'route.gpx');
    expect(r.startTime ?? r.points.first.timestamp, isNull);
  });

  test('slope of the ground and the strength of its colour', () async {
    final s = SeriesProcessor.process(WorkoutLoader.fromBytes(File('assets/sample_run.fit').readAsBytesSync(), 'a.fit'));
    expect(s.slope.length, s.t.length);
    expect(s.slope.every((v) => v.isFinite && v.abs() < 40), true);
    // climbing and falling add up to the change of height
    var sum = 0.0;
    for (var i = 1; i < s.t.length; i++) {
      sum += s.slope[i] / 100 * (s.dist[i] - s.dist[i - 1]);
    }
    expect(sum, closeTo(s.ele.last - s.ele.first, 3));
    expect([slopeShare(0.9), slopeShare(-3.5), slopeShare(6), slopeShare(-12)], [0, 0.5, 1, 1]);
  });

  test('files of one workout count as one', () {
    FolderFile f(String n, int day) => FolderFile(n, n, DateTime(2026, 12, day), 1);
    final files = [
      f('2026-12-06 15-20 · Run.fit', 6),
      f('2026-12-04 15-13 · Run Base · 4.91 km.fit', 16),
      f('2026-12-04 15-13 · Бег База · 4,91 км.fit', 20),
      f('25290417743_ACTIVITY.fit', 21), // no date in the name: by its figures
      f('2026-12-04 15-00 · Бег.fit', 4),
      f('some.fit', 1),
      f('other.fit', 1),
    ];
    final g = groupCopies(
        files, (x) => x.name.startsWith('2529') ? DateTime(2026, 12, 4, 15, 13, 40).millisecondsSinceEpoch : null);
    expect(g.map((e) => e.length), [1, 3, 1, 1, 1]);
    expect(g[1].first.name, '25290417743_ACTIVITY.fit'); // the newest file
  });

  test('VO2max before: the last one of the same kind, in time order', () {
    expect(
        vo2Before([
          ('d', 'run', 40, 44.5),
          ('a', 'run', 10, 44.0),
          ('ride', 'bike', 20, 50.0),
          ('b', 'run', 30, null),
          ('ride2', 'bike', 50, 49.0),
        ]),
        {'d': 44.0, 'ride2': 50.0});
  });

  testWidgets('the list keeps its place when the blocks above it come and go', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 600);
    addTearDown(t.view.reset);
    final mark = GlobalKey();
    final c = KeepPlaceController(mark);
    var charts = false;
    late StateSetter set;
    await t.pumpWidget(MaterialApp(
        home: Listener(
            onPointerDown: (_) => c.release(),
            child: StatefulBuilder(builder: (_, s) {
              set = s;
              return CustomScrollView(controller: c, slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 900)),
                if (charts) for (var i = 0; i < 3; i++) const SliverToBoxAdapter(child: SizedBox(height: 215)),
                SliverToBoxAdapter(key: mark, child: const SizedBox(height: 40)),
                SliverList.builder(itemCount: 200, itemBuilder: (_, k) => SizedBox(height: 40, child: Text('row $k'))),
              ]);
            }))));
    double y() => t.getTopLeft(find.text('row 3')).dy;
    c.jumpTo(700); // the top of the list is in view
    await t.pump();
    final y0 = y();
    c.hold();
    set(() => charts = true);
    await t.pump();
    expect(y(), y0);
    c.hold();
    set(() => charts = false);
    await t.pump();
    expect(y(), y0);
    // without a tap on the ticks the page behaves as usual
    c.release();
    set(() => charts = true);
    await t.pump();
    expect(find.text('row 3'), findsNothing);
    // scrolled into the list: always
    c.jumpTo(900 + 645 + 40 + 60);
    await t.pump();
    final y1 = y();
    set(() => charts = false);
    await t.pump();
    expect(y(), y1);
  });

  testWidgets('a held finger goes along the chart, and past its edge when stretched', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 600);
    addTearDown(t.view.reset);
    final got = <double>[];
    var taps = 0, view = const ZoomView();
    await t.pumpWidget(MaterialApp(
        home: ListView(children: [
      ZoomPan(
        height: 130,
        plotLeft: 0,
        plotRight: 0,
        onTap: (_, __, ___) => taps++,
        onScrub: (at, _, v) => got.add(v.share(const Rect.fromLTWH(0, 0, 400, 130), at.dx)),
        builder: (_, v) {
          view = v;
          return const SizedBox.expand();
        },
      ),
      const SizedBox(height: 2000),
    ])));
    await t.tapAt(const Offset(100, 60));
    expect((taps, got.length), (1, 0));
    final g = await t.startGesture(const Offset(100, 60));
    await t.pump(const Duration(milliseconds: 450));
    expect(got.last, closeTo(0.25, 0.001));
    await g.moveTo(const Offset(300, 90));
    await t.pump();
    expect(got.last, closeTo(0.75, 0.001));
    await g.up();
    await t.pump();
    // stretched with two fingers
    final a = await t.startGesture(const Offset(180, 60), pointer: 5), b = await t.startGesture(const Offset(220, 60), pointer: 6);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
      await t.pump();
    }
    await a.up();
    await b.up();
    await t.pump();
    expect(view.zoom, greaterThan(2));
    final s0 = view.shift;
    final h = await t.startGesture(const Offset(200, 60), pointer: 7);
    await t.pump(const Duration(milliseconds: 450));
    await h.moveTo(const Offset(398, 60));
    for (var i = 0; i < 200; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(view.shift, greaterThan(s0));
    expect(got.last, closeTo(1, 0.01)); // the last workout reached
    await h.up();
    await t.pump(const Duration(seconds: 1));
    expect(taps, 1);
  });
}
