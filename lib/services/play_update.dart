import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';

/// Google Play copy: asks the store whether a newer build is waiting and offers
/// to install it (Play shows its own screen). Asks at most once a day for the
/// same build. Any failure (sideloaded copy, no Play, offline) is silent.
class PlayUpdate {
  static const _ch = MethodChannel('runkee/playupdate');

  static Future<void> offer(BuildContext context) async {
    try {
      final code = await _ch.invokeMethod<int>('check') ?? 0;
      if (code <= 0 || !context.mounted) return;
      final prefs = await SharedPreferences.getInstance();
      final day = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
      final last = prefs.getString('pu_last') ?? '';
      if (last == '$code|$day') return;
      await prefs.setString('pu_last', '$code|$day');
      if (!context.mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('Новая версия Runkee', 'A new version of Runkee')),
          content: Text(tr(
              'В Google Play доступно обновление. Установить сейчас?',
              'An update is available in Google Play. Install it now?')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(tr('Позже', 'Later'))),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(tr('Обновить', 'Update'))),
          ],
        ),
      );
      if (go == true) await _ch.invokeMethod('start');
    } catch (_) {}
  }
}
