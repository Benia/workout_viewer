import 'package:flutter/foundation.dart';

/// Interface language: 'ru', 'en', 'de' or 'ro'.
class Lang {
  static final code = ValueNotifier<String>('ru');
  static bool get ru => code.value == 'ru';
  static bool get de => code.value == 'de';

  /// Language of the phone, if we have it; English otherwise.
  static String fromSystem(String phoneLang) =>
      names.containsKey(phoneLang) ? phoneLang : 'en';

  /// Decimal comma for Russian and German.
  static String num(String s) => code.value == 'en' ? s : s.replaceAll('.', ',');

  static const names = {
    'ru': 'Русский',
    'en': 'English',
    'de': 'Deutsch',
    'ro': 'Română',
  };
}

/// Russian text, English text; German and Romanian come from [_de] / [_ro]
/// keyed by the English text (English is used if a line is missing).
String tr(String ru, String en) {
  switch (Lang.code.value) {
    case 'en':
      return en;
    case 'de':
      return _de[en] ?? en;
    case 'ro':
      return _ro[en] ?? en;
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
  'pause': 'Pause',
  'Enter the verification code Garmin sent.': 'Gib den Bestätigungscode von Garmin ein.',
  'Unofficial sign-in, as third-party tools do. The password is not stored — only the sign-in key. Garmin may change the sign-in at any time.':
      'Inoffizielle Anmeldung wie bei Drittanbieter-Tools. Das Passwort wird nicht gespeichert — nur der Anmeldeschlüssel. Garmin kann die Anmeldung jederzeit ändern.',
  'laps': 'Runden',
  'Settings': 'Einstellungen',
  'Appearance': 'Darstellung',
  'Theme': 'Design',
  'Light': 'Hell',
  'Night': 'Nacht',
  'Data': 'Daten',
  'Workouts folder': 'Trainingsordner',
  'Not selected': 'Nicht gewählt',
  'Remove folder': 'Ordner entfernen',
  'Folder': 'Ordner',
  'Folder is empty': 'Der Ordner ist leer',
  'Workouts from Garmin and from other apps are saved here; all files in it are listed in the app.':
      'Trainings aus Garmin und anderen Apps werden hier gespeichert; alle Dateien darin erscheinen in der App.',
};

const _ro = <String, String>{
  'Cannot open': 'Nu se poate deschide',
  'Running': 'Alergare',
  'Cycling': 'Ciclism',
  'Hiking': 'Drumeție',
  'Walking': 'Mers',
  'Swimming': 'Înot',
  'Other': 'Altele',
  'Sign out': 'Deconectare',
  'Unofficial sign-in, as third-party tools do. The password is not stored — only the sign-in key. Garmin may change the sign-in at any time.':
      'Autentificare neoficială, ca la aplicațiile terțe. Parola nu se salvează — doar cheia de acces. Garmin poate schimba autentificarea oricând.',
  'Password': 'Parolă',
  'Sign in': 'Conectare',
  'Enter the verification code Garmin sent.': 'Introdu codul de verificare trimis de Garmin.',
  'Code': 'Cod',
  'Verify': 'Confirmă',
  'All': 'Toate',
  'Load more': 'Încarcă mai multe',
  'km': 'km',
  'Auto rotate': 'Rotire automată',
  'Portrait': 'Vertical',
  'Landscape': 'Orizontal',
  'Laps': 'Ture',
  'Open file': 'Deschide fișier',
  'HR zones': 'Zone de puls',
  'Recent': 'Recente',
  'Light theme': 'Temă luminoasă',
  'Night theme': 'Temă de noapte',
  'Language': 'Limbă',
  'Screen orientation': 'Orientarea ecranului',
  'Selected': 'Selectat',
  'Segment': 'Segment',
  'Tap — cursor, double tap — map, long press + drag — segment':
      'Atinge — cursor, dublu — hartă, apăsare lungă + tragere — segment',
  'L': 'T',
  'bpm': 'bpm',
  '/km': '/km',
  'spm': 'pași/min',
  'm': 'm',
  'avg': 'med',
  'max': 'max',
  'Zoom out': 'Micșorează',
  'Normal scale': 'Scară normală',
  'Zoom in': 'Mărește',
  'Whole workout': 'Tot antrenamentul',
  'Cadence': 'Cadență',
  'Map': 'Hartă',
  'Runner in the middle': 'Alergătorul în centru',
  'Chart full screen': 'Grafic pe tot ecranul',
  'Nothing yet': 'Nimic încă',
  'Open a FIT file from the watch (or GPX / CSV, ZIP is fine).\nOr use Share / Open with → Runkee.\nReady-made PNG charts open too.':
      'Deschide un fișier FIT de pe ceas (sau GPX / CSV, merge și ZIP).\nSau prin Partajare / Deschide cu → Runkee.\nSe deschid și grafice PNG gata făcute.',
  'Zone upper limits (bpm):': 'Limitele superioare ale zonelor (bpm):',
  'Z1 up to': 'Z1 până la',
  'Z2 up to': 'Z2 până la',
  'Z3 up to': 'Z3 până la',
  'Z4 up to (above = Z5)': 'Z4 până la (peste = Z5)',
  'Max HR (dashed line)': 'Puls maxim (linie punctată)',
  'Save': 'Salvează',
  'pause': 'pauză',
  'not working': 'tură nelucrătoare',
  'Show': 'Arată',
  'No laps': 'Nu sunt ture',
  'time': 'timp',
  'pace': 'ritm',
  'HR avg': 'puls med',
  'cad': 'cad',
  'No laps in file — 1 km splits.': 'Fișierul nu are ture — segmente de 1 km.',
  '● — working lap; tap it to toggle.': '● — tură de lucru; atinge pentru a comuta.',
  'Tap a row — show the lap on the chart and map.': 'Atinge un rând — tura pe grafic și pe hartă.',
  'Long press + drag — select several laps.': 'Apăsare lungă + tragere — selectează mai multe ture.',
  'No GPS in file': 'Fișierul nu are GPS',
  'laps': 'ture',
  'Settings': 'Setări',
  'Appearance': 'Aspect',
  'Theme': 'Temă',
  'Light': 'Luminoasă',
  'Night': 'Noapte',
  'Data': 'Date',
  'Workouts folder': 'Dosarul antrenamentelor',
  'Not selected': 'Neales',
  'Remove folder': 'Elimină dosarul',
  'Folder': 'Dosar',
  'Folder is empty': 'Dosarul este gol',
  'Workouts from Garmin and from other apps are saved here; all files in it are listed in the app.':
      'Antrenamentele din Garmin și din alte aplicații se salvează aici; toate fișierele din el apar în aplicație.',
};
