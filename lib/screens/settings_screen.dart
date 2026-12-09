import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/settings_store.dart';
import 'zones_screen.dart';

/// All settings in one place, grouped: appearance, data.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Palette get pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  Future<String?> _choose(Map<String, String> opts, String current) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: pal.surface,
        children: [
          for (final e in opts.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, e.key),
              child: Row(children: [
                Icon(e.key == current ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: pal.pace, size: 20),
                const SizedBox(width: 12),
                Text(e.value, style: TextStyle(fontSize: 16, color: pal.text)),
              ]),
            ),
        ],
      ),
    );
  }

  Map<String, String> get _orientations => {
        'auto': tr('Автоповорот', 'Auto rotate'),
        'portrait': tr('Вертикально', 'Portrait'),
        'landscape': tr('Горизонтально', 'Landscape'),
      };

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(t,
            style: TextStyle(color: pal.pace, fontWeight: FontWeight.w800, fontSize: 13)),
      );

  Widget _tile(IconData icon, String title, String? value, VoidCallback onTap,
          {Color? iconColor}) =>
      ListTile(
        leading: Icon(icon, color: iconColor ?? pal.text),
        title: Text(title, style: TextStyle(color: pal.text)),
        subtitle: value == null ? null : Text(value, style: TextStyle(color: pal.muted)),
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    final dark = SettingsStore.darkMode.value;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar,
        iconTheme: IconThemeData(color: pal.title),
        title: Text(tr('Настройки', 'Settings'),
            style: TextStyle(color: pal.title, fontWeight: FontWeight.w800)),
      ),
      body: ListView(children: [
        _head(tr('Внешний вид', 'Appearance')),
        _tile(dark ? Icons.dark_mode : Icons.light_mode, tr('Тема', 'Theme'),
            dark ? tr('Ночная', 'Night') : tr('Дневная', 'Light'), () async {
          await SettingsStore.setDark(!dark);
          if (mounted) setState(() {});
        }),
        _tile(Icons.translate, tr('Язык', 'Language'), Lang.names[Lang.code.value], () async {
          final c = await _choose(Lang.names, Lang.code.value);
          if (c != null) await SettingsStore.setLang(c);
          if (mounted) setState(() {});
        }),
        _tile(Icons.screen_rotation, tr('Ориентация экрана', 'Screen orientation'),
            _orientations[SettingsStore.orientation], () async {
          final o = await _choose(_orientations, SettingsStore.orientation);
          if (o != null) await SettingsStore.setOrientation(o);
          if (mounted) setState(() {});
        }),
        _head(tr('Данные', 'Data')),
        _tile(Icons.favorite, tr('Зоны пульса', 'HR zones'), null, () async {
          final z = await SettingsStore.loadZones();
          if (!mounted) return;
          await Navigator.push(
              context, MaterialPageRoute(builder: (_) => ZonesScreen(initial: z)));
        }, iconColor: const Color(0xFFE53935)),
        _tile(Icons.folder_special_outlined, tr('Папка для тренировок', 'Workouts folder'),
            FolderStore.name ?? tr('Не выбрана', 'Not selected'), () async {
          await FolderStore.pick();
          if (mounted) setState(() {});
        }),
        if (FolderStore.uri != null)
          _tile(Icons.folder_off_outlined, tr('Убрать папку', 'Remove folder'), null, () async {
            await FolderStore.clear();
            if (mounted) setState(() {});
          }),
        Padding(
          padding: const EdgeInsets.fromLTRB(72, 0, 16, 16),
          child: Text(
              tr('Тренировки из Garmin и из других приложений сохраняются в эту папку, а все файлы из неё показываются в приложении.',
                  'Workouts from Garmin and from other apps are saved here; all files in it are listed in the app.'),
              style: TextStyle(color: pal.muted, fontSize: 12.5)),
        ),
      ]),
    );
  }
}
