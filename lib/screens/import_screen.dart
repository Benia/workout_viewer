import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../flavor.dart';
import '../l10n.dart';
import '../models/palette.dart';
import '../services/archive_import.dart';
import '../services/folder_store.dart';
import '../services/garmin_client.dart';
import '../services/settings_store.dart';
import '../widgets/summary_view.dart' show blockMenuShape;
import 'garmin_screen.dart';

/// Bring a whole archive into the workouts folder: a Garmin data-export ZIP
/// (both builds) or every activity of Garmin Connect (Lab).
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final Set<String> _cats = {'run'};
  ArchiveImport? _job;
  ImportStats? _stats;
  String _what = '';
  final _gc = GarminClient();
  bool _gcReady = false;

  static const _catIcons = {
    'run': Icons.directions_run,
    'bike': Icons.directions_bike,
    'hike': Icons.hiking,
    'walk': Icons.directions_walk,
    'swim': Icons.pool,
    'other': Icons.fitness_center,
  };

  String _catName(String c) => switch (c) {
        'run' => tr('Бег', 'Running'),
        'bike' => tr('Велосипед', 'Cycling'),
        'hike' => tr('Хайкинг', 'Hiking'),
        'walk' => tr('Ходьба', 'Walking'),
        'swim' => tr('Плавание', 'Swimming'),
        _ => tr('Другое', 'Other'),
      };

  Palette get pal => Palette.of(Theme.of(context).brightness == Brightness.dark);
  bool get _running => _job != null && !(_stats?.done ?? true);

  @override
  void initState() {
    super.initState();
    if (isLab) {
      _gc.restore().then((_) {
        if (mounted) setState(() => _gcReady = true);
      });
    }
  }

  @override
  void dispose() {
    _job?.cancel();
    super.dispose();
  }

  Future<bool> _needFolder() async {
    if (FolderStore.uri != null) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(tr('Тренировки сохраняются в твою папку. Сначала выбери её.',
            'Workouts are saved into your folder. Choose it first.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Отмена', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Выбрать папку', 'Choose folder'))),
        ],
      ),
    );
    if (ok != true) return false;
    return FolderStore.pick();
  }

  static const _urlCh = MethodChannel('runkee/url');

  Widget _link(Palette pal, String name, String url, {String? after}) => InkWell(
        onTap: () => _urlCh.invokeMethod('open', {'url': url}),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Text.rich(TextSpan(children: [
            TextSpan(
                text: '$name: $url',
                style: const TextStyle(
                    color: Color(0xFF1E88E5), fontSize: 12.5, decoration: TextDecoration.underline)),
            if (after != null) TextSpan(text: ' $after', style: TextStyle(color: pal.muted, fontSize: 12.5)),
          ])),
        ),
      );

  ArchiveImport _newJob() => ArchiveImport(
        cats: Set<String>.from(_cats),
        onProgress: (s) {
          if (mounted) setState(() => _stats = s);
        },
      );

  Future<void> _zip() async {
    if (!await _needFolder()) return;
    final uri = await ArchiveImport.pickZip();
    if (uri == null || !mounted) return;
    final job = _newJob();
    setState(() {
      _job = job;
      _stats = job.stats;
      _what = tr('Архив', 'Archive');
    });
    await job.fromZip(uri);
  }

  Future<void> _connect() async {
    if (!await _needFolder()) return;
    if (!_gc.loggedIn) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => const GarminScreen()));
      await _gc.restore();
      if (!mounted) return;
      setState(() {});
      if (!_gc.loggedIn) return;
    }
    final job = _newJob();
    setState(() {
      _job = job;
      _stats = job.stats;
      _what = 'Garmin Connect';
    });
    await job.fromConnect(_gc);
  }

  Widget _card(String title, String text, String button, IconData icon, VoidCallback? onTap) => Card(
        color: pal.surface,
        shape: blockMenuShape(pal),
        elevation: SettingsStore.apple.value ? 0 : null,
        margin: EdgeInsets.only(bottom: SettingsStore.apple.value ? 2 : 14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(color: pal.title, fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(text, style: TextStyle(color: pal.muted, fontSize: 13.5, height: 1.3)),
            const SizedBox(height: 10),
            FilledButton.icon(onPressed: onTap, icon: Icon(icon), label: Text(button)),
          ]),
        ),
      );

  Widget _progress() {
    final s = _stats!;
    final st = TextStyle(color: pal.text, fontSize: 14);
    Widget row(String l, int v, [Color? c]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(l, style: st)),
            Text('$v', style: st.copyWith(fontWeight: FontWeight.w800, color: c)),
          ]),
        );
    return Card(
      color: pal.surface,
      shape: blockMenuShape(pal),
      elevation: SettingsStore.apple.value ? 0 : null,
      margin: EdgeInsets.only(bottom: SettingsStore.apple.value ? 2 : 14),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              s.done
                  ? '$_what — ${tr('готово', 'done')}'
                  : '$_what — ${tr('идёт загрузка…', 'importing…')}',
              style: TextStyle(color: pal.title, fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          if (!s.done) LinearProgressIndicator(value: s.progress > 0 ? s.progress : null),
          const SizedBox(height: 10),
          row(tr('Просмотрено', 'Looked at'), s.seen),
          row(tr('Сохранено в папку', 'Saved to the folder'), s.saved, Colors.green),
          row(tr('Уже были в папке', 'Already in the folder'), s.duplicate),
          row(tr('Другой вид спорта', 'Other sport'), s.otherSport),
          if (s.failed > 0) row(tr('Не прочитались', 'Could not read'), s.failed, Colors.redAccent),
          if (s.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(s.error!, style: const TextStyle(color: Colors.redAccent)),
            ),
          if (!s.done) ...[
            const SizedBox(height: 8),
            Text(tr('Экран не гаснет, пока идёт загрузка. Не уходи из приложения.',
                    'The screen stays on while importing. Keep the app open.'),
                style: TextStyle(color: pal.muted, fontSize: 12.5)),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _job?.cancel(),
                child: Text(tr('Остановить', 'Stop')),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = _running;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: pal.bg,
        appBar: AppBar(
          backgroundColor: pal.appBar,
          iconTheme: IconThemeData(color: pal.barText),
          title: Text(tr('Загрузить архив', 'Import archive'),
              style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800)),
        ),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          if (_stats != null) _progress(),
          Text(tr('Какие тренировки брать', 'Which workouts to take'),
              style: TextStyle(color: pal.title, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            FilterChip(
              label: Text(tr('Все', 'All')),
              selected: _cats.isEmpty,
              onSelected: busy ? null : (_) => setState(() => _cats.clear()),
            ),
            for (final c in _catIcons.keys)
              FilterChip(
                avatar: Icon(_catIcons[c], size: 18),
                label: Text(_catName(c)),
                selected: _cats.contains(c),
                onSelected: busy ? null : (v) => setState(() => v ? _cats.add(c) : _cats.remove(c)),
              ),
          ]),
          const SizedBox(height: 6),
          Text(
              '${tr('Сохраняются в папку', 'Saved into the folder')}: ${FolderStore.name ?? '—'}. '
              '${tr('Тренировки, которые уже есть в папке, пропускаются.', 'Workouts already in the folder are skipped.')}',
              style: TextStyle(color: pal.muted, fontSize: 12.5)),
          const SizedBox(height: 14),
          _card(
            tr('Архив (ZIP)', 'Archive (ZIP)'),
            tr('Garmin: сайт Garmin Connect → Аккаунт → Конфиденциальность → Экспорт данных, через 1–2 дня придёт '
                    'письмо со ссылкой.\nStrava: сайт → Настройки → Моя учётная запись → Загрузить или удалить '
                    'учётную запись → Запросить архив.\nПодойдёт и любой ZIP с файлами FIT, GPX или TCX. '
                    'Весь разбор — на телефоне.',
                'Garmin: Garmin Connect website → Account → Data Management → Export your data; a link comes '
                    'by e-mail in 1–2 days.\nStrava: website → Settings → My Account → Download or Delete Your '
                    'Account → Request your archive.\nAny ZIP with FIT, GPX or TCX files works too. '
                    'Everything is done on the phone.'),
            tr('Выбрать архив', 'Choose archive'),
            Icons.archive_outlined,
            busy ? null : _zip,
          ),
          // official export pages, opened in the phone's own browser: you sign in there, not here
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Где скачать архив (откроется в браузере телефона):',
                  'Where to get an archive (opens in your phone\'s browser):'),
                  style: TextStyle(color: pal.muted, fontSize: 12.5)),
              _link(pal, 'Garmin', 'https://www.garmin.com/en-US/account/datamanagement/exportdata'),
              _link(pal, 'Strava', 'https://www.strava.com/athlete/delete_your_account',
                  after: tr('(пункт 2 — «Запрос на скачивание»)', '(step 2 — "Request Your Archive")')),
              const SizedBox(height: 4),
              Text(
                  tr('Garmin и Strava — товарные знаки их владельцев. Runkee с ними не связан и не входит '
                      'в ваши аккаунты.',
                      'Garmin and Strava are trademarks of their owners. Runkee is not affiliated with them '
                      'and does not sign in to your accounts.'),
                  style: TextStyle(color: pal.muted, fontSize: 11.5)),
            ]),
          ),
          if (isLab)
            _card(
              tr('Всё из Garmin Connect', 'All from Garmin Connect'),
              '${tr('Скачивает все тренировки по одной, с паузами, чтобы Garmin не заблокировал. '
                  'Сотни тренировок — минут 5–15. В следующий раз скачаются только новые.', 'Downloads every activity one by one, with pauses so Garmin does not block you. '
                  'Hundreds take 5–15 minutes. Next time only new ones are fetched.')}'
              '${_gcReady && !_gc.loggedIn ? '\n${tr('Сначала нужно войти в Garmin Connect.', 'Sign in to Garmin Connect first.')}' : ''}',
              _gcReady && !_gc.loggedIn ? tr('Войти и скачать', 'Sign in and download') : tr('Скачать всё', 'Download all'),
              Icons.cloud_download_outlined,
              busy || !_gcReady ? null : _connect,
            ),
        ]),
      ),
    );
  }
}
