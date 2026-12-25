import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';

/// Two buttons side by side, alike: neither is suggested. The first returns true.
Future<bool?> _ask(BuildContext context,
    {required String title, String? info, required String yes, required String no, required List<Widget> Function(Palette) notes}) {
  final pal = Palette.of(Theme.of(context).brightness == Brightness.dark);
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      Widget button(String text, bool v) => Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => Navigator.pop(ctx, v),
              child: Container(
                constraints: const BoxConstraints(minHeight: 46),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                    color: pal.pace.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: pal.pace)),
                child: Text(text,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, color: pal.pace, fontWeight: FontWeight.w700)),
              ),
            ),
          );
      return AlertDialog(
        backgroundColor: pal.surface,
        scrollable: true, // a phone on its side
        insetPadding: const EdgeInsets.all(24),
        titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 0),
        contentPadding: const EdgeInsets.fromLTRB(22, 8, 22, 22),
        title: Text(title, style: TextStyle(fontSize: 18, height: 1.3, color: pal.title, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (info != null)
              Text(info, style: TextStyle(fontSize: 13.5, color: pal.text, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                button(yes, true),
                const SizedBox(width: 10),
                button(no, false),
              ]),
            ),
            const SizedBox(height: 16),
            ...notes(pal),
          ]),
        ),
      );
    },
  );
}

Widget _note(Palette pal, String text, [String? bold]) => Text.rich(
      TextSpan(children: [
        if (bold != null) TextSpan(text: bold, style: TextStyle(color: pal.text, fontWeight: FontWeight.w700)),
        TextSpan(text: '${bold == null ? '' : ' — '}$text'),
      ]),
      style: TextStyle(fontSize: 13, height: 1.35, color: pal.muted),
    );

/// "Whose workout is it?" about a file or an [archive] from a watch not known yet.
/// true = own, false = someone else's, null = closed without an answer.
Future<bool?> askOwner(BuildContext context, {required String info, bool archive = false}) {
  final mine = tr(archive ? 'Мои' : 'Моя', 'Mine'), other = tr(archive ? 'Чужие' : 'Чужая', 'Not mine');
  return _ask(context,
      title: archive
          ? tr('Архив из другого источника.\nЧьи тренировки?', 'An archive from another source.\nWhose workouts are they?')
          : tr('Файл из другого источника.\nЧья тренировка?', 'A file from another source.\nWhose workout is it?'),
      info: info,
      yes: mine,
      no: other,
      notes: (pal) => [
            _note(
                pal,
                tr('${archive ? 'войдут' : 'войдёт'} в «Анализ», историю VO₂max и общие участки.',
                    'counted in the Analysis, the VO₂max history and the common stretches.'),
                mine),
            const SizedBox(height: 6),
            _note(
                pal,
                tr('${archive ? 'лягут' : 'ляжет'} в папку Guests. Смотреть можно, в твои расчёты не ${archive ? 'попадут' : 'попадёт'}.',
                    'kept in the Guests folder. To look at only, not counted in your figures.'),
                other),
            const SizedBox(height: 10),
            _note(
                pal,
                tr('Спрошу один раз: следующие файлы с этих часов лягут туда же сами. Передумал — меню ⋮.',
                    'Asked once: the next files from this watch go to the same place. Changed your mind? See the ⋮ menu.')),
          ]);
}

/// The folder has [n] more workouts of the same watch: move them all (true) or this one (false)?
Future<bool?> askMoveAll(BuildContext context, int n, {required bool toGuests}) async {
  final one = await _ask(context,
      title: tr('С этих часов есть ещё тренировки: $n', 'More workouts from this watch: {n}').replaceAll('{n}', '$n'),
      yes: tr('Только эту', 'Only this one'), // the harmless answer first
      no: tr('Перенести все', 'Move all'),
      notes: (pal) => [
            _note(
                pal,
                tr('Если перенести все, следующие файлы с этих часов тоже лягут в папку {f}.',
                        'If you move them all, the next files from this watch go to the {f} folder too.')
                    .replaceAll('{f}', toGuests ? FolderStore.guestsDir : FolderStore.tracksDir)),
          ]);
  return one == null ? null : !one;
}
