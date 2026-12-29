import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:workout_viewer/l10n.dart';
import 'package:workout_viewer/models/palette.dart';
import 'package:workout_viewer/services/premium.dart';
import 'package:workout_viewer/widgets/night_map.dart';
import 'package:workout_viewer/widgets/vol.dart';

void main() {
  test('tester sign-in: a refusal by Google is shown, closing the window is not', () {
    String r(GoogleSignInExceptionCode c, [String? d]) =>
        Premium.signInError(GoogleSignInException(code: c, description: d));
    const no = GoogleSignInExceptionCode.canceled;
    expect(r(no, '[16] Account reauth failed.'), 'signin:16');
    expect(r(no, 'activity is cancelled by the user.'), 'cancelled');
    expect(r(no, '[16] Cancelled by user.'), 'cancelled');
    expect(r(no), 'cancelled');
    expect(r(GoogleSignInExceptionCode.providerConfigurationError), 'signin:providerConfigurationError');
    final was = Lang.code.value;
    for (final l in ['de', 'fr', 'es', 'it', 'pt', 'nl', 'pl', 'uk', 'ro', 'ja']) {
      Lang.code.value = l;
      expect(tr('Вход не удался. Код:', 'Sign-in failed. Code:'), isNot('Sign-in failed. Code:'));
    }
    Lang.code.value = was;
  });

  testWidgets('night map: dark, and every colour keeps its hue', (t) async {
    Future<Color> night(Color day) async {
      final k = GlobalKey();
      await t.pumpWidget(Center(
          child: RepaintBoundary(
              key: k, child: SizedBox.square(dimension: 8, child: ColorFiltered(colorFilter: nightMapColors, child: ColoredBox(color: day))))));
      return (await t.runAsync(() async {
        final img = await (k.currentContext!.findRenderObject()! as dynamic).toImage() as ui.Image;
        final b = (await img.toByteData())!;
        return Color.fromARGB(255, b.getUint8(0), b.getUint8(1), b.getUint8(2));
      }))!;
    }

    int c(double v) => (v * 255).round();
    final wood = await night(const Color(0xFFC9FACC)), lake = await night(const Color(0xFFAAD3DF));
    final land = await night(const Color(0xFFF2EFE9)), text = await night(const Color(0xFF000000));
    expect(wood.g > wood.r && wood.g > wood.b, isTrue);
    expect(lake.b > lake.r && lake.g > lake.r, isTrue);
    for (final x in [wood, lake, land]) {
      expect([c(x.r), c(x.g), c(x.b)].every((v) => v < 110), isTrue);
    }
    expect((c(land.r) - c(land.b)).abs() < 12, isTrue);
    expect(c(text.r) > 200, isTrue);
  });

  test('raised surfaces: the same look is equal, so nothing repaints', () {
    for (Palette.style = 0; Palette.style < Palette.styles.length; Palette.style++) {
      for (final d in [true, false]) {
        for (final f in [VolDeco.card, VolDeco.panel, VolDeco.bar, VolDeco.key, VolDeco.keyOn]) {
          expect(f(d), f(d));
          expect(f(d).hashCode, f(d).hashCode);
          expect(f(d) == f(!d), Palette.style > 0 && f == VolDeco.bar && f(d).fill.first == f(!d).fill.first);
        }
        expect(VolDeco.key(d).r(17).a(.8), VolDeco.key(d).r(17).a(.8));
        expect(VolDeco.key(d) == VolDeco.keyOn(d), isFalse);
      }
    }
    Palette.style = 0;
  });

  testWidgets('raised buttons and switches work, and look off when there is nothing to do', (t) async {
    var taps = 0, on = false;
    for (final b in Brightness.values) {
      await t.pumpWidget(MaterialApp(
          theme: withVolButtons(ThemeData(brightness: b)),
          home: Scaffold(
              body: StatefulBuilder(
                  builder: (_, set) => Column(children: [
                        VolButton('a', () => taps++),
                        VolButton.chip('b', () => taps++, on: true),
                        const VolButton('c', null),
                        FilledButton(onPressed: () => taps++, child: const Text('d')),
                        OutlinedButton(onPressed: () => taps++, child: const Text('e')),
                        const FilledButton(onPressed: null, child: Text('f')),
                        VolSwitchTile(value: on, onChanged: (v) => set(() => on = v), title: const Text('g')),
                      ])))));
      await t.pumpAndSettle();
      for (final x in ['a', 'b', 'c', 'd', 'e', 'f']) {
        await t.tap(find.text(x));
      }
      expect(t.widget<VolSwitch>(find.byType(VolSwitch)).value, on);
      final was = on;
      await t.tap(find.text('g'));
      await t.pumpAndSettle();
      expect(on, !was);
    }
    expect(taps, 8);
  });
}
