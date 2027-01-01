import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/services/rival.dart';
import 'package:workout_viewer/services/segments.dart';

const _m = 1 / 111320;

/// A route in metres, a point every 10 m, [pace] seconds for 10 m.
Map<String, Object> _track(int start, List<(double, double)> way, double pace) => {
      's': start,
      'la': [for (final (_, y) in way) ((47 + y * _m) * 1e6).round()],
      'lo': [for (final (x, _) in way) ((28.8 + x * _m / math.cos(47 * math.pi / 180)) * 1e6).round()],
      'di': [for (var i = 0; i < way.length; i++) i * 100],
      't': [for (var i = 0; i < way.length; i++) (i * pace * 10).round()],
      'h': [for (var i = 0; i < way.length; i++) 140],
    };

/// [n] loops of 1000 m round a lake after [lead] metres from the side.
List<(double, double)> _loops(int n, int lead, double side) {
  const r = 1000 / 2 / math.pi;
  return [
    for (var i = lead ~/ 10; i > 0; i--) (r + i * 10.0 * math.cos(side), i * 10.0 * math.sin(side)),
    for (var i = 0; i <= n * 100; i++) (r * math.cos(i * 2 * math.pi / 100), r * math.sin(i * 2 * math.pi / 100)),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('b84'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<List<String>> put(List<Map<String, Object>> l) async => [
        for (var i = 0; i < l.length; i++) (File('${dir.path}/$i.json')..writeAsStringSync(jsonEncode(l[i]))).path,
      ];

  test('loops run several times are one common stretch', () async {
    final paths = await put([_track(1000000, _loops(3, 400, .3), 4), _track(2000000, _loops(2, 600, -.4), 3)]);
    final segs = await SegService.find(paths);
    expect(segs, isNotEmpty);
    expect(segs.first.t, [1, 0]); // the newest is the reference
    expect(segs.first.refLen, greaterThan(1900));
    // a workout is there once
    for (final s in segs) {
      expect(s.t.toSet().length, s.t.length);
    }
  });

  test('two files of one workout count once', () async {
    final a = _track(1000000, _loops(2, 400, .3), 4), b = _track(2000000, _loops(2, 600, -.4), 3);
    final segs = await SegService.find(await put([a, a, b]));
    expect(segs, isNotEmpty);
    for (final s in segs) {
      expect(s.t, [2, 0]);
    }
    expect(await SegService.find(await put([a, a])), isEmpty);
  });

  test('the same road the other way is not common', () async {
    final way = [for (var i = 0; i < 120; i++) (i * 10.0, 0.0)];
    final paths = await put([_track(1000000, way, 4), _track(2000000, way.reversed.toList(), 3)]);
    expect(await SegService.find(paths), isEmpty);
  });

  test('the older workout beside the open one', () async {
    final paths = await put([_track(1000000, _loops(1, 500, .3), 4), _track(2000000, _loops(1, 800, -.4), 3)]);
    final old = (await SegService.load(paths[0]))!, mine = (await SegService.load(paths[1]))!;
    // the loop: 1000 m after 500 m and after 800 m
    final r = Rival.of(mine, 80, 180, old, 50, 150)!;
    expect(r.t0, 240);
    expect(r.t1, 540);
    expect(r.behind(r.t0), closeTo(0, .5));
    expect(r.behind(390), closeTo(-50, 2)); // 3 s against 4 s for 10 m, 50 times
    expect(r.behind(r.t1), closeTo(-100, 1));
    expect(r.pace[50], closeTo(400 / 60, .1));
    expect(r.hr[50], 140);
    // after 150 s the older one is at 375 m of the loop
    final (p, _, _) = r.ghost(390);
    expect((p.latitude - 47) / _m, closeTo(1000 / 2 / math.pi * math.sin(.375 * 2 * math.pi), 2));
    expect(r.at(r.t0 - 1), isFalse);
    expect(r.at(null), isFalse);
  });

  test('a workout once marked as one without a track is looked into again', () async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    var asked = 0;
    m.setMockMethodCallHandler(const MethodChannel('runkee/folder'), (c) async {
      asked++;
      expect((c.arguments as Map)['own'], isTrue);
      final f = File('${dir.path}/copy.gpx')..writeAsStringSync('<gpx></gpx>');
      return f.path;
    });
    final f = FolderFile('a.gpx', 'a', DateTime(2026), 1);
    expect(await SegService.ensure(f), isNull);
    expect(await SegService.ensure(f), isNull);
    expect(asked, 1); // known by now
    final mark = Directory('${dir.path}/segtracks').listSync().single as File;
    mark.writeAsStringSync('{"n":0}'); // as builds up to 83 left it
    await SegService.ensure(f);
    expect(asked, 2);
  });
}
