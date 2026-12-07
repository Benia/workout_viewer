import 'package:flutter/material.dart';

import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/series_processor.dart';
import 'workout_chart.dart' show fmtHms, fmtPace;

/// Lap table filling the whole width.
/// Tap a row -> [onLap]; long press -> toggle "non-working" ([onToggle]).
class LapsTable extends StatelessWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final Palette pal;
  final int? selected;
  final Set<int> excluded;
  final ValueChanged<LapStats> onLap;
  final ValueChanged<LapStats> onToggle;

  const LapsTable({
    super.key,
    required this.series,
    required this.zones,
    required this.pal,
    required this.onLap,
    required this.onToggle,
    required this.excluded,
    this.selected,
  });

  static const _flex = [5, 8, 10, 8, 8, 8, 7, 6, 6];

  Color _zoneColor(double? hr) {
    if (hr == null) return Colors.transparent;
    final b = zones.bands;
    for (var k = 0; k < b.length; k++) {
      if (hr >= b[k].low && hr < b[k].high) return pal.zones[k];
    }
    return pal.zones.last;
  }

  Widget _cell(int col, Widget child, {Alignment align = Alignment.centerRight}) => Expanded(
        flex: _flex[col],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Align(
            alignment: align,
            child: FittedBox(fit: BoxFit.scaleDown, child: child),
          ),
        ),
      );

  Widget _pill(double? hr, TextStyle st) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: _zoneColor(hr),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(hr?.round().toString() ?? '–',
            style: st.copyWith(color: pal.hr, fontWeight: FontWeight.w800)),
      );

  @override
  Widget build(BuildContext context) {
    final laps = series.laps;
    if (laps.isEmpty) return const Center(child: Text('Нет кругов'));
    final hs = TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: pal.text);
    final cs = TextStyle(fontSize: 15, color: pal.text);
    const heads = ['№', 'км', 'время', 'темп', 'ЧСС ср', 'макс', 'кад', '↑м', '↓м'];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Text(
            (series.lapsFromDevice ? '' : 'В файле нет кругов — отрезки по 1 км. ') +
                'Долгое нажатие на строку — круг рабочий / не рабочий.',
            style: TextStyle(fontSize: 12, color: pal.muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            for (var k = 0; k < heads.length; k++)
              _cell(k, Text(heads[k], style: hs),
                  align: k == 0 ? Alignment.centerLeft : Alignment.centerRight),
          ]),
        ),
        Divider(height: 10, color: pal.muted.withOpacity(0.4)),
        Expanded(
          child: ListView.separated(
            itemCount: laps.length,
            separatorBuilder: (_, __) => Divider(height: 1, color: pal.muted.withOpacity(0.25)),
            itemBuilder: (_, k) {
              final l = laps[k];
              final off = excluded.contains(l.index);
              final row = Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                child: Row(children: [
                  _cell(0, Text('${l.index}', style: hs), align: Alignment.centerLeft),
                  _cell(1,
                      Text((l.distanceM / 1000).toStringAsFixed(2).replaceAll('.', ','), style: cs)),
                  _cell(2, Text(fmtHms(l.timeSec), style: cs)),
                  _cell(
                      3,
                      Text(l.pace == null ? '–' : fmtPace(l.pace!),
                          style: cs.copyWith(color: pal.pace, fontWeight: FontWeight.w700))),
                  _cell(4, _pill(l.avgHr, cs)),
                  _cell(5, _pill(l.maxHr, cs)),
                  _cell(6, Text(l.avgCad?.round().toString() ?? '–',
                      style: cs.copyWith(color: pal.cad))),
                  _cell(7, Text(l.ascentM?.round().toString() ?? '–', style: cs)),
                  _cell(8, Text(l.descentM?.round().toString() ?? '–', style: cs)),
                ]),
              );
              return Material(
                color: selected == l.index ? pal.selection : Colors.transparent,
                child: InkWell(
                  onTap: () => onLap(l),
                  onLongPress: () => onToggle(l),
                  child: off
                      ? Stack(children: [
                          Opacity(opacity: 0.35, child: row),
                          Positioned.fill(
                            child: Align(
                              alignment: Alignment.center,
                              child: Text('не рабочий',
                                  style: TextStyle(
                                      fontSize: 11, color: pal.muted, fontWeight: FontWeight.w700)),
                            ),
                          ),
                        ])
                      : row,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
