import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workout_viewer/services/faults.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/services/segments.dart';
import 'package:workout_viewer/services/self_check.dart';
import 'package:workout_viewer/services/vo2max.dart';
import 'package:workout_viewer/widgets/analysis_view.dart';

const _m = 1 / 111320;

/// A GPX of a way in metres, a point every 10 m and 4 s.
String _gpx(DateTime start, List<(double, double)> way) => '<gpx><trk><type>running</type><trkseg>${[
      for (final (i, (x, y)) in way.indexed)
        '<trkpt lat="${(47 + y * _m).toStringAsFixed(7)}" lon="${(28.8 + x * _m / math.cos(47 * math.pi / 180)).toStringAsFixed(7)}">'
            '<time>${start.add(Duration(seconds: i * 4)).toUtc().toIso8601String()}</time>'
            '<extensions><hr>140</hr></extensions></trkpt>'
    ].join()}</trkseg></trk></gpx>';

List<(double, double)> _line(int metres, {double y = 0, bool back = false}) {
  final l = [for (var i = 0; i <= metres ~/ 10; i++) (i * 10.0, y)];
  return back ? l.reversed.toList() : l;
}

Map<String, Object> _track(int start, List<(double, double)> way) => {
      's': start,
      'la': [for (final (_, y) in way) ((47 + y * _m) * 1e6).round()],
      'lo': [for (final (x, _) in way) ((28.8 + x * _m / math.cos(47 * math.pi / 180)) * 1e6).round()],
      'di': [for (var i = 0; i < way.length; i++) i * 100],
      't': [for (var i = 0; i < way.length; i++) i * 40],
      'h': [for (var i = 0; i < way.length; i++) 140],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir, src;
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('b85');
    src = Directory('${dir.path}/src')..createSync();
    SharedPreferences.setMockInitialValues({});
    Faults.reset();
    Vo2History.reset();
    FolderStore.uri = 'x';
    var n = 0;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => dir.path);
    m.setMockMethodCallHandler(const MethodChannel('runkee/folder'), (c) async {
      if (c.method == 'list') {
        return [
          for (final f in src.listSync().whereType<File>())
            {'name': f.uri.pathSegments.last, 'uri': f.path, 'modified': 1000, 'size': f.lengthSync()}
        ];
      }
      if (c.method == 'read') {
        final p = (c.arguments as Map)['uri'] as String;
        return File(p).copySync('${dir.path}/${n++}_${p.split('/').last}').path;
      }
      return null;
    });
  });
  tearDown(() {
    FolderStore.uri = null;
    dir.deleteSync(recursive: true);
  });

  Future<CheckReport> check() async => (await SelfCheck.run(on: (_, __) {}, stop: () => false))!;

  test('a good folder has nothing to say, spoilt records are put right', () async {
    File('${src.path}/a.gpx').writeAsStringSync(_gpx(DateTime(2026, 12, 1, 8), _line(2000)));
    File('${src.path}/b.gpx').writeAsStringSync(_gpx(DateTime(2026, 12, 3, 8), _line(2000)));
    File('${src.path}/c.fit').writeAsStringSync('nothing of the kind, whatever it says');
    File('${src.path}/d.gpx').writeAsStringSync('');
    var r = await check();
    expect((r.total, r.ok, r.fixed, r.odd, r.bad), (4, 2, 0, 0, 2));
    expect(r.badNotes.map((n) => n.title).toSet(), {'c.fit', 'd.gpx'});

    final f = (await FolderStore.list()).firstWhere((f) => f.name == 'a.gpx');
    final good = await SegService.kept(f);
    await SegService.keep(f, null); // as up to build 83: marked as one without a track
    final p = await SharedPreferences.getInstance();
    final all = jsonDecode(p.getString(kAnalysisCache)!) as Map<String, dynamic>;
    expect(all.length, 2);
    (all[SegService.keyOf(f)] as Map)['km'] = 0;
    await p.setString(kAnalysisCache, jsonEncode(all));
    r = await check();
    expect((r.ok, r.fixed, r.bad), (1, 1, 2));
    expect(r.fixedNotes.single.text.split('\n').length, 2); // one workout, both things
    expect(await SegService.kept(f), good);
    r = await check();
    expect((r.ok, r.fixed), (2, 0));
    expect(SelfCheck.text(r), contains('a.gpx'));
    expect(SelfCheck.text(r), isNot(contains('47.0')));
  });

  test('pairs on the same paths without a stretch in common', () async {
    final ps = [
      for (final (i, w) in [
        _line(2000),
        _line(1500, y: 5),
        _line(2000, back: true), // the other way: not the same
        _line(2000, y: 60), // the street next to it
        _line(450), // too short to be sure
      ].indexed)
        (File('${dir.path}/$i.json')..writeAsStringSync(jsonEncode(_track(i * 100000000, w)))).path,
    ];
    final none = await SelfCheck.missed(ps, const []);
    expect([for (final (a, b, _) in none) (a, b)], [(0, 1)]);
    expect(none.first.$3, closeTo(1500, 110));
    final found = await SegService.find(ps);
    expect(await SelfCheck.missed(ps, [for (final s in found) s.t]), isEmpty);
  });

  test('a FIT without its end', () {
    final b = Uint8List(100);
    b[0] = 14;
    b.setRange(8, 12, '.FIT'.codeUnits);
    ByteData.sublistView(b).setUint32(4, 84, Endian.little);
    expect(SelfCheck.cut(b), isFalse);
    ByteData.sublistView(b).setUint32(4, 900, Endian.little);
    expect(SelfCheck.cut(b), isTrue);
  });

  test('the journal: a kind in a row is one line, no places and addresses in it', () async {
    await Faults.load();
    for (var i = 0; i < 3; i++) {
      Faults.add('weather', const SocketException('api.example.com'));
    }
    expect(Faults.all.single.n, 3);
    expect(Faults.all.single.why, isNot(contains('example')));
    for (final s in [
      'https://x.io/?lat=47.01234&key=abc',
      'at 47.01234, 28.81234',
      '/data/user/0/com.workout.viewer/cache/a.fit',
      'token AbCdEfGhIjKlMnOpQrStUvWxYz012345',
    ]) {
      final c = Faults.clean(s);
      expect(c, isNot(matches(RegExp(r'47\.0|28\.8|http|workout|AbCdEf'))), reason: c);
    }
    for (var i = 0; i < 300; i++) {
      Faults.add('map', 'kind $i');
    }
    expect(Faults.all.length, Faults.most);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    Faults.reset();
    await Faults.load();
    expect(Faults.all.length, Faults.most);
  });
}
