import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';

import 'flavor.dart';
import 'l10n.dart';
import 'screens/viewer_screen.dart';
import 'services/settings_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // ask the phone for its highest refresh rate (90/120 Hz) instead of the default 60
  try {
    await FlutterDisplayMode.setHighRefreshRate();
  } catch (_) {}
  await SettingsStore.loadOrientation();
  await SettingsStore.loadDark();
  await SettingsStore.loadLang();
  runApp(const RunkeeApp());
}

class RunkeeApp extends StatelessWidget {
  const RunkeeApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1565C0);
    return ListenableBuilder(
      listenable: Listenable.merge([SettingsStore.darkMode, Lang.code]),
      builder: (_, __) => _app(SettingsStore.darkMode.value, seed),
    );
  }

  Widget _app(bool dark, Color seed) {
    return MaterialApp(
        title: appTitle,
        debugShowCheckedModeBanner: false,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)
              .copyWith(surface: const Color(0xFF1F1F1F)),
          scaffoldBackgroundColor: const Color(0xFF151515),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ),
        // non-const on purpose: rebuilds the screen when the language changes
        home: ViewerScreen(),
    );
  }
}
