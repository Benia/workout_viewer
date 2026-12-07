import 'package:flutter/material.dart';

import '../models/hr_zones.dart';
import '../services/series_processor.dart';
import 'workout_chart.dart' show fmtHms, fmtPace;

/// Lap table. Tap a row -> [onLap].
class LapsTable extends StatelessWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final int? selected;
  final ValueChanged<LapStats> onLap;

  const LapsTable({
    super.key,
    required this.series,
    required this.zones,
    required this.onLap,
    this.selected,
  });

  Color _zoneColor(double? hr) {
    if (hr == null) return Colors.transparent;
    for (final b in zones.bands) {
      if (hr >= b.low && hr < b.high) return b.color;
    }
    return zones.bands.last.color;
  }

  @override
  Widget build(BuildContext context) {
    final laps = series.laps;
    if (laps.isEmpty) {
      return const Center(child: Text('Нет кругов'));
    }
    const hs = TextStyle(fontSize: 12, fontWeight: FontWeight.w700);
    const cs = TextStyle(fontSize: 13);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!series.lapsFromDevice)
          const Padding(
            padding: EdgeInsets.all(6),
            child: Text('В файле нет кругов — показаны отрезки по 1 км',
                style: TextStyle(fontSize: 12, color: Colors.black54)),
          ),
        Flexible(
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                showCheckboxColumn: false,
                headingRowHeight: 32,
                dataRowMinHeight: 34,
                dataRowMaxHeight: 38,
                columnSpacing: 14,
                horizontalMargin: 10,
                columns: const [
                  DataColumn(label: Text('№', style: hs)),
                  DataColumn(label: Text('км', style: hs), numeric: true),
                  DataColumn(label: Text('время', style: hs), numeric: true),
                  DataColumn(label: Text('темп', style: hs), numeric: true),
                  DataColumn(label: Text('ЧСС ср', style: hs), numeric: true),
                  DataColumn(label: Text('макс', style: hs), numeric: true),
                  DataColumn(label: Text('кад', style: hs), numeric: true),
                  DataColumn(label: Text('↑м', style: hs), numeric: true),
                  DataColumn(label: Text('↓м', style: hs), numeric: true),
                ],
                rows: [
                  for (final l in laps)
                    DataRow(
                      selected: selected == l.index,
                      onSelectChanged: (_) => onLap(l),
                      cells: [
                        DataCell(Text('${l.index}', style: hs)),
                        DataCell(Text(
                            (l.distanceM / 1000).toStringAsFixed(2).replaceAll('.', ','),
                            style: cs)),
                        DataCell(Text(fmtHms(l.timeSec), style: cs)),
                        DataCell(Text(l.pace == null ? '–' : fmtPace(l.pace!),
                            style: cs.copyWith(
                                color: const Color(0xFF1565C0), fontWeight: FontWeight.w600))),
                        DataCell(Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: _zoneColor(l.avgHr),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(l.avgHr?.round().toString() ?? '–',
                              style: cs.copyWith(
                                  color: const Color(0xFFC62828), fontWeight: FontWeight.w700)),
                        )),
                        DataCell(Text(l.maxHr?.round().toString() ?? '–', style: cs)),
                        DataCell(Text(l.avgCad?.round().toString() ?? '–',
                            style: cs.copyWith(color: const Color(0xFF2E7D32)))),
                        DataCell(Text(l.ascentM?.round().toString() ?? '–', style: cs)),
                        DataCell(Text(l.descentM?.round().toString() ?? '–', style: cs)),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
