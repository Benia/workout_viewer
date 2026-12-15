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
  final Color? _panel;
  final Color? _gap;
  final Color? _barText;

  /// Text and icons on the top bar ([appBar]); the classic theme uses [title] there.
  Color get barText => _barText ?? title;

  /// The 2 px gaps between the panels of the main screen: a tone darker than
  /// the chart's background, so every panel stands apart.
  Color get gap => _gap ?? (dark ? const Color(0xFF0D0D0D) : const Color(0xFFD3D1CD));

  /// 1 px outline of every block of the main screen («Apple style»).
  Color get outline => dark ? const Color(0x47FFFFFF) : const Color(0xFF8D939B);

  /// The three panels round the chart: data line, time / km scales, tools.
  /// The colour theme tints them; classic: plain surface (white by day).
  Color get panel => _panel ?? surface;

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
    Color? panel,
    Color? gap,
    Color? barText,
  })  : _panel = panel,
        _gap = gap,
        _barText = barText;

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
    appBar: Color(0xFFD3D7DC), // classic: metallic grey
    title: Color(0xFF2B3036),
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
    panel: Color(0xFFE6E8EB),
    gap: Color(0xFFCBCED3),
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
    appBar: Color(0xFF272B31), // classic: metallic grey
    title: Color(0xFFC9D0D8),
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

  /// Colour theme chosen in the settings (0 = classic), see [styles].
  static int style = 0;
  static final Map<int, Palette> _made = {};

  /// Same instance for the same theme: painters compare palettes by identity.
  static Palette of(bool dark) {
    final k = style * 2 + (dark ? 1 : 0);
    return _made[k] ??= _styled(dark ? night : light, styles[style.clamp(0, styles.length - 1)], dark);
  }

  static Palette _styled(Palette b, AppStyle st, bool dark) {
    if (st.day == null) return b;
    // a clean solid top bar with white text; light grey panels by day, dark grey at night;
    // everything else (chart, lines, icons) as in the classic theme
    final bar = dark ? st.night! : st.day!;
    return Palette(
      dark: b.dark,
      bg: b.bg,
      surface: b.surface,
      text: b.text,
      muted: b.muted,
      grid10: b.grid10,
      gridMin: b.gridMin,
      zoneLine: b.zoneLine,
      zoneDigit: b.zoneDigit,
      lap: b.lap,
      tagBg: b.tagBg,
      overviewBg: b.overviewBg,
      cursor: b.cursor,
      hr: b.hr,
      pace: b.pace,
      cad: b.cad,
      ele: b.ele,
      hrGap: b.hrGap,
      selection: b.selection,
      excluded: b.excluded,
      appBar: bar,
      // headings elsewhere (cards, dialogs): the theme's colour, readable on the surface
      title: dark ? st.light! : st.day!,
      zones: b.zones,
      eleText: b.eleText,
      up: b.up,
      down: b.down,
      timeAxis: b.timeAxis,
      distAxis: b.distAxis,
      pillZones: b.pillZones,
      pillText: b.pillText,
      panel: dark ? const Color(0xFF242424) : const Color(0xFFF2F2F2),
      barText: Colors.white,
    );
  }

  /// Themes in the colours of popular sports watches, under plain names
  /// (no brand names: they are other companies' trademarks).
  static const styles = [
    AppStyle('classic', 'Классика', 'Classic', null, null, null, Color(0xFF1565C0)),
    AppStyle('graphite', 'Графит', 'Graphite', Color(0xFF263238), Color(0xFF1A2226), Color(0xFF90A4AE), Color(0xFF263238)),
    AppStyle('scarlet', 'Алая', 'Scarlet', Color(0xFFB71C1C), Color(0xFF8E1414), Color(0xFFEF9A9A), Color(0xFFB71C1C)),
    AppStyle('orange', 'Оранжевая', 'Orange', Color(0xFFE65100), Color(0xFFA53A00), Color(0xFFFFB74D), Color(0xFFE65100)),
    AppStyle('blue', 'Голубая', 'Blue', Color(0xFF01579B), Color(0xFF01579B), Color(0xFF4FC3F7), Color(0xFF01579B)),
    AppStyle('lime', 'Лайм', 'Lime', Color(0xFF558B2F), Color(0xFF33691E), Color(0xFFAED581), Color(0xFF558B2F)),
  ];
}

class AppStyle {
  final String id;
  final String ru, en;
  final Color? day, night; // top bar by day / at night; null: the classic colours as they were
  final Color? light; // headings at night (a light tone of the theme)
  final Color seed; // buttons, switches, chips
  const AppStyle(this.id, this.ru, this.en, this.day, this.night, this.light, this.seed);
}
