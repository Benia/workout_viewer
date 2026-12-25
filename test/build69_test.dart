import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workout_viewer/l10n.dart';
import 'package:workout_viewer/services/folder_store.dart';
import 'package:workout_viewer/widgets/folder_pick.dart';
import 'package:workout_viewer/widgets/grain.dart';
import 'package:workout_viewer/widgets/window_frame.dart';

void main() {
  testWidgets('a folder inside the Runkee folder is not taken for it', (t) async {
    Lang.code.value = 'ru';
    SharedPreferences.setMockInitialValues({});
    FolderStore.rootUri = 'old';
    FolderStore.uri = 'old#sub=Tracks';
    final answers = ['Guests', 'tracks', 'Runkee v1.0'];
    var picked = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('runkee/folder'), (c) async {
      final a = c.arguments as Map?;
      return switch (c.method) {
        'pick' => 'tree/${answers[picked++]}',
        'name' => (a!['uri'] as String).split('/').last,
        'subdir' => '${a!['tree']}#sub=${a['name']}',
        _ => null,
      };
    });
    late BuildContext context;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const SizedBox();
    })));
    final done = pickFolder(context);
    for (final n in ['Guests', 'tracks']) {
      await t.pumpAndSettle();
      expect(find.textContaining('$n — внутренняя папка'), findsOneWidget);
      expect(FolderStore.uri, 'old#sub=Tracks');
      await t.tap(find.text('Выбрать папку'));
    }
    await t.pumpAndSettle();
    expect(await done, isTrue);
    expect(FolderStore.rootUri, 'tree/Runkee v1.0');
    expect(FolderStore.uri, 'tree/Runkee v1.0#sub=Tracks');

    // the workouts folder on its own: Tracks will do, Guests will not
    picked = 1;
    expect(await FolderStore.pick(), isTrue);
    picked = 0;
    expect(await FolderStore.pick(), isFalse);
    expect(FolderStore.refused, 'Guests');
  });

  testWidgets('every window has the line round it', (t) async {
    for (final b in Brightness.values) {
      final rim = windowRim(b == Brightness.dark);
      await t.pumpWidget(MaterialApp(
          key: ValueKey(b),
          theme: withWindowRims(ThemeData(brightness: b)),
          home: Scaffold(
              body: Builder(
                  builder: (c) => Column(children: [
                        TextButton(
                            onPressed: () => showDialog(context: c, builder: (_) => const AlertDialog(content: Text('d'))),
                            child: const Text('dialog')),
                        TextButton(
                            onPressed: () => showModalBottomSheet(context: c, builder: (_) => const Text('s')),
                            child: const Text('sheet')),
                        PopupMenuButton<int>(itemBuilder: (_) => const [PopupMenuItem(value: 1, child: Text('m'))]),
                      ])))));
      for (final (open, inside) in [
        (find.text('dialog'), 'd'),
        (find.text('sheet'), 's'),
        (find.byType(PopupMenuButton<int>), 'm'),
      ]) {
        await t.tap(open);
        await t.pumpAndSettle();
        final m = t
            .widgetList<Material>(find.ancestor(of: find.text(inside), matching: find.byType(Material)))
            .where((m) => m.shape is RoundedRectangleBorder && (m.shape! as RoundedRectangleBorder).side == rim);
        expect(m, isNotEmpty, reason: '$inside $b');
        await t.tapAt(const Offset(400, 5));
        await t.pumpAndSettle();
      }
    }
  });

  testWidgets('the fade under the elevation line: grain, the right depth', (t) async {
    await t.runAsync(() async {
      await GrainFade.prepare(2.75);
      final g = GrainFade.now!;
      expect(g.image.height, (34 * 2.75).ceil());
      final px = (await g.image.toByteData())!.buffer.asUint8List();
      final w = g.image.width;
      for (var y = 0; y < g.image.height; y++) {
        for (var c = 0; c < 4; c++) {
          final row = [for (var x = 0; x < w; x++) px[(y * w + x) * 4 + c]];
          final want = GrainFade.at(((y + 0.5) / (34 * 2.75)).clamp(0, 1).toDouble()) * 255;
          expect(row.reduce((a, b) => a + b) / w, closeTo(want, 0.45), reason: '$y $c');
          if (c < 3 && want > 1) expect(row.toSet().length, greaterThan(1)); // no row of one colour: no stripes
        }
      }
      await GrainFade.prepare(2.75);
      expect(identical(GrainFade.now, g), isTrue); // made once
    });
  });
}
