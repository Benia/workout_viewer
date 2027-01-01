import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'flavor.dart';
import 'models/palette.dart';
import 'l10n.dart';
import 'screens/viewer_screen.dart';
import 'widgets/vol.dart';
import 'widgets/window_frame.dart';
import 'services/faults.dart';
import 'services/premium.dart';
import 'services/settings_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Faults.watch();
  // The screen of a phone reads the finger oftener than it is drawn, one time or two for a frame: an
  // even move came out jerky. Now one place is worked out for every frame.
  GestureBinding.instance
    ..resamplingEnabled = true
    ..samplingOffset = const Duration(milliseconds: -14);
  // highest refresh rate is set natively in MainActivity
  await SettingsStore.loadOrientation();
  await SettingsStore.loadDark();
  await SettingsStore.loadStyle();
  await SettingsStore.loadLang();
  await Premium.init();
  runApp(const RunkeeApp());
}

class RunkeeApp extends StatelessWidget {
  const RunkeeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([SettingsStore.darkMode, SettingsStore.style, Lang.code]),
      builder: (_, __) => _app(SettingsStore.darkMode.value, Palette.styles[SettingsStore.style.value].seed),
    );
  }

  Widget _app(bool dark, Color seed) {
    return MaterialApp(
        title: appTitle,
        debugShowCheckedModeBanner: false,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        theme: withVolButtons(withWindowRims(ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ))),
        darkTheme: withVolButtons(withWindowRims(ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)
              .copyWith(surface: Palette.of(true).surface),
          scaffoldBackgroundColor: Palette.of(true).bg,
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ))),
        // non-const on purpose: rebuilds the screen when the language changes
        home: ViewerScreen(),
    );
  }
}
