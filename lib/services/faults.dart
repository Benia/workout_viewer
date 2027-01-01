import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../flavor.dart';
import '../l10n.dart';

/// One failure, or several of a kind in a row.
class Fault {
  final int first;
  int last; // ms since epoch
  int n;
  final String place, why;
  final String? stack; // of an error nobody expected: addresses, to be read with the symbols of the build
  Fault(this.first, this.last, this.n, this.place, this.why, [this.stack]);

  List<Object?> toJson() => [first, last, n, place, why, stack];
  static Fault of(List<dynamic> j) =>
      Fault(j[0] as int, j[1] as int, j[2] as int, j[3] as String, j[4] as String, j.length > 5 ? j[5] as String? : null);

  String get name => switch (place) {
        'weather' => tr('Погода', 'Weather'),
        'map' => tr('Карта', 'Map'),
        'folder' => tr('Папка с тренировками', 'Workouts folder'),
        'save' => tr('Запись в папку', 'Saving to the folder'),
        'open' => tr('Открытие тренировки', 'Opening a workout'),
        'analysis' => tr('Анализ', 'Analysis'),
        'stretches' => tr('Общие участки', 'Common stretches'),
        'vo2' => tr('История VO₂max', 'VO₂max history'),
        'update' => tr('Обновление', 'Update'),
        'share' => tr('Поделиться', 'Share'),
        'settings' => tr('Настройки', 'Settings'),
        'screen' => tr('Экран', 'Screen'),
        _ => tr('Приложение', 'The app'),
      };
}

/// Lab: what failed and was passed over in silence. The last 200, with no places on the map, addresses
/// or keys in them. In the Play build it does nothing.
class Faults {
  static const _k = 'faults', most = 200;
  static List<Fault>? _all;
  static bool _saving = false, _again = false;

  /// Newest last.
  static List<Fault> get all => _all ?? const [];

  static Future<void> load() async {
    if (!isLab || _all != null) return;
    final early = <Fault>[];
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_k);
      if (raw != null) early.addAll([for (final e in jsonDecode(raw) as List) Fault.of(e as List)]);
    } catch (_) {} // a spoilt journal starts over
    _all = [...early, ..._waiting];
    _waiting.clear();
  }

  static final _waiting = <Fault>[]; // before the journal is read

  static void add(String place, Object error, [StackTrace? stack]) {
    if (!isLab) return;
    final list = _all ?? _waiting, now = DateTime.now().millisecondsSinceEpoch, why = reason(error);
    final old = list.lastWhere((f) => f.place == place && f.why == why && now - f.last < 3600000,
        orElse: () => Fault(0, 0, 0, '', ''));
    if (old.n > 0) {
      old
        ..last = now
        ..n += 1;
    } else {
      list.add(Fault(now, now, 1, place, why, stack == null ? null : _short(stack)));
      if (list.length > most) list.removeRange(0, list.length - most);
    }
    _save();
  }

  /// In a few words; an address on the net, a file's path and numbers like coordinates never get in.
  static String reason(Object e) {
    if (e is TimeoutException) return tr('нет ответа', 'no answer');
    if (e is HttpException && int.tryParse(e.message) != null) return '${tr('ответ', 'answer')} ${e.message}';
    if (e is SocketException || e is HandshakeException || e is http.ClientException || e is HttpException) {
      return tr('нет связи', 'no connection');
    }
    if (e is FileSystemException) return '${tr('файл', 'file')}: ${clean(e.osError?.message ?? e.message)}';
    if (e is PlatformException) return '${tr('система', 'system')}: ${clean('${e.code} ${e.message ?? ''}')}';
    if (e is MissingPluginException) return '${tr('система', 'system')}: plugin';
    if (e is FormatException) return '${tr('не разобрать', 'cannot be read')}: ${clean(e.message)}';
    return clean('$e');
  }

  static String clean(String s) {
    var t = s
        .replaceAll(RegExp(r'\b[a-z]+://\S+', caseSensitive: false), '…')
        .replaceAll(RegExp(r'(/[^\s/:]+){2,}'), '…')
        .replaceAll(RegExp(r'-?\d+[.,]\d{3,}'), '…')
        .replaceAll(RegExp(r'[A-Za-z0-9_-]{24,}'), '…')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (t.length > 90) t = '${t.substring(0, 90)}…';
    return t.isEmpty ? '?' : t;
  }

  static String _short(StackTrace s) => '$s'.split('\n').where((l) => l.trimLeft().startsWith('#') || l.contains('isolate_')).take(8).join('\n');

  static Future<void> _save() async {
    if (_all == null) return; // will be written with the next one after the journal is read
    if (_saving) {
      _again = true;
      return;
    }
    _saving = true;
    try {
      do {
        _again = false;
        await (await SharedPreferences.getInstance()).setString(_k, jsonEncode([for (final f in all) f.toJson()]));
      } while (_again);
    } catch (_) {
    } finally {
      _saving = false;
    }
  }

  /// Errors nobody caught: into the journal too, and on as before.
  static void watch() {
    if (!isLab) return;
    final was = FlutterError.onError;
    FlutterError.onError = (d) {
      add('screen', d.exception, d.stack);
      was?.call(d);
    };
    PlatformDispatcher.instance.onError = (e, s) {
      add('app', e, s);
      return false;
    };
    unawaited(load());
  }

  @visibleForTesting
  static void reset() {
    _all = null;
    _waiting.clear();
  }
}
