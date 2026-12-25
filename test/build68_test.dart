import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workout_viewer/l10n.dart';
import 'package:workout_viewer/screens/viewer_screen.dart';
import 'package:workout_viewer/services/archive_import.dart';
import 'package:workout_viewer/services/fit_parser.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/services/owners.dart';
import 'package:workout_viewer/services/vo2max.dart';

/// A short run without GPS, written by the watch with this serial number (0 = not told).
Uint8List fit(int serial, DateTime start, {int type = 4}) {
  final b = BytesBuilder();
  void le(int v, int n) {
    for (var i = 0; i < n; i++) {
      b.addByte((v >> (8 * i)) & 0xFF);
    }
  }

  void def(int local, int global, List<(int, int, int)> f) {
    b.add([0x40 | local, 0, 0]);
    le(global, 2);
    b.addByte(f.length);
    for (final (n, s, t) in f) {
      b.add([n, s, t]);
    }
  }

  final t0 = start.millisecondsSinceEpoch ~/ 1000 - 631065600;
  def(0, 0, [(3, 4, 0x8C), (4, 4, 0x86), (1, 2, 0x84), (0, 1, 0)]);
  b.addByte(0);
  le(serial, 4);
  le(t0, 4);
  le(1, 2);
  b.addByte(type);
  if (type == 4) {
    def(1, 18, [(253, 4, 0x86), (2, 4, 0x86), (5, 1, 0)]);
    def(2, 20, [(253, 4, 0x86), (5, 4, 0x86), (3, 1, 2), (6, 2, 0x84)]);
    for (var i = 0; i <= 600; i += 5) {
      b.addByte(2);
      le(t0 + i, 4);
      le(i * 300, 4);
      b.addByte(130 + i % 7);
      le(3000, 2);
    }
    b.addByte(1);
    le(t0 + 600, 4);
    le(t0, 4);
    b.addByte(1);
  }
  final body = b.toBytes();
  final h = ByteData(14)
    ..setUint8(0, 14)
    ..setUint8(1, 0x10)
    ..setUint32(4, body.length, Endian.little);
  final head = h.buffer.asUint8List()..setAll(8, '.FIT'.codeUnits);
  return Uint8List.fromList([...head, ...body, 0, 0]);
}

/// The Android side in memory: folder -> file name -> bytes.
final disk = <String, Map<String, Uint8List>>{};
late Directory tmp;
var noMove = false;

void fakeAndroid() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  (String, String) at(String uri) => (uri.substring(0, uri.lastIndexOf('/')), uri.substring(uri.lastIndexOf('/') + 1));
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => tmp.path);
  m.setMockMethodCallHandler(const MethodChannel('runkee/device'), (_) async => 'x');
  m.setMockMethodCallHandler(const MethodChannel('runkee/folder'), (c) async {
    final a = Map<String, dynamic>.from((c.arguments as Map?) ?? {});
    switch (c.method) {
      case 'list':
        final dir = a['uri'] as String;
        if (a['make'] != false) disk[dir] ??= {};
        return [
          for (final e in (disk[dir] ?? {}).entries)
            {'name': e.key, 'uri': '$dir/${e.key}', 'modified': 1000, 'size': e.value.length}
        ];
      case 'read':
        final (d, n) = at(a['uri']);
        final f = File('${tmp.path}/in_$n')..writeAsBytesSync(disk[d]![n]!);
        return f.path;
      case 'write':
        final d = disk[a['tree']] ??= {};
        if (d.containsKey(a['name'])) return false;
        d[a['name']] = File(a['path']).readAsBytesSync();
        return true;
      case 'heads':
        return [
          for (final u in (a['uris'] as List).cast<String>())
            () {
              final (d, n) = at(u);
              final b = disk[d]![n]!;
              return Uint8List.sublistView(b, 0, b.length < 1024 ? b.length : 1024);
            }()
        ];
      case 'move':
        if (noMove) return null;
        final (d, n) = at(a['uri']);
        (disk[a['tree']] ??= {})[n] = disk[d]!.remove(n)!;
        return n;
    }
    return null;
  });
  var batches = <List<String>>[];
  m.setMockMethodCallHandler(const MethodChannel('runkee/zip'), (c) async {
    switch (c.method) {
      case 'open':
        batches = [];
        final z = ZipDecoder().decodeBytes(File.fromUri(Uri.parse((c.arguments as Map)['uri'])).readAsBytesSync());
        var k = 0;
        for (final f in z) {
          final x = File('${tmp.path}/a${k++}_${f.name}')..writeAsBytesSync(f.content as List<int>);
          batches.add([x.path]); // one at a time: the hardest order
        }
        return {'size': 100, 'name': 'export.zip'};
      case 'next':
        return {'files': batches.isEmpty ? <String>[] : batches.removeAt(0), 'done': batches.isEmpty, 'read': 1};
    }
    return true;
  });
}

const tracks = 'tree#sub=Tracks', guests = 'tree#sub=Guests';
final day = DateTime.utc(2026, 7, 1, 6);
String watch(int serial) => FitParser.idOf(fit(serial, day)).device!;

String zip(Map<String, Uint8List> files) {
  final a = Archive();
  files.forEach((n, b) => a.addFile(ArchiveFile(n, b.length, b)));
  return (File('${tmp.path}/export.zip')..writeAsBytesSync(ZipEncoder().encode(a)!)).path;
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('r68');
    disk.clear();
    noMove = false;
    Lang.code.value = 'ru';
    SharedPreferences.setMockInitialValues({
      'lang': 'ru', 'root_uri': 'tree', 'root_name': 'Runkee', 'folder_uri': tracks, 'folder_name': 'Runkee/Tracks', //
      'keys_uri': 'tree#sub=Settings',
    });
    FolderStore.rootUri = 'tree';
    FolderStore.uri = tracks;
    Vo2History.reset();
    fakeAndroid();
  });

  test('the watch of a file', () {
    expect(watch(1), isNot(watch(2)));
    expect(watch(1), FitParser.idOf(fit(1, DateTime.utc(2025))).device);
    expect(FitParser.parse(fit(1, day), 'a.fit').device, watch(1));
    expect(watch(123456789), isNot(contains('123456789'))); // a fingerprint, not the number
    expect(FitParser.idOf(fit(0, day)).device, isNull);
    expect(FitParser.idOf(Uint8List.fromList(utf8.encode('<gpx></gpx>'))), (device: null, type: null));
    expect(FitParser.idOf(Uint8List.sublistView(fit(1, day), 0, 60)).device, watch(1)); // the beginning will do
  });

  test('the watches of Tracks are own, unless told otherwise', () async {
    disk[tracks] = {'a.fit': fit(1, day), 'b.fit': fit(2, day), 'c.gpx': Uint8List(3)};
    await Owners.mark([watch(2)], mine: false);
    expect(await Owners.learn(), isTrue);
    expect(await Owners.ofWatch(watch(1)), isTrue);
    expect(await Owners.ofWatch(watch(2)), isFalse);
    expect(await Owners.ofWatch(watch(3)), isNull);
  });

  group('archive', () {
    Future<(ArchiveImport, int)> run(Map<String, Uint8List> files, bool? answer) async {
      var asked = 0;
      final job = ArchiveImport(cats: const {}, onProgress: (_) {}, ask: (n) async {
        expect(n, 'export.zip');
        asked++;
        return answer;
      });
      await job.fromZip(Uri.file(zip(files)).toString());
      expect(job.stats.error, isNull);
      return (job, asked);
    }

    Map<String, Uint8List> three(int serial) =>
        {'s.fit': fit(serial, day, type: 32), for (var i = 0; i < 3; i++) '$i.fit': fit(serial, day.add(Duration(days: i)))};

    test('someone else\'s: asked once, everything goes into Guests', () async {
      disk[tracks] = {'mine.fit': fit(1, day)};
      final (job, asked) = await run(three(2), false);
      expect(asked, 1);
      expect(job.stats.saved, 3);
      expect(disk[guests]!.length, 3);
      expect(disk[tracks]!.length, 1);
      expect(await Owners.ofWatch(watch(2)), isFalse);
      final (_, again) = await run(three(2), true); // known now
      expect(again, 0);
      expect(disk[tracks]!.length, 1);
      expect(disk[guests]!.length, 3);
    });

    test('own: a known watch is not asked about, a new one is remembered', () async {
      disk[tracks] = {'mine.fit': fit(1, DateTime.utc(2025))};
      expect((await run(three(1), null)).$2, 0);
      expect(disk[tracks]!.length, 4);
      expect((await run({'x.fit': fit(5, DateTime.utc(2024))}, true)).$2, 1);
      expect(disk[tracks]!.length, 5);
      expect(await Owners.ofWatch(watch(5)), isTrue);
      expect(disk[guests], isNull);
    });

    test('closed without an answer: nothing is taken', () async {
      final (job, asked) = await run(three(7), null);
      expect(asked, 1);
      expect(job.stats.saved, 0);
      expect(disk[guests], isNull);
      expect(disk[tracks] ?? {}, isEmpty);
      expect(await Owners.ofWatch(watch(7)), isNull);
    });
  });

  testWidgets('a file: asked, kept apart, moved by the menu', (t) async {
    // wide: the test font is about twice as wide as the real one
    t.view.physicalSize = const Size(2750, 5500);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    disk[tracks] = {'2025-01-01 10-00.fit': fit(1, DateTime.utc(2025))};
    Future<void> settle([int n = 25]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> open(int serial, int d) async {
      final f = File('${tmp.path}/w${serial}_$d.fit')..writeAsBytesSync(fit(serial, day.add(Duration(days: d))));
      m.handlePlatformMessage('runkee/open',
          const StandardMethodCodec().encodeMethodCall(MethodCall('openFile', f.path)), (_) {});
      await settle();
    }

    Future<void> menu(String item) async {
      await t.tap(find.byIcon(Icons.more_vert));
      await settle(5);
      await t.tap(find.text(item));
      await settle();
    }

    final question = find.textContaining('Чья тренировка?');
    await t.pumpWidget(const MaterialApp(home: ViewerScreen()));
    await settle();

    await open(1, 0); // the own watch
    expect(question, findsNothing);
    expect(disk[tracks]!.length, 2);

    await open(2, 1); // not known: closed without an answer
    expect(question, findsOneWidget);
    await t.tapAt(const Offset(5, 5));
    await settle(5);
    expect(question, findsNothing);
    expect(disk[tracks]!.length, 2);
    expect(disk[guests], isNull);

    await open(2, 1); // asked again
    await t.tap(find.text('Чужая'));
    await settle();
    expect(disk[guests]!.length, 1);
    await open(2, 2); // goes there by itself
    expect(question, findsNothing);
    expect(disk[guests]!.length, 2);
    expect(disk[tracks]!.length, 2);

    // only this one: the watch stays a guest's, the workout stays own
    await menu('Перенести в мои');
    expect(find.text('С этих часов есть ещё тренировки: 1'), findsOneWidget);
    await t.tap(find.text('Только эту'));
    await settle();
    expect(disk[guests]!.length, 1);
    expect(disk[tracks]!.length, 3);
    await open(2, 2);
    expect(disk[guests]!.length, 1);
    expect(disk[tracks]!.length, 3);

    // the other one: the last of this watch in Guests, so the watch goes over too
    await open(2, 1);
    await menu('Перенести в мои');
    expect(find.textContaining('есть ещё'), findsNothing);
    expect(disk[guests], isEmpty);
    expect(disk[tracks]!.length, 4);
    await t.runAsync(() async => expect(await Owners.ofWatch(watch(2)), isTrue));

    // all of them back
    await menu('Перенести в чужие');
    await t.tap(find.text('Перенести все'));
    await settle();
    expect(disk[guests]!.length, 2);
    expect(disk[tracks]!.length, 2);
    await t.runAsync(() async => expect(await Owners.ofWatch(watch(2)), isFalse));

    // the folder refused: nothing changes
    noMove = true;
    await menu('Перенести в мои');
    await t.tap(find.text('Перенести все'));
    await settle();
    expect(find.textContaining('Не удалось'), findsOneWidget);
    expect(disk[guests]!.length, 2);
    await t.runAsync(() async => expect(await Owners.ofWatch(watch(2)), isFalse));
    await t.pump(const Duration(seconds: 8));
  });

  testWidgets('the very first watch is not asked about', (t) async {
    t.view.physicalSize = const Size(2750, 5500);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final f = File('${tmp.path}/first.fit')..writeAsBytesSync(fit(9, day));
    m.setMockMethodCallHandler(const MethodChannel('runkee/open'), (_) async => f.path);
    await t.pumpWidget(const MaterialApp(home: ViewerScreen()));
    for (var i = 0; i < 40; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Чья тренировка?'), findsNothing);
    expect(disk[tracks]!.length, 1);
    await t.pump(const Duration(seconds: 8));
  });
}
