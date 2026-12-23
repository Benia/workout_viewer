import 'package:flutter/material.dart';

import '../l10n.dart';
import '../services/updater.dart';

/// Downloads the update with a progress dialog and opens the installer.
Future<void> runUpdate(BuildContext context, UpdateInfo u) async {
  final progress = ValueNotifier<double>(0);
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('Runkee ${u.version}'),
      content: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
          LinearProgressIndicator(value: v > 0 ? v : null),
          const SizedBox(height: 8),
          Text('${tr('Загрузка', 'Downloading')} ${(v * 100).round()} %'),
          const SizedBox(height: 12),
          Text(
              tr('Для установки Runkee закроется. Открой его снова из уведомления или значком.',
                  'Runkee closes to install the update. Open it again from the notification or by its icon.'),
              style: const TextStyle(fontSize: 13)),
        ]),
      ),
    ),
  );
  await Updater.prepareNotice();
  String? path;
  String? error;
  try {
    path = await Updater.download(u, (v) => progress.value = v);
  } catch (e) {
    error = '$e';
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  if (path == null) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${tr('Не удалось скачать обновление', 'Download failed')}: $error')));
    return;
  }
  final r = await Updater.install(path);
  if (!context.mounted) return;
  if (r == 'permission') {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text(tr('Разреши установку из Runkee, вернись и нажми «Обновить» ещё раз.',
          'Allow installs from Runkee, come back and tap Update again.')),
    ));
  }
}

/// Banner offering a newer version.
void showUpdateBanner(BuildContext context, UpdateInfo u) {
  final m = ScaffoldMessenger.of(context);
  m.showMaterialBanner(MaterialBanner(
    leading: const Icon(Icons.system_update, color: Color(0xFF1565C0)),
    content: Text('${tr('Доступна версия', 'Version available')} ${u.version}'),
    actions: [
      TextButton(
        onPressed: () => m.hideCurrentMaterialBanner(),
        child: Text(tr('Позже', 'Later')),
      ),
      FilledButton(
        onPressed: () {
          m.hideCurrentMaterialBanner();
          runUpdate(context, u);
        },
        child: Text(tr('Обновить', 'Update')),
      ),
    ],
  ));
}
