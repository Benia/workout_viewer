import 'package:flutter/material.dart';

import '../l10n.dart';
import '../services/folder_store.dart';

/// The system folder picker: for the Runkee folder, or ([workouts]) for a workouts folder on
/// its own. A folder Runkee makes itself (Tracks, Settings, Guests) is not taken: says why and
/// lets choose again. False = nothing chosen.
Future<bool> pickFolder(BuildContext context, {bool workouts = false}) async {
  while (true) {
    if (await (workouts ? FolderStore.pick() : FolderStore.pickRoot())) return true;
    final inner = FolderStore.refused;
    if (inner == null || !context.mounted) return false;
    final again = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text((workouts
                ? tr('{n} — служебная папка Runkee. Выбери папку со своими тренировками.',
                    '{n} is a folder Runkee keeps for itself. Choose the one with your workouts.')
                : tr('{n} — внутренняя папка Runkee. Выбери ту, в которой она лежит.',
                    '{n} is a folder inside the Runkee folder. Choose the one it lies in.'))
            .replaceAll('{n}', inner)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Отмена', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Выбрать папку', 'Choose folder'))),
        ],
      ),
    );
    if (again != true || !context.mounted) return false;
  }
}
