import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:workout_viewer/map/earcut.dart';
import 'package:workout_viewer/map/ground.dart';
import 'package:workout_viewer/map/tiles.dart';
import 'package:workout_viewer/map/view.dart';
import 'package:workout_viewer/widgets/map3d.dart';

// ---- a little writer of vector tiles ----
List<int> _var(int v) {
  final o = <int>[];
  while (v > 127) {
    o.add(v & 127 | 128);
    v >>= 7;
  }
  return o..add(v);
}

List<int> _len(int field, List<int> b) => [..._var(field << 3 | 2), ..._var(b.length), ...b];
List<int> _int(int field, int v) => [..._var(field << 3), ..._var(v)];
int _zz(int v) => v << 1 ^ v >> 31;

List<int> _geo(List<List<int>> parts, bool closed) {
  final o = <int>[];
  var x = 0, y = 0;
  for (final p in parts) {
    o.addAll([1 << 3 | 1, _zz(p[0] - x), _zz(p[1] - y)]);
    x = p[0];
    y = p[1];
    if (p.length > 2) {
      o.add((p.length ~/ 2 - 1) << 3 | 2);
      for (var i = 2; i < p.length; i += 2) {
        o.addAll([_zz(p[i] - x), _zz(p[i + 1] - y)]);
        x = p[i];
        y = p[i + 1];
      }
    }
    if (closed) o.add(1 << 3 | 7);
  }
  return [for (final v in o) ..._var(v)];
}

List<int> _layer(String name, List<(int type, Map<String, Object> tags, List<List<int>> parts)> feats) {
  final keys = <String>[], vals = <Object>[], out = <int>[..._int(15, 2), ..._len(1, utf8.encode(name))];
  for (final (type, tags, parts) in feats) {
    final t = <int>[];
    tags.forEach((k, v) {
      if (!keys.contains(k)) keys.add(k);
      if (!vals.contains(v)) vals.add(v);
      t.addAll([..._var(keys.indexOf(k)), ..._var(vals.indexOf(v))]);
    });
    out.addAll(_len(2, [..._len(2, t), ..._int(3, type), ..._len(4, _geo(parts, type == 3))]));
  }
  for (final k in keys) {
    out.addAll(_len(3, utf8.encode(k)));
  }
  for (final v in vals) {
    out.addAll(_len(4, v is int ? _int(5, v) : _len(1, utf8.encode('$v'))));
  }
  return _len(3, [...out, ..._int(5, 4096)]);
}

Uint8List tile() => Uint8List.fromList([
      ..._layer('landcover', [
        (3, {'class': 'wood', 'subclass': 'wood'}, [[0, 0, 2000, 0, 2000, 4096, 0, 4096]])
      ]),
      ..._layer('transportation', [
        (2, {'class': 'minor'}, [[100, 100, 4000, 200]]),
        (2, {'class': 'path', 'subclass': 'footway'}, [[100, 900, 1900, 950, 4000, 3900]]),
      ]),
      ..._layer('transportation_name', [
        (2, {'class': 'minor', 'name': 'Strada Lungă'}, [[100, 100, 4000, 200]])
      ]),
      ..._layer('building', [
        (3, {'render_height': 20, 'render_min_height': 0}, [
          [2100, 2100, 2400, 2100, 2400, 2300, 2100, 2300],
          [2200, 2150, 2200, 2200, 2300, 2200, 2300, 2150], // a yard
        ])
      ]),
      ..._layer('poi', [
        (1, {'class': 'cafe', 'subclass': 'cafe', 'name': 'Kafe', 'rank': 1}, [[2500, 2000]])
      ]),
    ]);

void main() {
  test('a tile comes ready from another isolate', () async {
    final b = tile();
    final t = await Isolate.run(() => MapTile(14, 9506, 5759, b));
    expect(t.houses, hasLength(1));
    expect(t.houses.first.hi, 20);
    expect(t.houses.first.ring.length ~/ 4, 8); // four walls outside, four in the yard
    expect(t.tags.map((g) => g.kind), containsAll(['street', 'cafe']));
    // the roof is the house without the yard
    final h = t.houses.first;
    var area = 0.0;
    for (var i = 0; i < h.tri.length; i += 3) {
      final p = [for (var k = 0; k < 3; k++) Offset(h.roof[h.tri[i + k] * 2], h.roof[h.tri[i + k] * 2 + 1])];
      area += ((p[1] - p[0]).dx * (p[2] - p[0]).dy - (p[1] - p[0]).dy * (p[2] - p[0]).dx).abs() / 2;
    }
    expect(area, closeTo(300 * 200 - 100 * 50, 1));
  });

  test('triangles of an L', () {
    final (_, t) = triangulate([
      Float32List.fromList([0, 0, 4, 0, 4, 2, 2, 2, 2, 4, 0, 4])
    ]);
    expect(t.length, 12);
  });

  test('the camera: a place on the screen and back, courses in a full circle', () {
    const size = Size(390, 290);
    final c = MapCam(MapCam.xOf(28.87), MapCam.yOf(47.05), 16.5, size, bearing: -32, pitch: 55);
    for (final p in [const Offset(20, 40), const Offset(195, 145), const Offset(380, 280)]) {
      final (x, y) = c.under(p);
      final q = c.point(x, y)!.$1;
      expect((q - p).distance, lessThan(.01));
    }
    expect(MapCam.latOf(c.cy), closeTo(47.05, 1e-9));
    for (var d = 0.0; d < 360; d += 15) {
      expect(c.course(d), inInclusiveRange(0, 360));
    }
    // westwards on an unturned map: the figure looks west (more than 180)
    expect(c.to(bearing: 0).course(250), greaterThan(180));
    expect(c.to(bearing: 0).course(90), closeTo(90, .01));
  });

  testWidgets('the 3D map: drawn, zoomed with two fingers, its fall back without the net', (t) async {
    var net = false;
    MapData.bench = (_) async => net ? tile() : throw 'no net';
    addTearDown(() => MapData.bench = null);
    final pics = MapPictures(1, 20), view = ValueNotifier<MapCam?>(null);
    final whole = [for (var i = 0; i < 50; i++) LatLng(47.049 + i * 1e-4, 28.87 + math.sin(i / 8) * 1e-3)];
    LatLng? tap;
    var fails = 0;
    Widget app(Key k) => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 390,
              height: 290,
              child: Map3D(
                key: k,
                dark: true,
                pictures: pics,
                track: () => null,
                stretch: whole.sublist(10, 30),
                whole: whole,
                aim: whole[20],
                go: 0,
                turn: 0,
                over: (_) => const [],
                view: view,
                onTap: (p) => tap = p,
                onHold: (_) {},
                onHoldMove: (_) {},
                onHoldEnd: () {},
                onMoved: () {},
                onSeen: (_) {},
                onFail: () => fails++,
              ),
            ),
          ),
        );
    await t.pumpWidget(app(const ValueKey(1)));
    await t.pump(const Duration(seconds: 16));
    expect(fails, 1);

    net = true;
    await t.pumpWidget(app(const ValueKey(2)));
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(view.value!.pitch, 55);
    final mid = t.getCenter(find.byType(Map3D));
    await t.tapAt(mid);
    await t.pump(const Duration(milliseconds: 400));
    expect(const Distance()(tap!, whole[20]), lessThan(1));

    final z = view.value!.zoom;
    final a = await t.startGesture(mid - const Offset(40, 0), pointer: 11), b = await t.startGesture(mid + const Offset(40, 0), pointer: 12);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-4, 0));
      await b.moveBy(const Offset(4, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(view.value!.zoom, greaterThan(z + .2));
    expect(view.value!.bearing, 0);
    await a.up();
    await b.up();
    await t.pump(const Duration(seconds: 17));
    expect(t.takeException(), isNull);
    expect(fails, 1);
    await t.pumpWidget(const SizedBox());
    pics.dispose();
    expect(ui.Image, isNotNull);
  });
}
