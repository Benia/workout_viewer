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
  });

  static const light = Palette(
    dark: false,
    bg: Color(0xFFE8E6E3),
    surface: Colors.white,
    text: Color(0xDD000000),
    muted: Color(0x8A000000),
    grid10: Color(0x17000000),
    gridMin: Color(0x6B000000),
    zoneLine: Color(0x2E000000),
    zoneDigit: Color(0x29000000),
    lap: Color(0xFF263238),
    tagBg: Colors.white,
    overviewBg: Color(0xFFF7F5F2),
    cursor: Color(0xDD000000),
    hr: Color(0xFFC62828),
    pace: Color(0xFF1565C0),
    cad: Color(0xFF2E7D32),
    ele: Color(0xFF8D6E4F),
    hrGap: Color(0xFFFFC400),
    selection: Color(0x331E88E5),
    excluded: Color(0x66808080),
    appBar: Color(0xFFDCE9F8),
    title: Color(0xFF0D2A5C),
    zones: [
      Color(0xFFDDE5EE),
      Color(0xFFE6EDC2),
      Color(0xFFF3E5B5),
      Color(0xFFF5D3A8),
      Color(0xFFF4C4C4),
    ],
  );

  static const night = Palette(
    dark: true,
    bg: Color(0xFF333333),
    surface: Color(0xFF3D3D3D),
    text: Color(0xFFE6E6E6),
    muted: Color(0xFFA0A0A0),
    grid10: Color(0x1AFFFFFF),
    gridMin: Color(0x66FFFFFF),
    zoneLine: Color(0x33FFFFFF),
    zoneDigit: Color(0x33FFFFFF),
    lap: Color(0xFFCFD8DC),
    tagBg: Color(0xFF2B2B2B),
    overviewBg: Color(0xFF2B2B2B),
    cursor: Color(0xFFFFFFFF),
    hr: Color(0xFFFF6B6B),
    pace: Color(0xFF64B5F6),
    cad: Color(0xFF81C784),
    ele: Color(0xFFC8A882),
    hrGap: Color(0xFFFFD54F),
    selection: Color(0x3364B5F6),
    excluded: Color(0x80202020),
    appBar: Color(0xFF263445),
    title: Color(0xFFA9C8F0),
    zones: [
      Color(0xFF3B4452),
      Color(0xFF3E4A34),
      Color(0xFF4F4831),
      Color(0xFF574330),
      Color(0xFF573838),
    ],
  );

  static Palette of(bool dark) => dark ? night : light;
}
