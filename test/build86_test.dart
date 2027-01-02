import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout_viewer/screens/garmin_screen.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/services/garmin_client.dart';
import 'package:workout_viewer/services/segments.dart';
import 'package:workout_viewer/services/self_check.dart';
import 'package:workout_viewer/widgets/analysis_view.dart';

/// A ride through the corners [way] (metres), a point every 10 m, with an error of the GPS of its own.
String _ride(int start, List<(double, double)> way, math.Random r) {
  final la = <int>[], lo = <int>[], di = <int>[], ts = <int>[];
  var d = 0.0, ex = 0.0, ey = 0.0;
  for (var i = 0; i + 1 < way.length; i++) {
    final (x0, y0) = way[i];
    final (x1, y1) = way[i + 1];
    final n = (math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)) / 10).round();
    for (var k = 0; k < n; k++) {
      ex = ex * .95 + (r.nextDouble() - .5) * 2.2;
      ey = ey * .95 + (r.nextDouble() - .5) * 2.2;
      la.add(((47 + (y0 + (y1 - y0) * k / n + ey) / 111320) * 1e6).round());
      lo.add(((28.8 + (x0 + (x1 - x0) * k / n + ex) / 111320 / math.cos(47 * math.pi / 180)) * 1e6).round());
      di.add((d * 10).round());
      ts.add((d / 3 * 10).round());
      d += 10;
    }
  }
  return jsonEncode({'s': start, 'la': la, 'lo': lo, 'di': di, 't': ts, 'h': List.filled(la.length, 120)});
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('b86'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<List<String>> put(List<List<(double, double)>> ways, int seed) async {
    final r = math.Random(seed);
    return [
      for (var i = 0; i < ways.length; i++)
        (File('${dir.path}/$seed-$i.json')..writeAsStringSync(_ride((i + 1) * 100000000, ways[i], r))).path,
    ];
  }

  test('sixty rides over one net of streets: nobody is left without a stretch in common', () async {
    for (var seed = 0; seed < 10; seed++) {
      final r = math.Random(1000 + seed);
      final ways = <List<(double, double)>>[];
      for (var t = 0; t < 60; t++) {
        var x = 0, y = 0, dx = 0, dy = 1;
        final way = <(double, double)>[(0, 0)];
        for (var s = 8 + r.nextInt(25); s > 0; s--) {
          final q = r.nextDouble();
          if (q < .4) (dx, dy) = q < .2 ? (dy, -dx) : (-dy, dx);
          if ((x + dx).abs() > 6) dx = -dx;
          if ((y + dy).abs() > 6) dy = -dy;
          x += dx;
          y += dy;
          way.add((x * 250.0, y * 250.0));
        }
        ways.add(way);
      }
      final paths = await put(ways, seed);
      final found = await SegService.find(paths);
      expect(await SelfCheck.missed(paths, [for (final s in found) s.t]), isEmpty, reason: 'net $seed');
    }
  });

  test('once round a block on the way: before it and after it are stretches', () async {
    const straight = [(0.0, 0.0), (1400.0, 0.0)];
    const round = [(0.0, 0.0), (700.0, 0.0), (700.0, 200.0), (500.0, 200.0), (500.0, 0.0), (1400.0, 0.0)];
    final found = await SegService.find(await put([straight, round], 1));
    expect(found.length, greaterThanOrEqualTo(2));
    for (final s in found) {
      expect(s.refLen, greaterThanOrEqualTo(300));
    }
  });

  final day = DateTime(2026, 12, 16);
  final files = [
    FolderFile('2026-12-19 08-56 · Велосипед Восстановление · 18,43 км.fit', 'a', day, 900),
    FolderFile('2026-12-19 08-56 · Велосипед База · 6,83 км.fit', 'b', day, 300),
    FolderFile('2026-12-04 15-13 · Бег Порог · 4,91 км.fit', 'c', day, 190),
    FolderFile('2026-12-04 15-13 · Run Base · 4.91 km.fit', 'd', day, 190),
    FolderFile('2026-11-25 16-39 · Бег База · 13,82 км.fit', 'e', day, 498),
    FolderFile('2026-11-25 15-29 · Бег Восстановление · 2,81 км.fit', 'f', day, 132),
  ];

  test('one workout: the same minute of the start and the same way, not the date alone', () {
    const km = {'a': 18.43, 'b': 6.83, 'c': 4.91, 'd': 4.91, 'e': 13.82, 'f': 2.81};
    final g = groupCopies(files, (_) => null, (f) => km[f.uri]);
    expect([for (final x in g) [for (final f in x) f.uri].join()], ['a', 'b', 'cd', 'e', 'f']);
  });

  test('a file that is in the folder under another name is not saved once more', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('runkee/folder'),
        (c) async => [for (final f in files) {'name': f.name, 'uri': f.uri, 'modified': 1000, 'size': f.size}]);
    Future<String?> twin(String n, int size) => FolderStore.twin(n, size, dir: 'x');
    expect(await twin('2026-12-04 15-13 · Бег База · 4,91 км.fit', 190), anyOf(files[2].name, files[3].name));
    expect(await twin('2026-12-04 15-13 · Бег База · 4,91 км.fit', 191), isNull);
    expect(await twin('2026-11-25 15-30 · Бег База · 2,81 км.fit', 132), isNull);
    expect(await twin('activity.fit', 190), isNull);
  });

  group('Garmin Connect', () {
    GarminActivity act(int id, DateTime t, double km) => GarminActivity(id, 'Run', 'running', t, km * 1000, 3600);

    test('a workout that is in the folder is known by its start and way', () {
      List<String> of(DateTime t, double km, [int id = 777]) => [for (final f in filesOfActivity(act(id, t, km), files)) f.uri];
      expect(of(DateTime(2026, 12, 19, 8, 56, 40), 18.43), ['a']);
      expect(of(DateTime(2026, 12, 19, 8, 56, 40), 6.83), ['b']);
      expect(of(DateTime(2026, 12, 4, 15, 13), 4.91), unorderedEquals(['c', 'd']));
      expect(of(DateTime(2026, 11, 25, 15, 30), 2.81), isEmpty);
      final bare = [FolderFile('25290417743_ACTIVITY.fit', 'z', day, 9)];
      expect(filesOfActivity(act(25290417743, DateTime(2026), 5), bare).single.uri, 'z');
    });

    test('one after another; the one to be opened goes before the rest; a failure does not stop them', () async {
      final log = <String>[];
      var going = 0;
      final q = GarminQueue((a) async {
        expect(++going, 1);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        going--;
        log.add('${a.id}');
        if (a.id == 2) throw 'no connection';
        return 'p${a.id}';
      });
      q.onDone = (a, again, name, e) => log.add('${a.id}:${name ?? 'failed'}');
      final t = DateTime(2026);
      Future<String?> keep(String p, bool again) async => p;
      final all = q.add(act(1, t, 1), false, keep);
      q.add(act(2, t, 1), false, keep);
      q.add(act(2, t, 1), false, keep); // a second tap is nothing new
      q.add(act(3, t, 1), false, keep);
      expect(q.now, 1);
      expect(q.waits(3), isTrue);
      expect(await q.get(act(9, t, 1)), 'p9');
      await all;
      expect(log, ['1', '1:p1', '9', '2', '2:failed', '3', '3:p3']);
      expect(q.now, isNull);
    });
  });
}
