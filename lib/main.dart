import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/viewer_screen.dart';
import 'services/settings_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SettingsStore.loadDark();
  runApp(const RunkeeApp());
}

class RunkeeApp extends StatelessWidget {
  const RunkeeApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1565C0);
    return ValueListenableBuilder<bool>(
      valueListenable: SettingsStore.darkMode,
      builder: (_, dark, __) => MaterialApp(
        title: 'RUNKEE',
        debugShowCheckedModeBanner: false,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)
              .copyWith(surface: const Color(0xFF3D3D3D)),
          scaffoldBackgroundColor: const Color(0xFF333333),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ),
        home: const ViewerScreen(),
      ),
    );
  }
}
