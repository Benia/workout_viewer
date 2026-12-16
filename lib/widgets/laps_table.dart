import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/series_processor.dart';
import 'workout_chart.dart' show fmtHms, fmtPace, longPressHold, speedMode;

/// Lap table filling the whole width.
/// Tap a row -> [onLap]. Tap the round mark -> working / non-working.
/// Long press (+ drag) -> adds laps to the picked ones; a long press elsewhere
/// adds more, so laps need not follow each other. [onShowLaps] shows them,
/// the cross clears the pick ([onPick] with an empty set).
class LapsTable extends StatefulWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final Palette pal;
  final int? selected;
  final Set<int> excluded;
  final Set<int> picked; // lap numbers
  final ValueListenable<bool> help; // the how-to text unfolded
  final ValueChanged<LapStats> onLap;
  final ValueChanged<LapStats> onToggle;
  final VoidCallback? onToggleAll;
  final ValueChanged<Set<int>> onPick;
  final ValueChanged<Set<int>> onShowLaps;

  const LapsTable({
    super.key,
    required this.series,
    required this.zones,
    required this.pal,
    required this.onLap,
    required this.onToggle,
    this.onToggleAll,
    required this.onPick,
    required this.onShowLaps,
    required this.excluded,
    this.picked = const {},
    required this.help,
    this.selected,
  });

  @override
  State<LapsTable> createState() => _LapsTableState();
}

class _LapsTableState extends State<LapsTable> {
  static const _rowH = 38.0;
  // lap (circle with its number), km, time, pace, GAP, HR start, HR avg, HR max, EF,
  // then (when the file has them) power, cadence, ascent
  // column widths, worked out in build from the widest text of each column (fonts are
  // never shrunk: a table wider than the screen scrolls sideways)
  List<double> _cw = List.filled(12, 40);

  final _scroll = ScrollController();
  bool _tabSwipe = false;
  int? _a, _b; // rows of the long press going on now (0-based)
  late Set<int> _picked = {...widget.picked}; // lap numbers picked so far
  Set<int> _base = {}; // picked before the long press going on now

  // ---- GAP, HR at the start, EF per lap (worked out once per workout) -------
  Object? _xKey;
  Map<int, (double?, double?, double?, double?)> _x = {};

  /// Lap number -> (grade-adjusted pace min/km, HR at the lap start, EF m/beat, power W).
  Map<int, (double?, double?, double?, double?)> get _extra {
    final s = widget.series;
    if (identical(_xKey, s)) return _x;
    final out = <int, (double?, double?, double?, double?)>{};
    for (final l in s.laps) {
      final i0 = s.lowerBound(l.startSec);
      var gm = 0.0, gt = 0.0, pw = 0.0, pt = 0.0;
      double? hr0;
      for (var i = math.max(1, i0); i < s.length && s.t[i] < l.endSec; i++) {
        final w = s.power.isEmpty ? null : s.power[i];
        if (w != null && w > 0) {
          final d = math.min(5.0, s.t[i] - s.t[i - 1]);
          if (d > 0) {
            pw += w * d;
            pt += d;
          }
        }
        final h = s.hrRaw[i];
        if (hr0 == null && !h.isNaN && h > 0 && s.t[i] - l.startSec < 30) hr0 = h;
        final dt = s.t[i] - s.t[i - 1];
        if (dt <= 0 || dt > 30) continue;
        final pc = s.paceMin[i];
        if (!pc.isFinite || pc <= 0 || pc >= 15) continue;
        final v = 1000 / (pc * 60);
        // grade over ±10 s: uphill costs about 3.3 % more per 1 % of grade (as in the summary)
        final ia = s.indexNearTime(s.t[i] - 10), ib = s.indexNearTime(s.t[i] + 10);
        final dd = s.dist[ib] - s.dist[ia];
        final g = dd > 5 ? ((s.ele[ib] - s.ele[ia]) / dd).clamp(-0.15, 0.15) : 0.0;
        gm += v * (1 + 3.3 * g) * dt;
        gt += dt;
      }
      final gap = gm > 50 && gt > 0 ? (gt / 60) / (gm / 1000) : null;
      final hr = l.avgHr;
      final ef = gap != null && hr != null && hr > 0 ? (1000 / gap) / hr : null;
      out[l.index] = (gap, hr0, ef, pt > 0 ? pw / pt : null);
    }
    _xKey = s;
    return _x = out;
  }

  void _explain(String title, String text) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.surface,
        title: Text(title, style: TextStyle(color: pal.title)),
        content: Text(text, style: TextStyle(color: pal.text)),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  bool _removing = false; // the long press began on a picked lap: it takes laps off

  /// Picked lap numbers with the long press going on now.
  Set<int> get _all {
    final a = _a, b = _b;
    if (a == null || b == null) return _picked;
    final laps = widget.series.laps;
    final range = {for (var k = math.min(a, b); k <= math.max(a, b); k++) laps[k].index};
    return _removing ? _base.difference(range) : {..._base, ...range};
  }

  void _press(int row) {
    _base = {..._picked};
    // a second long press on a picked lap takes it off again
    _removing = _picked.contains(widget.series.laps[row].index);
    _a = _b = row;
    _picked = _all;
    widget.onPick(_picked);
  }

  void _drag(int row) {
    if (_b == row) return;
    _b = row;
    _picked = _all;
    widget.onPick(_picked);
  }

  void _clear() {
    _a = _b = null;
    _base = {};
    _picked = {};
    widget.onPick(const {});
  }

  /// "2–4, 7, 9"
  static String _label(List<int> nums) {
    final out = <String>[];
    var k = 0;
    while (k < nums.length) {
      var e = k;
      while (e + 1 < nums.length && nums[e + 1] == nums[e] + 1) {
        e++;
      }
      out.add(e == k ? '${nums[k]}' : '${nums[k]}–${nums[e]}');
      k = e + 1;
    }
    return out.join(', ');
  }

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

  Widget _cell(int col, Widget child, {Alignment align = Alignment.center}) => SizedBox(
        width: _cw[col],
        child: Align(alignment: align, child: child),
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
    final laps = widget.series.laps.where((l) => _picked.contains(l.index)).toList();
    var dist = 0.0, time = 0.0, hrS = 0.0, hrW = 0.0, cadS = 0.0, cadW = 0.0, up = 0.0, down = 0.0;
    double? hrMax;
    for (final l in laps) {
      dist += l.distanceM;
      time += l.timeSec;
      if (l.avgHr != null) {
        hrS += l.avgHr! * l.timeSec;
        hrW += l.timeSec;
      }
      if (l.maxHr != null && (hrMax == null || l.maxHr! > hrMax)) hrMax = l.maxHr;
      if (l.avgCad != null) {
        cadS += l.avgCad! * l.timeSec;
        cadW += l.timeSec;
      }
      up += l.ascentM ?? 0;
      down += l.descentM ?? 0;
    }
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
              it('${tr('К', 'L')}${_label([for (final l in laps) l.index])}', pal.text),
              it('${_km(dist)} ${tr('км', 'km')}', pal.text),
              it(fmtHms(time), pal.text),
              it(pace == null ? '–' : fmtPace(pace), pal.pace),
              it('${hrW > 0 ? (hrS / hrW).round() : '–'}/${hrMax?.round() ?? '–'}', pal.hr),
              if (cadW > 0) it('${(cadS / cadW).round()}', pal.cad),
              it('↑${up.round()} ↓${down.round()}', pal.eleText),
            ]),
          ),
        ),
        TextButton(
          onPressed: () => widget.onShowLaps({..._picked}),
          child: Text(tr('Показать', 'Show')),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.close, size: 18, color: pal.text),
          onPressed: () => setState(_clear),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final laps = widget.series.laps;
    if (laps.isEmpty) return Center(child: Text(tr('Нет кругов', 'No laps')));
    final hs = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: pal.text, height: 1.15);
    final cs = TextStyle(fontSize: 13, color: pal.text);
    final heads = [
      '',
      tr('Км', 'Km'),
      tr('Время', 'Time'),
      tr('Темп', 'Pace'),
      'GAP',
      tr('ЧСС\nстарт', 'HR\nstart'),
      tr('ЧСС\nсредн', 'HR\navg'),
      tr('ЧСС\nмакс', 'HR\nmax'),
      'EF',
      tr('Мощность', 'Power'),
      tr('Каденс', 'Cadence'),
      tr('Набор/\nСброс', 'Ascent/\nDescent'),
    ];
    final x = _extra;
    final hasPow = widget.series.hasPower;
    final hasCad = widget.series.hasCadence;
    bool shown(int k) => k < 9 || (k == 9 && hasPow) || (k == 10 && hasCad) || k == 11;
    // widest text per column, at the phone's own font size
    final scaler = MediaQuery.textScalerOf(context);
    double tw(String t, TextStyle st) {
      var w = 0.0;
      for (final line in t.split('\n')) {
        final tp = TextPainter(text: TextSpan(text: line, style: st), textDirection: TextDirection.ltr, textScaler: scaler)
          ..layout();
        w = math.max(w, tp.width);
      }
      return w;
    }
    final ps = cs.copyWith(fontWeight: FontWeight.w700); // text in the coloured pills
    String num0(double? v) => v?.round().toString() ?? '–';
    final cells = <List<(String, TextStyle, double)>>[
      [],
      [for (final l in laps) (_km(l.distanceM), cs, 0.0)],
      [for (final l in laps) (fmtHms(l.timeSec), cs, 0.0)],
      [for (final l in laps) (l.pace == null ? '–' : fmtPace(l.pace!), ps, 10.0)],
      [for (final l in laps) (x[l.index]?.$1 == null ? '–' : fmtPace(x[l.index]!.$1!), ps, 10.0)],
      [for (final l in laps) (num0(x[l.index]?.$2), ps, 10.0)],
      [for (final l in laps) (num0(l.avgHr), ps, 10.0)],
      [for (final l in laps) (num0(l.maxHr), ps, 10.0)],
      [for (final _ in laps) ('0,00', cs, 0.0)],
      [for (final l in laps) (num0(x[l.index]?.$4), cs, 0.0)],
      [for (final l in laps) (num0(l.avgCad), cs, 0.0)],
      [
        for (final l in laps)
          ('${l.ascentM == null ? '–' : '+${l.ascentM!.round()}'} / ${l.descentM == null ? '–' : '-${l.descentM!.round()}'}', cs, 0.0)
      ],
    ];
    final cw = List<double>.filled(12, 0);
    cw[0] = 36;
    for (var k = 1; k < 12; k++) {
      var w = tw(heads[k], hs);
      for (final (t, st, extra) in cells[k]) {
        w = math.max(w, tw(t, st) + extra);
      }
      cw[k] = (w + 10).ceilToDouble(); // 5 on each side
    }
    var total = 12.0; // row padding 6 + 6
    for (var k = 0; k < 12; k++) {
      if (!shown(k)) cw[k] = 0;
      total += cw[k];
    }
    final avail = MediaQuery.of(context).size.width;
    if (total < avail) {
      // room to spare: widen every column alike (the text keeps its size)
      final f = (avail - 12) / (total - 12);
      for (var k = 0; k < 12; k++) {
        cw[k] *= f;
      }
      total = avail;
    }
    _cw = cw;
    final picked = _all;

    return Column(
      children: [
        // how to use the table: unfolds from the (i) next to the "Laps" tab
        ValueListenableBuilder<bool>(
          valueListenable: widget.help,
          builder: (_, open, __) => !open
              ? (widget.series.lapsFromDevice
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                      child: Text(tr('В файле нет кругов — отрезки по 1 км.', 'No laps in file — 1 km splits.'),
                          style: TextStyle(fontSize: 11.5, color: pal.muted)),
                    ))
              : Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                  child: Text(
                    [
                      if (!widget.series.lapsFromDevice)
                        tr('В файле нет кругов — отрезки по 1 км.', 'No laps in file — 1 km splits.'),
                      '• ${tr('Нажатие на круг — переход на него на графике.', 'Tap a lap — go to it on the chart.')}',
                      '• ${tr('Выбор круга/кругов — их выделенное отображение на графике.', 'Picking a lap or laps — they are shown highlighted on the chart.')}',
                      '• ${tr('Удержание пальца на круге и переход по «Показать» — его отображение на графике с инструментами выделения.', 'Hold a lap and press "Show" — it is shown on the chart with the selection tools.')}',
                      '• ${tr('Удержание пальца на круге и его протягивание вверх или вниз — смотри предыдущий пункт.', 'Hold a lap and drag up or down — see the previous point.')}',
                      '• ${tr('Повторное удержание отменяет выделение.', 'Holding again cancels the selection.')}',
                      '• ${tr('Выделенный номер круга — помечает круг как рабочий или нерабочий. Нерабочие круги (разминка, ходьба домой) не учитываются в сводке, рабочем времени, дрейфе, зонах и «Анализе». В таблице они бледные. Пометка сохраняется для этой тренировки (Premium).', 'Highlighted lap number — marks the lap as working or non-working. Non-working laps (warm-up, the walk home) are left out of the summary, working time, drift, zones and the Analysis. They are faded in the table. The mark is kept for this workout (Premium).')}',
                      '• ${tr('Удержание — временно выделяет круги, чтобы посмотреть их на графике и карте и увидеть их суммарные цифры. На расчёты не влияет и не сохраняется', 'Holding — picks laps for a while, to see them on the chart and map and get their totals. It does not change any figures and is not kept')}',
                    ].join('\n'),
                    style: TextStyle(fontSize: 11.5, color: pal.muted),
                  ),
                ),
        ),
        // header and rows scroll sideways together when the table is wider than the screen
        Expanded(
          child: LayoutBuilder(
            builder: (ctx, box) => NotificationListener<ScrollNotification>(
              // dragging past the right end of the table moves on to the next tab (Summary):
              // the sideways scroll of the table would otherwise swallow the swipe
              onNotification: (n) {
                if (n.metrics.axis != Axis.horizontal) return false;
                if (n is ScrollStartNotification) {
                  _tabSwipe = false;
                } else if (n is OverscrollNotification && n.overscroll > 0 && n.dragDetails != null && !_tabSwipe) {
                  _tabSwipe = true;
                  final tc = DefaultTabController.maybeOf(ctx);
                  if (tc != null && tc.index == 0) tc.animateTo(1);
                }
                return false;
              },
              child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: math.max(total, box.maxWidth),
                height: box.maxHeight,
                child: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            for (var k = 0; k < heads.length; k++)
              if (shown(k))
              k == 0
                  ? SizedBox(
                      width: _cw[0],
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
                  : k == 4 || k == 8
                      // GAP and EF: what they mean, on a tap
                      ? SizedBox(
                          width: _cw[k],
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => k == 4
                                ? _explain(
                                    tr('GAP — темп с поправкой на уклон', 'GAP — grade-adjusted pace'),
                                    tr('Каким был бы темп круга по ровному месту при тех же усилиях: подъёмы его ускоряют, '
                                        'спуски замедляют (около 3,3 % на каждый 1 % уклона). Позволяет сравнивать '
                                        'холмистые круги с ровными.',
                                        'The lap pace as it would be on the flat for the same effort: climbs make it faster, '
                                            'descents slower (about 3.3 % per 1 % of grade). Lets hilly laps be compared with flat ones.'))
                                : _explain(
                                    tr('EF — фактор эффективности', 'EF — efficiency factor'),
                                    tr('Скорость с поправкой на уклон (м/мин), делённая на средний пульс круга, — метры '
                                        'на один удар сердца. Чем выше, тем экономичнее бег. При той же нагрузке EF '
                                        'растёт с ростом формы.',
                                        'Grade-adjusted speed (m/min) divided by the lap\'s average heart rate — metres per '
                                            'heart beat. Higher means more economical running; at the same effort EF grows '
                                            'as fitness grows.')),
                            child: Center(
                              child: Text(heads[k],
                                  textAlign: TextAlign.center,
                                  style: hs.copyWith(decoration: TextDecoration.underline, decorationStyle: TextDecorationStyle.dotted)),
                            ),
                          ),
                        )
                      : _cell(k, Text(heads[k], textAlign: TextAlign.center, style: hs), align: Alignment.center),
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
                  ..onLongPressStart = ((d) => setState(() => _press(_rowAt(d.localPosition.dy))))
                  ..onLongPressMoveUpdate = ((d) => setState(() => _drag(_rowAt(d.localPosition.dy))))
                  // the gesture is over: its laps stay picked
                  ..onLongPressEnd = ((_) => setState(() => _a = _b = null)),
              ),
            },
            child: ListView.builder(
              controller: _scroll,
              itemExtent: _rowH,
              itemCount: laps.length,
              itemBuilder: (_, k) {
                final l = laps[k];
                final off = widget.excluded.contains(l.index);
                final inSel = picked.contains(l.index);
                final e = x[l.index];
                final row = Row(children: [
                  // the circle with the lap number is the working / non-working switch
                  SizedBox(
                    width: _cw[0],
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onToggle(l),
                      child: SizedBox.expand(
                        child: Center(
                          child: Container(
                            width: 24,
                            height: 24,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: off ? null : _lapOn,
                              border: Border.all(color: off ? pal.muted : _lapOn, width: 1.5),
                            ),
                            child: FittedBox(
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Text('${l.index}',
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: off ? pal.muted : Colors.white)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _cell(1, Text(_km(l.distanceM), style: cs), align: Alignment.center),
                  _cell(2, Text(fmtHms(l.timeSec), style: cs), align: Alignment.center),
                  _cell(3, _pacePill(l.pace, cs), align: Alignment.center),
                  _cell(4, speedMode ? Text('–', style: cs) : _pacePill(e?.$1, cs), align: Alignment.center),
                  _cell(5, _pill(e?.$2, cs), align: Alignment.center),
                  _cell(6, _pill(l.avgHr, cs), align: Alignment.center),
                  _cell(7, _pill(l.maxHr, cs), align: Alignment.center),
                  _cell(8,
                      Text(e?.$3 == null ? '–' : Lang.num(e!.$3!.toStringAsFixed(2)),
                          style: cs.copyWith(color: pal.dark ? const Color(0xFFFFA726) : const Color(0xFFB07800))),
                      align: Alignment.center),
                  if (hasPow)
                    _cell(9, Text(e?.$4 == null ? '–' : '${e!.$4!.round()}',
                        style: cs.copyWith(color: pal.dark ? const Color(0xFF66BB6A) : const Color(0xFF2E7D32))),
                        align: Alignment.center),
                  if (hasCad)
                    _cell(10, Text(l.avgCad?.round().toString() ?? '–', style: cs.copyWith(color: pal.cad)),
                        align: Alignment.center),
                  _cell(11, Text('${l.ascentM == null ? '–' : '+${l.ascentM!.round()}'} / ${l.descentM == null ? '–' : '-${l.descentM!.round()}'}', style: cs),
                      align: Alignment.center),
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
                ]),
              ),
            )),
          ),
        ),
        if (_picked.isNotEmpty) _summary(),
      ],
    );
  }
}
