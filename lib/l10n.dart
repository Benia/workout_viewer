import 'package:flutter/foundation.dart';

/// Interface language: 'ru', 'en' or 'de'.
class Lang {
  static final code = ValueNotifier<String>('ru');
  static bool get ru => code.value == 'ru';
  static bool get de => code.value == 'de';

  /// Decimal comma for Russian and German.
  static String num(String s) => code.value == 'en' ? s : s.replaceAll('.', ',');

  static const names = {'ru': 'Русский', 'en': 'English', 'de': 'Deutsch'};
}

/// Russian text, English text; German comes from [_de] keyed by the English text.
String tr(String ru, String en) {
  switch (Lang.code.value) {
    case 'en':
      return en;
    case 'de':
      return _de[en] ?? en;
    default:
      return ru;
  }
}

const _de = <String, String>{
  'Cannot open': 'Öffnen nicht möglich',
  'km': 'km',
  'Laps': 'Runden',
  'Open file': 'Datei öffnen',
  'HR zones': 'HF-Zonen',
  'Recent': 'Zuletzt',
  'Light theme': 'Helles Design',
  'Night theme': 'Nachtmodus',
  'Language': 'Sprache',
  'Selected': 'Auswahl',
  'Segment': 'Abschnitt',
  'Tap — cursor, double tap — map, long press + drag — segment':
      'Tippen — Cursor, doppelt — Karte, lang drücken + ziehen — Abschnitt',
  'L': 'R',
  'bpm': 'S/min',
  '/km': '/km',
  'spm': 'Schr/min',
  'm': 'm',
  'avg': 'Ø',
  'max': 'max',
  'Zoom out': 'Verkleinern',
  'Normal scale': 'Normaler Maßstab',
  'Zoom in': 'Vergrößern',
  'Whole workout': 'Ganzes Training',
  'Cadence': 'Kadenz',
  'Map': 'Karte',
  'Nothing yet': 'Noch nichts',
  'Open a FIT file from the watch (or GPX / CSV, ZIP is fine).\nOr use Share / Open with → Runkee.\nReady-made PNG charts open too.':
      'Öffne eine FIT-Datei der Uhr (oder GPX / CSV, auch ZIP).\nOder über Teilen / Öffnen mit → Runkee.\nFertige PNG-Diagramme gehen auch.',
  'Zone upper limits (bpm):': 'Obergrenzen der Zonen (S/min):',
  'Z1 up to': 'Z1 bis',
  'Z2 up to': 'Z2 bis',
  'Z3 up to': 'Z3 bis',
  'Z4 up to (above = Z5)': 'Z4 bis (darüber = Z5)',
  'Max HR (dashed line)': 'Max. HF (gestrichelte Linie)',
  'Save': 'Speichern',
  'not working': 'keine Arbeitsrunde',
  'Show': 'Zeigen',
  'No laps': 'Keine Runden',
  'time': 'Zeit',
  'pace': 'Pace',
  'HR avg': 'HF Ø',
  'cad': 'Kad',
  'No laps in file — 1 km splits.': 'Keine Runden in der Datei — 1-km-Abschnitte.',
  '● — working lap; tap it to toggle.': '● — Arbeitsrunde; antippen zum Umschalten.',
  'Tap a row — show the lap on the chart and map.':
      'Zeile antippen — Runde in Diagramm und Karte zeigen.',
  'Long press + drag — select several laps.': 'Lang drücken + ziehen — mehrere Runden wählen.',
  'No GPS in file': 'Kein GPS in der Datei',
  'All': 'Alle',
  'Running': 'Laufen',
  'Cycling': 'Radfahren',
  'Hiking': 'Wandern',
  'Walking': 'Gehen',
  'Swimming': 'Schwimmen',
  'Other': 'Andere',
  'Sign out': 'Abmelden',
  'Password': 'Passwort',
  'Sign in': 'Anmelden',
  'Code': 'Code',
  'Verify': 'Bestätigen',
  'Load more': 'Mehr laden',
  'Screen orientation': 'Bildschirmausrichtung',
  'Auto rotate': 'Automatisch drehen',
  'Portrait': 'Hochformat',
  'Landscape': 'Querformat',
  'Chart full screen': 'Diagramm im Vollbild',
  'Runner in the middle': 'Läufer in der Mitte',
};
