import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../services/workout_stats.dart';
import '../services/settings_store.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/series_processor.dart';
import '../services/weather.dart';
import 'wind.dart';
import 'window_frame.dart';
import 'workout_chart.dart' show speedMode;

String _num(double v, [int digits = 1]) => Lang.num(v.toStringAsFixed(digits));

/// Weather emoji for a moment; empty when the sky is not known.
String weatherIcon(WeatherPoint w) {
  switch (w.condition) {
    case 0:
      return '☀';
    case 1:
      return '⛅';
    case 2 || 22:
      return '☁';
    case 3 || 13 || 15 || 16 || 17:
      return '🌧';
    case 4 || 7 || 12 || 18 || 19 || 20 || 21:
      return '🌨';
    case 6 || 14:
      return '⛈';
    case 8 || 11:
      return '🌫';
  }
  if ((w.precip ?? 0) > 0.2) return w.temp <= 0 ? '🌨' : '🌧';
  final c = w.cloud;
  if (c == null) return '';
  return c > 70 ? '☁' : (c > 30 ? '⛅' : '☀');
}

/// Block look of the cards: the old soft cards, or (switch «Outlined blocks», on by
/// default) a thin 1 px outline, 4 px corners and 2 px gaps.
bool get _outlined => SettingsStore.apple.value;
BoxDecoration blockDeco(Palette pal) => _outlined
    ? BoxDecoration(
        color: pal.dark ? const Color(0xFF262626) : pal.panel,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: pal.outline, width: 1),
      )
    : BoxDecoration(
        color: pal.dark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.muted.withOpacity(0.18)),
      );
double blockGap() => _outlined ? 2 : 12;

/// Popup menu: outlined, 4 px corners (null = the default look).
ShapeBorder? blockMenuShape(Palette pal) => _outlined
    ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(4), side: BorderSide(color: pal.outline, width: 1))
    : null;

/// Bottom sheet: the same outline, rounded at the top only.
ShapeBorder? blockSheetShape(Palette pal) => _outlined
    ? RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
        side: BorderSide(color: pal.outline, width: 1))
    : null;

/// Dialog: [old] corner radius, or the outlined 4 px block.
ShapeBorder blockDialogShape(Palette pal, double old) => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(_outlined ? 4 : old),
    side: _outlined ? BorderSide(color: pal.outline, width: 1) : windowRim(pal.dark));
EdgeInsets blockListPad(double top, double bottom) =>
    _outlined ? EdgeInsets.fromLTRB(2, 2, 2, bottom) : EdgeInsets.fromLTRB(12, top, 12, bottom);

/// Rounded block with a title, used for every section of the summary
/// and of the settings.
class SummaryCard extends StatelessWidget {
  final Palette pal;
  final IconData icon;
  final String title;
  final List<Widget> children;
  final EdgeInsets padding;
  const SummaryCard(
      {super.key,
      required this.pal,
      required this.icon,
      required this.title,
      required this.children,
      this.padding = const EdgeInsets.fromLTRB(14, 12, 14, 10)});

  EdgeInsets get _pad => _outlined ? const EdgeInsets.fromLTRB(6, 5, 6, 4) : padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(bottom: blockGap()),
      padding: _pad,
      decoration: blockDeco(pal),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 18, color: pal.pace),
          const SizedBox(width: 8),
          Text(title, style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
        ]),
        const SizedBox(height: 8),
        ...children,
      ]),
    );
  }
}

/// One "label ...... value" line.
Widget summaryRow(Palette pal, String label, String value, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Expanded(child: Text(label, style: TextStyle(color: pal.muted, fontSize: 13.5))),
        Text(value,
            style: TextStyle(color: color ?? pal.text, fontWeight: FontWeight.w700, fontSize: 14.5)),
      ]),
    );

/// The weather window: start and end of the workout side by side, a line for each thing the
/// source knows.
class WeatherCard extends StatelessWidget {
  final WorkoutWeather w;
  final DateTime from, to; // start and end of the workout, local time
  final Palette pal;
  const WeatherCard({super.key, required this.w, required this.from, required this.to, required this.pal});

  static Widget _line(String s, TextStyle st) => Text(s, style: st, maxLines: 1, softWrap: false);

  @override
  Widget build(BuildContext context) {
    final vs = TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600);
    final ls = TextStyle(color: pal.muted, fontSize: 13.5);
    final hs = TextStyle(color: pal.muted, fontSize: 12, fontWeight: FontWeight.w700);
    final ts = TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w700);
    Widget cell(Widget c, [double pad = 5]) => Padding(
        padding: EdgeInsets.symmetric(vertical: pad), child: Align(alignment: Alignment.centerRight, child: c));
    TableRow? line(String name, Object? a, Object? b, Widget Function(WeatherPoint) value) => a == null && b == null
        ? null
        : TableRow(children: [
            Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: _line(name, ls)),
            cell(a == null ? _line('—', vs) : value(w.start)),
            cell(b == null ? _line('—', vs) : value(w.end)),
          ]);
    TableRow? row(String name, double? Function(WeatherPoint) of, {String unit = '', int digits = 1}) =>
        line(name, of(w.start), of(w.end), (p) => _line('${_num(of(p)!, digits)}$unit', vs));
    // "← E 0.8": where the wind blows to, where it comes from, how strong
    Widget wind(WeatherPoint p) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (p.windFrom != null) ...[
            Transform.rotate(
                angle: (p.windFrom! + 180) * math.pi / 180,
                child: const SizedBox(width: 15, height: 15, child: CustomPaint(painter: WindArrow()))),
            const SizedBox(width: 3),
          ],
          _line('${p.windFrom == null ? '' : '${compass(p.windFrom!)} '}${_num(p.wind!, p.wind! < 9.95 ? 1 : 0)}', vs),
        ]);
    Widget temp(WeatherPoint p) => _line('${weatherIcon(p)} ${_num(p.temp)}°'.trim(), ts);
    Widget head(String name, DateTime t) => Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _line(name, hs),
          _line('${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}', hs.copyWith(color: pal.text)),
        ]);
    final ms = tr('м/с', 'm/s');
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Table(
        columnWidths: const {0: FlexColumnWidth(1.27), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1)},
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(children: [
            const SizedBox(),
            head(tr('Начало', 'Start'), from),
            head(tr('Конец', 'End'), to),
          ]),
          TableRow(
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.muted.withOpacity(0.25)))),
              children: [const SizedBox(), cell(temp(w.start), 7), cell(temp(w.end), 7)]),
          const TableRow(children: [SizedBox(height: 5), SizedBox(), SizedBox()]),
          ...[
            row(tr('Ощущается', 'Feels like'), (p) => p.feels, unit: '°'),
            line('${tr('Ветер', 'Wind')}, $ms', w.start.wind, w.end.wind, wind),
            row('${tr('Порывы', 'Gusts')}, $ms', (p) => p.gusts),
            row('${tr('Осадки', 'Precip.')}, ${tr('мм', 'mm')}', (p) => p.precip),
            row(tr('Влажность', 'Humidity'), (p) => p.humidity, unit: ' %', digits: 0),
            row(tr('Облачность', 'Cloud cover'), (p) => p.cloud, unit: ' %', digits: 0),
          ].nonNulls,
        ],
      ),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _line(
            switch (w.source) {
              'watch' => tr('Из часов', 'From the watch'),
              'visualcrossing' => 'Weather data by Visual Crossing',
              _ => 'Weather data by Open-Meteo.com',
            },
            TextStyle(color: pal.muted, fontSize: 11)),
      ),
    ]);
  }
}

/// "Summary" tab: what the watch computed and the weather.
class SummaryView extends StatelessWidget {
  final WorkoutData data;
  final ProcessedSeries series;
  final Palette pal;
  final Set<int> excluded;
  final HrZones zones;
  const SummaryView(
      {super.key,
      required this.data,
      required this.series,
      required this.pal,
      this.excluded = const {},
      this.zones = const HrZones()});

  String _mmss(double sec) {
    final m = sec ~/ 60, s = (sec % 60).round();
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Five-colour bar with the minutes in each zone.
  Widget _zonesBar(List<double> sec, {bool pace = false}) {
    final tot = sec.fold(0.0, (a, x) => a + x);
    if (tot <= 0) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 4),
      ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: SizedBox(
          height: 14,
          child: Row(children: [
            for (var z = 0; z < sec.length; z++)
              if (sec[z] > 0)
                Expanded(
                    flex: (sec[z] * 10).round().clamp(1, 1 << 30),
                    child: Container(color: zoneColorOf(pal.pillZones, z, sec.length))),
          ]),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        for (var z = 0; z < sec.length; z++)
          Expanded(
            child: Column(children: [
              Text('Z${z + 1}', style: TextStyle(color: pal.muted, fontSize: 11.5)),
              Text(_mmss(sec[z]),
                  style: TextStyle(color: pal.text, fontWeight: FontWeight.w700, fontSize: 13)),
              Text('${(sec[z] / tot * 100).round()} %', style: TextStyle(color: pal.muted, fontSize: 11.5)),
            ]),
          ),
      ]),
    ]);
  }

  /// Small bars: metres per heart beat for each working lap.
  Widget _lapEffBars(List<(int, double)> e) {
    if (e.isEmpty) return const SizedBox.shrink();
    final hi = e.map((x) => x.$2).reduce(math.max);
    final lo = e.map((x) => x.$2).reduce(math.min);
    final dec = Lang.point ? '.' : ',';
    // fixed-width bars; scroll sideways when there are many laps
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: SizedBox(
        height: 96,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final (lap, v) in e)
              SizedBox(
                width: 34,
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Text(v.toStringAsFixed(2).replaceAll('.', dec),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(color: pal.text, fontSize: 10.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Container(
                    width: 20,
                    height: 10 + 44 * (hi - lo < 1e-6 ? 1 : (v - lo) / (hi - lo)),
                    decoration: BoxDecoration(
                      color: v == hi ? pal.pace : pal.pace.withOpacity(0.45),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text('$lap',
                      maxLines: 1, softWrap: false, style: TextStyle(color: pal.muted, fontSize: 11)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  String _teLabel(double te) {
    if (te < 1) return tr('Нет эффекта', 'No benefit');
    if (te < 2) return tr('Незначительный', 'Minor');
    if (te < 3) return tr('Поддерживающий', 'Maintaining');
    if (te < 4) return tr('Улучшающий', 'Improving');
    if (te < 5) return tr('Значительно улучшающий', 'Highly improving');
    return tr('Чрезмерный', 'Overreaching');
  }

  Widget _te(String name, double v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(name, style: TextStyle(color: pal.muted, fontSize: 13.5))),
            Text('${_num(v)} · ${_teLabel(v)}',
                style: TextStyle(color: pal.text, fontWeight: FontWeight.w700, fontSize: 14.5)),
          ]),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: v / 5,
              minHeight: 7,
              color: pal.pillZones[(v.clamp(0, 4.99)).floor()],
              backgroundColor: pal.muted.withOpacity(0.2),
            ),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final g = data.garmin;
    return ListView(padding: blockListPad(8, 24), children: [
      SummaryCard(
        pal: pal,
        icon: Icons.watch_outlined,
        title: tr('Данные часов', 'From the watch'),
        children: [
          if (g.isEmpty)
            Text(tr('В файле нет этих данных.', 'Not in this file.'),
                style: TextStyle(color: pal.muted)),
          if (g['te'] != null) _te(tr('Аэробный ТЭ', 'Aerobic TE'), g['te']!),
          if (g['anaerobicTe'] != null) _te(tr('Анаэробный ТЭ', 'Anaerobic TE'), g['anaerobicTe']!),
          if (g['load'] != null)
            summaryRow(pal, tr('Нагрузка', 'Training load'), '${g['load']!.round()}'),
          if (g['recoveryMin'] != null)
            summaryRow(pal, tr('Время восстановления', 'Recovery time'),
                '${(g['recoveryMin']! / 60).round()} ${tr('ч', 'h')}'),
          if (g['vo2max'] != null) summaryRow(pal, 'VO₂max', _num(g['vo2max']!)),
        ],
      ),
      ..._work(),
    ]);
  }

  List<Widget> _work() {
    final w = WorkStats.of(series, excluded, zones);
    final dec = Lang.code.value == 'en' || Lang.code.value == 'ja' ? '.' : ',';
    return [
      SummaryCard(
        pal: pal,
        icon: Icons.donut_large,
        title: tr('Время в зонах', 'Time in zones'),
        children: [
          Text(
              zones.source == 'watch'
                  ? tr('Пульс · зоны из часов', 'Heart rate · zones from the watch')
                  : tr('Пульс · мои зоны', 'Heart rate · my zones'),
              style: TextStyle(color: pal.muted, fontSize: 12.5)),
          _zonesBar(w.zoneSec),
          if (!speedMode && w.paceZoneSec.fold(0.0, (a, x) => a + x) > 0) ...[
            const SizedBox(height: 10),
            Text(tr('Темп · от порога', 'Pace · from threshold'), style: TextStyle(color: pal.muted, fontSize: 12.5)),
            _zonesBar(w.paceZoneSec, pace: true),
          ],
        ],
      ),
      SummaryCard(
        pal: pal,
        icon: Icons.directions_run,
        title: tr('Бег', 'Running'),
        children: [
          if (w.strideM != null)
            summaryRow(pal, tr('Средняя длина шага', 'Average step length'),
                '${w.strideM!.toStringAsFixed(2).replaceAll('.', dec)} ${tr('м', 'm')}'),
          if (w.driftPct != null)
            summaryRow(
                pal,
                tr('Дрейф пульса', 'Heart-rate drift'),
                '${w.driftPct! >= 0 ? '' : '−'}${w.driftPct!.abs().toStringAsFixed(1).replaceAll('.', dec)} %'),
          if (w.driftPct != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                  w.driftPct! <= 5
                      ? tr('До 5 % — выносливость в порядке.', 'Up to 5 % — endurance is fine.')
                      : tr('Больше 5 % — пульс заметно «уплывает» к концу.',
                          'Over 5 % — heart rate drifts up towards the end.'),
                  style: TextStyle(color: pal.muted, fontSize: 12)),
            ),
          if (w.lapEff.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(tr('Эффективность по кругам, м на удар', 'Efficiency by lap, m per beat'),
                style: TextStyle(color: pal.muted, fontSize: 13.5)),
            _lapEffBars(w.lapEff),
          ],
        ],
      ),
    ];
  }
}
