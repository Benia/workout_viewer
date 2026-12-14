import 'package:flutter/material.dart';

/// Colors for light and night (80% black) themes.
class Palette {
  final bool dark;
  final Color bg; // around the plot
  final Color surface; // bars, readout
  final Color text;
  final Color muted;
  final Color grid10;
  final Color gridMin;
  final Color zoneLine;
  final Color zoneDigit;
  final Color lap;
  final Color tagBg;
  final Color overviewBg;
  final Color cursor;
  final Color hr;
  final Color pace;
  final Color cad;
  final Color ele;
  final Color hrGap;
  final Color selection;
  final Color excluded;
  final Color appBar;
  final Color title;
  final List<Color> zones; // Z1..Z5
  final Color eleText;
  final Color up;
  final Color down;
  final Color timeAxis;
  final Color distAxis;
  final List<Color> pillZones; // HR cells in the lap table
  final Color pillText;

  const Palette({
    required this.dark,
    required this.bg,
    required this.surface,
    required this.text,
    required this.muted,
    required this.grid10,
    required this.gridMin,
    required this.zoneLine,
    required this.zoneDigit,
    required this.lap,
    required this.tagBg,
    required this.overviewBg,
    required this.cursor,
    required this.hr,
    required this.pace,
    required this.cad,
    required this.ele,
    required this.hrGap,
    required this.selection,
    required this.excluded,
    required this.appBar,
    required this.title,
    required this.zones,
    required this.eleText,
    required this.up,
    required this.down,
    required this.timeAxis,
    required this.distAxis,
    required this.pillZones,
    required this.pillText,
  });

  static const light = Palette(
    dark: false,
    bg: Color(0xFFE8E6E3),
    surface: Colors.white,
    text: Color(0xDD000000),
    muted: Color(0x8A000000),
    grid10: Color(0x17000000),
    gridMin: Color(0x2E000000), // twice the 10-second line
    zoneLine: Color(0x2E000000),
    zoneDigit: Color(0x29000000),
    lap: Color(0xFF263238),
    tagBg: Colors.white,
    overviewBg: Color(0xFFF7F5F2),
    cursor: Color(0xDD000000),
    hr: Color(0xFFC62828),
    pace: Color(0xFF1565C0),
    cad: Color(0xFF757575),
    ele: Color(0xFF8D6E4F),
    hrGap: Color(0xFFFFC400),
    selection: Color(0x331E88E5),
    excluded: Color(0xA6FFFFFF), // haze over non-working laps
    appBar: Color(0xFFDCE9F8),
    title: Color(0xFF0D2A5C),
    zones: [
      Color(0xFFC5D5ED),
      Color(0xFFC5E2C4),
      Color(0xFFEFE1B2),
      Color(0xFFF4D2B6),
      Color(0xFFF5C4C4),
    ],
    eleText: Color(0xFF4E342E),
    up: Color(0xFFD32F2F),
    down: Color(0xFF2E7D32),
    timeAxis: Color(0xFF1B5E20),
    distAxis: Color(0xFF6A1B9A),
    pillZones: [
      Color(0xFF90CAF9),
      Color(0xFFA5D6A7),
      Color(0xFFFFE082),
      Color(0xFFFFB74D),
      Color(0xFFEF9A9A),
    ],
    pillText: Color(0xFF8E0000),
  );

  // close to the Claude app dark look
  static const night = Palette(
    dark: true,
    bg: Color(0xFF151515),
    surface: Color(0xFF1F1F1F),
    text: Color(0xFFE8E6E3),
    muted: Color(0xFF9A9893),
    grid10: Color(0x14FFFFFF),
    gridMin: Color(0x28FFFFFF), // twice the 10-second line
    zoneLine: Color(0x26FFFFFF),
    zoneDigit: Color(0x2EFFFFFF),
    lap: Color(0xFFCFD8DC),
    tagBg: Color(0xFF1F1F1F),
    overviewBg: Color(0xFF1C1C1C),
    cursor: Color(0xFFF0F0F0),
    hr: Color(0xFFFF6B6B),
    pace: Color(0xFF64B5F6),
    cad: Color(0xFFBDBDBD),
    ele: Color(0xFFB08F6E),
    hrGap: Color(0xFFFFD54F),
    selection: Color(0x3364B5F6),
    excluded: Color(0x8C50555C), // haze over non-working laps
    appBar: Color(0xFF1C2330),
    title: Color(0xFFA9C8F0),
    zones: [
      Color(0xFF22334D),
      Color(0xFF224121),
      Color(0xFF4F400E),
      Color(0xFF543012),
      Color(0xFF552121),
    ],
    eleText: Color(0xFFD7B899),
    up: Color(0xFFFF6B6B),
    down: Color(0xFF81C784),
    timeAxis: Color(0xFF81C784),
    distAxis: Color(0xFFCE93D8),
    pillZones: [
      Color(0xFF3D72C4),
      Color(0xFF3E9E3A),
      Color(0xFFC99A00),
      Color(0xFFDB6A0C),
      Color(0xFFDE3A3A),
    ],
    pillText: Color(0xFFFFFFFF),
  );

  static Palette of(bool dark) => dark ? night : light;
}
