import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/series_processor.dart';
import '../services/weather.dart';
import 'workout_chart.dart' show fmtHms;

String _num(double v, [int digits = 1]) => Lang.num(v.toStringAsFixed(digits));

/// Weather emoji for a moment.
String weatherIcon(WeatherPoint w) {
  if (w.precip > 0.2) return w.temp <= 0 ? '🌨' : '🌧';
  if (w.cloud > 70) return '☁';
  if (w.cloud > 30) return '⛅';
  return '☀';
}

/// Compass point of a direction in degrees.
String compass(double deg) {
  final ru = ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'];
  final en = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  final de = ['N', 'NO', 'O', 'SO', 'S', 'SW', 'W', 'NW'];
  final i = (((deg % 360) + 22.5) ~/ 45) % 8;
  return switch (Lang.code.value) { 'ru' => ru[i], 'de' => de[i], _ => en[i] };
}

/// Weather details: start and end of the workout.
class WeatherCard extends StatelessWidget {
  final WorkoutWeather w;
  final Palette pal;
  const WeatherCard({super.key, required this.w, required this.pal});

  @override
  Widget build(BuildContext context) {
    final ts = TextStyle(color: pal.text, fontSize: 14);
    final ms = TextStyle(color: pal.muted, fontSize: 12.5);
    TableRow row(String name, String a, String b) => TableRow(children: [
          Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(name, style: ms)),
          Text(a, style: ts, textAlign: TextAlign.right),
          Text(b, style: ts, textAlign: TextAlign.right),
        ]);
    String wind(WeatherPoint p) =>
        '${_num(p.wind)} (${_num(p.gusts)}) ${tr('м/с', 'm/s')} ${compass(p.windFrom)}';
    return Table(
      columnWidths: const {0: FlexColumnWidth(1.2), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1)},
      children: [
        TableRow(children: [
          const SizedBox(),
          Text(tr('начало', 'start'), style: ms, textAlign: TextAlign.right),
          Text(tr('конец', 'end'), style: ms, textAlign: TextAlign.right),
        ]),
        row('', '${weatherIcon(w.start)} ${_num(w.start.temp)}°', '${weatherIcon(w.end)} ${_num(w.end.temp)}°'),
        row(tr('ощущается', 'feels like'), '${_num(w.start.feels)}°', '${_num(w.end.feels)}°'),
        row(tr('влажность', 'humidity'), '${w.start.humidity.round()} %', '${w.end.humidity.round()} %'),
        row(tr('ветер (порывы)', 'wind (gusts)'), wind(w.start), wind(w.end)),
        row(tr('осадки', 'precipitation'), '${_num(w.start.precip)} ${tr('мм', 'mm')}',
            '${_num(w.end.precip)} ${tr('мм', 'mm')}'),
        row(tr('облачность', 'cloud cover'), '${w.start.cloud.round()} %', '${w.end.cloud.round()} %'),
      ],
    );
  }
}

/// "Summary" tab: what the watch computed, weather, heart-rate recovery.
class SummaryView extends StatelessWidget {
  final WorkoutData data;
  final ProcessedSeries series;
  final WorkoutWeather? weather;
  final Palette pal;
  const SummaryView(
      {super.key, required this.data, required this.series, required this.pal, this.weather});

  String _teLabel(double te) {
    if (te < 1) return tr('нет эффекта', 'no benefit');
    if (te < 2) return tr('незначительный', 'minor');
    if (te < 3) return tr('поддерживающий', 'maintaining');
    if (te < 4) return tr('улучшающий', 'improving');
    if (te < 5) return tr('значительно улучшающий', 'highly improving');
    return tr('чрезмерный', 'overreaching');
  }

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 16, 0, 6),
        child: Text(t, style: TextStyle(color: pal.pace, fontWeight: FontWeight.w800, fontSize: 13)),
      );

  Widget _te(String name, double v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(
              width: 110,
              child: Text(name, style: TextStyle(color: pal.muted, fontSize: 12.5))),
          Text(_num(v), style: TextStyle(color: pal.text, fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(width: 8),
          SizedBox(
            width: 70,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: v / 5,
                minHeight: 8,
                color: pal.pillZones[(v.clamp(0, 4.99)).floor()],
                backgroundColor: pal.muted.withOpacity(0.2),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
              child: Text(_teLabel(v),
                  maxLines: 2, style: TextStyle(color: pal.text, fontSize: 12.5))),
        ]),
      );

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 160, child: Text(k, style: TextStyle(color: pal.muted, fontSize: 12.5))),
          Text(v, style: TextStyle(color: pal.text, fontWeight: FontWeight.w700, fontSize: 14)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final g = data.garmin;
    final recs = series.recoveries;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
      _head(tr('Данные часов', 'From the watch')),
      if (g.isEmpty)
        Text(tr('В файле нет этих данных.', 'Not in this file.'),
            style: TextStyle(color: pal.muted)),
      if (g['te'] != null) _te(tr('аэробный ТЭ', 'aerobic TE'), g['te']!),
      if (g['anaerobicTe'] != null) _te(tr('анаэробный ТЭ', 'anaerobic TE'), g['anaerobicTe']!),
      if (g['load'] != null) _kv(tr('нагрузка', 'training load'), '${g['load']!.round()}'),
      if (g['recoveryMin'] != null)
        _kv(tr('восстановление', 'recovery time'),
            '${(g['recoveryMin']! / 60).round()} ${tr('ч', 'h')}'),
      if (g['vo2max'] != null) _kv('VO₂max', _num(g['vo2max']!)),
      if (weather != null) ...[
        _head(tr('Погода', 'Weather')),
        WeatherCard(w: weather!, pal: pal),
      ],
      _head(tr('Восстановление пульса на остановках', 'Heart-rate recovery at stops')),
      if (recs.isEmpty)
        Text(tr('Остановок не было.', 'No stops.'), style: TextStyle(color: pal.muted)),
      for (final r in recs)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            SizedBox(
              width: 70,
              child: Text(fmtHms(r.start), style: TextStyle(color: pal.timeAxis, fontWeight: FontWeight.w700)),
            ),
            SizedBox(
              width: 92,
              child: Text(
                  '${r.paused ? tr('пауза', 'pause') : tr('стоп', 'stop')} ${fmtHms(r.len)}',
                  style: TextStyle(color: pal.muted, fontSize: 12.5)),
            ),
            Expanded(
              child: Text(
                [
                  if (r.hr0 != null) '♥ ${r.hr0!.round()}',
                  if (r.hr0 != null && r.hr30 != null) '30 ${tr('с', 's')}: ${r.hr30!.round()} (−${(r.hr0! - r.hr30!).round()})',
                  if (r.hr0 != null && r.hr60 != null) '60 ${tr('с', 's')}: ${r.hr60!.round()} (−${(r.hr0! - r.hr60!).round()})',
                  if (r.hr30 == null && r.hrEnd != null) '→ ${r.hrEnd!.round()}',
                ].join('   '),
                style: TextStyle(color: pal.hr, fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ),
          ]),
        ),
    ]);
  }
}
