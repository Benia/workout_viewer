import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/settings_store.dart';
import '../version.dart';
import 'zones_screen.dart';

/// All settings in one place, grouped: appearance, data.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _smoothing = 1;
  bool _eff = false;
  bool _trail = true;
  bool _bubble = false;

  @override
  void initState() {
    super.initState();
    () async {
      final sm = await SettingsStore.loadSmoothing();
      final e = await SettingsStore.loadEff();
      final tr0 = await SettingsStore.flag('trail');
      final bu = await SettingsStore.flag('bubble');
      if (mounted) {
        setState(() {
          _smoothing = sm;
          _eff = e;
          _trail = tr0;
          _bubble = bu;
        });
      }
    }();
  }

  List<String> get _smoothNames => [
        tr('без сглаживания', 'raw'),
        tr('лёгкое', 'light'),
        tr('среднее', 'medium'),
        tr('сильное', 'strong'),
        tr('очень сильное', 'very strong'),
      ];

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
        _head(tr('График', 'Chart')),
        ListTile(
          leading: Icon(Icons.blur_on, color: pal.text),
          title: Text(tr('Сглаживание пульса и темпа', 'HR and pace smoothing'),
              style: TextStyle(color: pal.text)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_smoothNames[_smoothing], style: TextStyle(color: pal.muted)),
            Slider(
              value: _smoothing.toDouble(),
              min: 0,
              max: 4,
              divisions: 4,
              onChanged: (v) => setState(() => _smoothing = v.round()),
              onChangeEnd: (v) => SettingsStore.saveSmoothing(v.round()),
            ),
          ]),
        ),
        SwitchListTile(
          secondary: Icon(Icons.show_chart, color: pal.text),
          title: Text(tr('Линия эффективности', 'Efficiency line'), style: TextStyle(color: pal.text)),
          subtitle: Text(tr('метры на удар пульса: где бег стал «дороже»', 'metres per heartbeat'),
              style: TextStyle(color: pal.muted)),
          value: _eff,
          onChanged: (v) {
            setState(() => _eff = v);
            SettingsStore.saveEff(v);
          },
        ),
        _head(tr('Карта', 'Map')),
        SwitchListTile(
          secondary: Icon(Icons.timeline, color: pal.text),
          title: Text(tr('След за бегуном', 'Trail behind the runner'), style: TextStyle(color: pal.text)),
          value: _trail,
          onChanged: (v) {
            setState(() => _trail = v);
            SettingsStore.setFlag('trail', v);
          },
        ),
        SwitchListTile(
          secondary: Icon(Icons.chat_bubble_outline, color: pal.text),
          title: Text(tr('Пульс и темп рядом с бегуном', 'HR and pace next to the runner'),
              style: TextStyle(color: pal.text)),
          value: _bubble,
          onChanged: (v) {
            setState(() => _bubble = v);
            SettingsStore.setFlag('bubble', v);
          },
        ),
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
          child: Center(
            child: Text('Runkee $appVersion ($appBuild)',
                style: TextStyle(color: pal.muted, fontSize: 12.5)),
          ),
        ),
      ]),
    );
  }
}
