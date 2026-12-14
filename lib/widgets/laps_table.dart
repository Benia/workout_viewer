import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/series_processor.dart';
import 'workout_chart.dart' show fmtHms, fmtPace, longPressHold, speedMode;

/// Lap table filling the whole width.
/// Tap a row -> [onLap]. Tap the round mark -> working / non-working.
/// Long press + drag -> select several laps; [onShowRange] shows them.
class LapsTable extends StatefulWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final Palette pal;
  final int? selected;
  final Set<int> excluded;
  final ValueChanged<LapStats> onLap;
  final ValueChanged<LapStats> onToggle;
  final VoidCallback? onToggleAll;
  final void Function(double t0, double t1) onShowRange;

  const LapsTable({
    super.key,
    required this.series,
    required this.zones,
    required this.pal,
    required this.onLap,
    required this.onToggle,
    this.onToggleAll,
    required this.onShowRange,
    required this.excluded,
    this.selected,
  });

  @override
  State<LapsTable> createState() => _LapsTableState();
}

class _LapsTableState extends State<LapsTable> {
  static const _rowH = 38.0;
  static const _flex = [4, 4, 7, 9, 7, 7, 7, 6, 5, 5];

  final _scroll = ScrollController();
  int? _a, _b; // selected lap rows (0-based)

  Palette get pal => widget.pal;
  /// Green working-lap marks (not the cadence colour, which is grey now).
  Color get _lapOn => pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Color _zoneColor(double? hr) {
    if (hr == null) return Colors.transparent;
    final z = widget.zones;
    return zoneColorOf(pal.pillZones, z.zoneOf(hr), z.count);
  }

  /// Pace with its pace-zone colour behind it.
  Widget _pacePill(double? pace, TextStyle st) {
    if (pace == null || !pace.isFinite) return Text('–', style: st);
    final z = widget.zones;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: speedMode ? pal.pace.withOpacity(0.25) : zoneColorOf(pal.pillZones, z.paceZoneOf(pace), z.paceCount),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(fmtPace(pace), style: st.copyWith(color: pal.pillText, fontWeight: FontWeight.w700)),
    );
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
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: _zoneColor(hr),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(hr?.round().toString() ?? '–',
            style: st.copyWith(color: pal.pillText, fontWeight: FontWeight.w700)),
      );

  int _rowAt(double dy) {
    final n = widget.series.laps.length;
    final i = ((dy + _scroll.offset) / _rowH).floor();
    return i.clamp(0, n - 1);
  }

  String _km(double m) {
    return Lang.num((m / 1000).toStringAsFixed(2));
  }

  Widget _summary() {
    final laps = widget.series.laps;
    final lo = math.min(_a!, _b!), hi = math.max(_a!, _b!);
    final first = laps[lo], last = laps[hi];
    var dist = 0.0, time = 0.0;
    for (var k = lo; k <= hi; k++) {
      dist += laps[k].distanceM;
      time += laps[k].timeSec;
    }
    final st = widget.series.rangeStats(first.startSec, last.endSec);
    final pace = dist > 20 ? (time / 60) / (dist / 1000) : null;
    final ts = TextStyle(fontSize: 13, color: pal.text);
    Widget it(String v, Color c) => Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Text(v, style: ts.copyWith(color: c, fontWeight: FontWeight.w700)),
        );
    return Container(
      color: pal.selection,
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              it('${tr('К', 'L')}${first.index}–${last.index}', pal.text),
              it('${_km(dist)} ${tr('км', 'km')}', pal.text),
              it(fmtHms(time), pal.text),
              it(pace == null ? '–' : fmtPace(pace), pal.pace),
              it('${st.avgHr?.round() ?? '–'}/${st.maxHr?.round() ?? '–'}', pal.hr),
              if (st.avgCad != null) it('${st.avgCad!.round()}', pal.cad),
              it('↑${st.ascentM?.round() ?? 0} ↓${st.descentM?.round() ?? 0}', pal.eleText),
            ]),
          ),
        ),
        TextButton(
          onPressed: () => widget.onShowRange(first.startSec, last.endSec),
          child: Text(tr('Показать', 'Show')),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.close, size: 18, color: pal.text),
          onPressed: () => setState(() => _a = _b = null),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final laps = widget.series.laps;
    if (laps.isEmpty) return Center(child: Text(tr('Нет кругов', 'No laps')));
    final hs = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: pal.text);
    final cs = TextStyle(fontSize: 13, color: pal.text);
    final heads = [
      '',
      '№',
      tr('км', 'km'),
      tr('время', 'time'),
      tr('темп', 'pace'),
      tr('ЧСС ср', 'HR avg'),
      tr('макс', 'max'),
      tr('кад', 'cad'),
      '↑${tr('м', 'm')}',
      '↓${tr('м', 'm')}',
    ];
    final lo = _a == null ? -1 : math.min(_a!, _b!);
    final hi = _a == null ? -1 : math.max(_a!, _b!);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Text(
            [
              if (!widget.series.lapsFromDevice)
                tr('В файле нет кругов — отрезки по 1 км.', 'No laps in file — 1 km splits.'),
              tr('● — рабочий круг; нажми на него, чтобы переключить.',
                  '● — working lap; tap it to toggle.'),
              tr('● в шапке — все круги сразу.', '● in the header — all laps at once.'),
              tr('Нажатие на строку — круг на графике и карте.',
                  'Tap a row — show the lap on the chart and map.'),
              tr('Долгое нажатие + протяжка — выделить несколько кругов.',
                  'Long press + drag — select several laps.'),
            ].join('\n'),
            style: TextStyle(fontSize: 11.5, color: pal.muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            for (var k = 0; k < heads.length; k++)
              k == 0
                  ? Expanded(
                      flex: _flex[0],
                      // select / clear all
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onToggleAll,
                        child: Center(
                          child: Icon(
                              widget.excluded.isEmpty ? Icons.check_circle : Icons.radio_button_unchecked,
                              size: 20,
                              color: widget.excluded.isEmpty ? _lapOn : pal.muted),
                        ),
                      ),
                    )
                  : _cell(k, Text(heads[k], style: hs),
                      align: k <= 1 ? Alignment.centerLeft : Alignment.centerRight),
          ]),
        ),
        Divider(height: 8, color: pal.muted.withOpacity(0.4)),
        Expanded(
          child: RawGestureDetector(
            gestures: {
              LongPressGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(duration: longPressHold),
                (r) => r
                  ..onLongPressStart = ((d) => setState(() => _a = _b = _rowAt(d.localPosition.dy)))
                  ..onLongPressMoveUpdate = ((d) => setState(() => _b = _rowAt(d.localPosition.dy))),
              ),
            },
            child: ListView.builder(
              controller: _scroll,
              itemExtent: _rowH,
              itemCount: laps.length,
              itemBuilder: (_, k) {
                final l = laps[k];
                final off = widget.excluded.contains(l.index);
                final inSel = k >= lo && k <= hi;
                final row = Row(children: [
                  // the whole first cell is the working / non-working switch
                  Expanded(
                    flex: _flex[0],
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onToggle(l),
                      child: SizedBox.expand(
                        child: Center(
                          child: Icon(off ? Icons.radio_button_unchecked : Icons.check_circle,
                              size: 20, color: off ? pal.muted : _lapOn),
                        ),
                      ),
                    ),
                  ),
                  _cell(1, Text('${l.index}', style: hs), align: Alignment.centerLeft),
                  _cell(2, Text(_km(l.distanceM), style: cs)),
                  _cell(3, Text(fmtHms(l.timeSec), style: cs)),
                  _cell(4, _pacePill(l.pace, cs)),
                  _cell(5, _pill(l.avgHr, cs)),
                  _cell(6, _pill(l.maxHr, cs)),
                  _cell(7,
                      Text(l.avgCad?.round().toString() ?? '–', style: cs.copyWith(color: pal.cad))),
                  _cell(8, Text(l.ascentM?.round().toString() ?? '–', style: cs)),
                  _cell(9, Text(l.descentM?.round().toString() ?? '–', style: cs)),
                ]);
                return Container(
                  decoration: BoxDecoration(
                    color: inSel
                        ? pal.selection
                        : (widget.selected == l.index ? pal.selection.withOpacity(0.12) : null),
                    border: Border(
                        bottom: BorderSide(color: pal.muted.withOpacity(0.2), width: 0.5)),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: InkWell(
                    onTap: () => widget.onLap(l),
                    child: Opacity(opacity: off ? 0.4 : 1, child: row),
                  ),
                );
              },
            ),
          ),
        ),
        if (_a != null) _summary(),
      ],
    );
  }
}
