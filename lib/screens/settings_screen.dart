import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/faults.dart';
import '../flavor.dart';
import '../l10n.dart';
import '../services/workout_naming.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/frame_meter.dart';
import '../services/premium.dart';
import '../services/settings_store.dart';
import '../services/updater.dart';
import '../version.dart';
import '../widgets/vol.dart';
import '../widgets/folder_pick.dart';
import '../widgets/summary_view.dart' show SummaryCard, blockListPad;
import '../widgets/update_ui.dart';
import 'check_screen.dart';
import 'import_screen.dart';
import 'zones_screen.dart';
import 'paywall_screen.dart';

/// Saves the settings into the folder.
Future<bool> writeSettingsBackup() async {
  final json = await SettingsStore.exportJson();
  final tmp = File('${(await getTemporaryDirectory()).path}/${SettingsStore.backupName}');
  await tmp.writeAsString(json);
  return FolderStore.save(tmp.path, SettingsStore.backupName, overwrite: true, dir: FolderStore.backupUri);
}

/// Picks the Runkee folder; the settings go into its Settings folder at once, unless a copy
/// from before is there. The same as in the settings, for the other screens.
Future<bool> pickRunkeeFolder(BuildContext context) async {
  if (!await pickFolder(context)) return false;
  if (FolderStore.keysUri != null &&
      await FolderStore.find(SettingsStore.backupName, dir: FolderStore.keysUri) == null) {
    await writeSettingsBackup();
  }
  return true;
}

/// All settings in one place, in cards of the same style as the summary.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _smoothing = 1;
  bool _eff = false;
  bool _bubble = false;
  bool _hideStatus = false;
  bool _ownMap = true;
  String? _backupMsg;
  String? _updateMsg;
  bool _checking = false;

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _updateMsg = null;
    });
    final u = await Updater.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _updateMsg = u == null
          ? tr('Установлена последняя версия.', 'You have the latest version.')
          : '${tr('Доступна версия', 'Version available')} ${u.version}';
    });
    if (u != null) await runUpdate(context, u);
  }

  Palette get pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  @override
  void initState() {
    super.initState();
    () async {
      final sm = await SettingsStore.loadSmoothing();
      final e = await SettingsStore.loadEff();
      final bu = await SettingsStore.flag('bubble');
      final om = await SettingsStore.flag('own_map');
      final hs = await SettingsStore.flag('hide_status');
      if (mounted) {
        setState(() {
          _smoothing = sm;
          _eff = e;
          _bubble = bu;
          _hideStatus = hs;
          _ownMap = om;
        });
      }
    }();
  }

  List<String> get _smoothNames => [
        tr('Ломаная', 'Raw'),
        tr('Лёгкое', 'Light'),
        tr('Среднее', 'Medium'),
        tr('Сильное', 'Strong'),
        tr('Очень сильное', 'Very strong'),
      ];

  Future<String?> _choose(Map<String, String> opts, String current) {
    return showDialog<String>(
      animationStyle: AnimationStyle.noAnimation,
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

  // ---- rows: same height, icon, text and trailing control everywhere -------

  Widget _row(IconData icon, String title,
      {String? value, Widget? trailing, VoidCallback? onTap, Color? iconColor}) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(children: [
          Icon(icon, size: 20, color: iconColor ?? pal.muted),
          const SizedBox(width: 12),
          Expanded(child: Text(title, style: TextStyle(color: pal.text, fontSize: 14.5))),
          if (value != null)
            Flexible(
              child: Text(value,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: pal.pace, fontSize: 14, fontWeight: FontWeight.w600)),
            ),
          if (trailing != null) trailing,
          if (trailing == null && onTap != null)
            Icon(Icons.chevron_right, size: 20, color: pal.muted),
        ]),
      ),
    );
  }

  Widget _switch(IconData icon, String title, bool v, ValueChanged<bool> on) => _row(icon, title,
      trailing: SizedBox(
        height: 25,
        child: VolSwitch(v),
      ),
      onTap: () => on(!v));

  Widget _note(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(32, 0, 0, 6),
        child: Text(t, style: TextStyle(color: pal.muted, fontSize: 12.5)),
      );

  // ---- backup ----------------------------------------------------------------

  Future<void> _backup() async {
    if (!await needPro(context)) return;
    if (FolderStore.backupUri == null) {
      if (!await pickFolder(context)) return;
      if (mounted) setState(() {});
    }
    final ok = await _writeBackup();
    if (mounted) {
      setState(() => _backupMsg = ok
          ? '${tr('Сохранено в папку', 'Saved to the folder')} ${FolderStore.backupName}: ${SettingsStore.backupName}'
          : tr('Не удалось сохранить.', 'Could not save.'));
    }
  }

  Future<bool> _writeBackup() => writeSettingsBackup();

  /// Runkee folder just chosen (free): the settings go into its Settings folder at once,
  /// unless a copy is already there (a folder used before: that copy is kept).
  Future<void> _afterRoot() async {
    if (FolderStore.keysUri == null) return;
    final old = await FolderStore.find(SettingsStore.backupName, dir: FolderStore.keysUri);
    if (old != null) {
      if (mounted) {
        setState(() => _backupMsg = tr(
            'В папке Settings уже есть настройки — они не тронуты. Вернуть их: «Восстановить из папки».',
            'The Settings folder already holds settings — left as they are. To bring them back: "Restore from the folder".'));
      }
      return;
    }
    final ok = await _writeBackup();
    if (mounted) {
      setState(() => _backupMsg = ok
          ? '${tr('Настройки сохранены в', 'Settings saved to')} ${FolderStore.backupName}'
          : tr('Не удалось сохранить.', 'Could not save.'));
    }
  }

  Future<void> _restore() async {
    if (!await needPro(context)) return;
    if (FolderStore.backupUri == null) {
      if (!await pickFolder(context)) return;
      if (mounted) setState(() {});
    }
    final f = await FolderStore.find(SettingsStore.backupName, dir: FolderStore.backupUri);
    if (f == null) {
      setState(() => _backupMsg = tr('В папке нет резервной копии.', 'No backup in the folder.'));
      return;
    }
    try {
      final path = await FolderStore.read(f);
      final n = await SettingsStore.importJson(await File(path!).readAsString());
      final sm = await SettingsStore.loadSmoothing();
      final e = await SettingsStore.loadEff();
      final bu = await SettingsStore.flag('bubble');
      if (mounted) {
        setState(() {
          _smoothing = sm;
          _eff = e;
          _bubble = bu;
          _backupMsg = '${tr('Восстановлено значений', 'Values restored')}: $n';
        });
      }
    } catch (e) {
      Faults.add('settings', e);
      if (mounted) setState(() => _backupMsg = tr('Не удалось восстановить.', 'Could not restore.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar, 
        flexibleSpace: const VolBar(),
        iconTheme: IconThemeData(color: pal.barText),
        title: Text(tr('Настройки', 'Settings'),
            style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800)),
      ),
      body: ListView(padding: blockListPad(12), children: [
        SummaryCard(pal: pal, icon: Icons.palette_outlined, title: tr('Внешний вид', 'Appearance'), children: [
          _row(Icons.translate, tr('Язык', 'Language'), value: Lang.names[Lang.code.value], onTap: () async {
            final c = await _choose(Lang.names, Lang.code.value);
            if (c != null) await SettingsStore.setLang(c);
            if (mounted) setState(() {});
          }),
          _row(Icons.color_lens_outlined, tr('Тема оформления', 'Colour theme')),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 0, 8),
            child: Wrap(spacing: 10, runSpacing: 10, children: [
              for (var k = 0; k < Palette.styles.length; k++)
                Tooltip(
                  message: tr(Palette.styles[k].ru, Palette.styles[k].en),
                  child: InkResponse(
                    radius: 24,
                    onTap: () async {
                      await SettingsStore.setStyle(k);
                      if (mounted) setState(() {});
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Palette.styles[k].seed,
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Palette.style == k ? pal.title : pal.muted.withOpacity(0.35),
                            width: Palette.style == k ? 3 : 1),
                      ),
                      child: Palette.style == k ? const Icon(Icons.check, size: 18, color: Colors.white) : null,
                    ),
                  ),
                ),
            ]),
          ),
        ]),
        SummaryCard(pal: pal, icon: Icons.show_chart, title: tr('График', 'Chart'), children: [
          _row(Icons.blur_on, tr('Плавность линий', 'Line smoothness'),
              value: _smoothNames[_smoothing]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 3),
            child: Slider(
              value: _smoothing.toDouble(),
              min: 0,
              max: 4,
              divisions: 4,
              onChanged: (v) => setState(() => _smoothing = v.round()),
              onChangeEnd: (v) => SettingsStore.saveSmoothing(v.round()),
            ),
          ),
          _note(tr('Линии становятся плавнее, но всегда проходят через настоящие пики. Сами данные не меняются.',
              'Lines get smoother but always pass through the real peaks. The data is not changed.')),
        ]),
        SummaryCard(pal: pal, icon: Icons.map_outlined, title: tr('Карта', 'Map'), children: [
          _switch(Icons.fullscreen_outlined, tr('Скрывать строку состояния', 'Hide the status bar'), _hideStatus, (v) {
            setState(() => _hideStatus = v);
            SettingsStore.setFlag('hide_status', v);
            SystemChrome.setEnabledSystemUIMode(v ? SystemUiMode.manual : SystemUiMode.edgeToEdge,
                overlays: v ? [SystemUiOverlay.bottom] : SystemUiOverlay.values);
          }),
          _switch(Icons.chat_bubble_outline, tr('Темп и пульс рядом с бегуном', 'Pace and HR next to the runner'),
              _bubble, (v) {
            setState(() => _bubble = v);
            SettingsStore.setFlag('bubble', v);
          }),
          if (isLab)
            _switch(Icons.map_outlined, tr('Новая карта', 'New map'), _ownMap, (v) {
              setState(() => _ownMap = v);
              SettingsStore.setFlag('own_map', v);
            }),
        ]),
        SummaryCard(pal: pal, icon: Icons.storage_outlined, title: tr('Данные', 'Data'), children: [
          _row(Icons.favorite, tr('Зоны пульса', 'HR zones'), iconColor: const Color(0xFFE53935), onTap: () async {
            if (!await needPro(context)) return;
            final z = await SettingsStore.loadZones();
            if (!mounted) return;
            await Navigator.push(context, MaterialPageRoute(builder: (_) => ZonesScreen(initial: z)));
          }),
          _row(Icons.folder_outlined, tr('Папка Runkee', 'Runkee folder'),
              value: FolderStore.rootName ?? tr('Не выбрана', 'Not selected'), onTap: () async {
            // free: Tracks keeps the workouts, Settings a copy of the settings
            if (!await pickFolder(context)) return;
            if (mounted) setState(() {});
            await _afterRoot();
          }),
          _note(tr('Внутри неё приложение создаёт папки Tracks (тренировки) и Settings (настройки).',
              'The app makes the folders Tracks (workouts) and Settings (settings) inside it.')),
          _row(Icons.folder_special_outlined, tr('Папка для тренировок', 'Workouts folder'),
              value: FolderStore.name ?? tr('Не выбрана', 'Not selected'), onTap: () async {
            // free too: the point is to let people open their own exported archive;
            // the folder view itself caps the free list (see _FolderList)
            await pickFolder(context, workouts: true);
            if (mounted) setState(() {});
          }),
          FutureBuilder<bool>(
            future: SettingsStore.flag('rename_files'),
            builder: (_, snap) {
              final on = snap.data ?? true;
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _row(Icons.drive_file_rename_outline, tr('Название файла', 'File name'),
                    value: on ? tr('Менять', 'Rename') : tr('Не менять', 'Keep as is'), onTap: () async {
                  if (!await needPro(context)) return;
                  await SettingsStore.setFlag('rename_files', !on);
                  if (mounted) setState(() {});
                }),
                if (on) _note('${tr('Например', 'For example')}: ${WorkoutNaming.example}'),
              ]);
            },
          ),
          _row(Icons.archive_outlined, tr('Загрузить архив', 'Import archive'), onTap: () async {
            await Navigator.push(context, MaterialPageRoute(builder: (_) => const ImportScreen()));
            if (mounted) setState(() {});
          }),
          _note(tr('ZIP из Garmin или Strava, а также любой архив с файлами FIT, GPX, TCX.',
              'A ZIP from Garmin or Strava, or any archive with FIT, GPX or TCX files.')),
          if (FolderStore.uri != null)
            _row(Icons.folder_off_outlined, tr('Убрать папку', 'Remove folder'), onTap: () async {
              await FolderStore.clear();
              if (mounted) setState(() {});
            }),
        ]),
        SummaryCard(pal: pal, icon: Icons.backup_outlined, title: tr('Резервная копия', 'Backup'), children: [
          _row(Icons.save_alt, tr('Сохранить настройки в папку', 'Save settings to the folder'),
              value: FolderStore.backupName, onTap: _backup),
          _row(Icons.restore, tr('Восстановить из папки', 'Restore from the folder'), onTap: _restore),
          _note(isLab
              ? tr('Зоны, тема, язык, рабочие круги и остальные настройки. Пароль и ключи Garmin не сохраняются.',
                  'Zones, theme, language, working laps and other settings. Garmin keys are not saved.')
              : tr('Зоны, тема, язык, рабочие круги и остальные настройки.',
                  'Zones, theme, language, working laps and other settings.')),
          if (_backupMsg != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 2, 0, 4),
              child: Text(_backupMsg!, style: TextStyle(color: pal.pace, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
        ]),
        if (isLab) SummaryCard(pal: pal, icon: Icons.system_update, title: tr('Обновления', 'Updates'), children: [
          _row(Icons.refresh, tr('Проверить обновления', 'Check for updates'),
              trailing: _checking
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : null,
              onTap: _checking ? null : _checkUpdate),
          if (_updateMsg != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 2, 0, 4),
              child: Text(_updateMsg!,
                  style: TextStyle(color: pal.pace, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
        ]),
        if (isLab)
          SummaryCard(pal: pal, icon: Icons.fact_check_outlined, title: tr('Самопроверка', 'Self-check'), children: [
            _row(Icons.play_arrow, tr('Проверить все тренировки', 'Check all the workouts'),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CheckScreen()))),
            _note(tr(
                'Читается ли файл, есть ли трек, не потерялась ли тренировка в «Анализе», участках и VO₂max. Испорченные записи исправляет сама.',
                'Whether the file can be read and has a track, whether the workout was lost in the analysis, the stretches or VO₂max. Spoilt records are put right.')),
          ]),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Center(
            // Free / Premium follows the subscription by itself
            child: ValueListenableBuilder<String>(
              valueListenable: Premium.source,
              builder: (_, src, __) => Text(
                  '${appNameFor(src)} $appVersion ($appBuild) by Benia',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: pal.muted, fontSize: 12.5)),
            ),
          ),
        ),
        // Lab: how smooth the screens are on this phone; a long press starts the count over
        if (isLab)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () => setState(FrameMeter.clear),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              child: Text(
                [
                  '${tr('Кадры: подготовка · рисование, мс · опоздало', 'Frames: preparing · drawing, ms · late')}, '
                      '${View.of(context).display.refreshRate.round()} ${tr('Гц', 'Hz')}',
                  ...FrameMeter.lines(View.of(context).display.refreshRate),
                ].join('\n'),
                textAlign: TextAlign.center,
                style: TextStyle(color: pal.muted, fontSize: 11.5, height: 1.45),
              ),
            ),
          ),
      ]),
    );
  }
}
