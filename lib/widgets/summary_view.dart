import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/series_processor.dart';
import '../services/weather.dart';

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
  const ru = ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'];
  const en = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  const de = ['N', 'NO', 'O', 'SO', 'S', 'SW', 'W', 'NW'];
  final i = (((deg % 360) + 22.5) ~/ 45) % 8;
  return switch (Lang.code.value) { 'ru' => ru[i], 'de' => de[i], _ => en[i] };
}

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

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: padding,
      decoration: BoxDecoration(
        color: pal.dark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.muted.withOpacity(0.18)),
      ),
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

/// Weather details: start and end of the workout.
class WeatherCard extends StatelessWidget {
  final WorkoutWeather w;
  final Palette pal;
  const WeatherCard({super.key, required this.w, required this.pal});

  @override
  Widget build(BuildContext context) {
    final vs = TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600);
    final ls = TextStyle(color: pal.muted, fontSize: 13.5);
    final hs = TextStyle(color: pal.muted, fontSize: 12, fontWeight: FontWeight.w700);
    TableRow row(String name, String a, String b) => TableRow(children: [
          Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Text(name, style: ls)),
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(a, style: vs, textAlign: TextAlign.right)),
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(b, style: vs, textAlign: TextAlign.right)),
        ]);
    String wind(WeatherPoint p) => '${_num(p.wind)} (${_num(p.gusts)}) ${compass(p.windFrom)}';
    return Table(
      columnWidths: const {0: FlexColumnWidth(1.3), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1)},
      children: [
        TableRow(children: [
          const SizedBox(),
          Text(tr('Начало', 'Start'), style: hs, textAlign: TextAlign.right),
          Text(tr('Конец', 'End'), style: hs, textAlign: TextAlign.right),
        ]),
        row(tr('Температура', 'Temperature'), '${weatherIcon(w.start)} ${_num(w.start.temp)}°',
            '${weatherIcon(w.end)} ${_num(w.end.temp)}°'),
        row(tr('Ощущается', 'Feels like'), '${_num(w.start.feels)}°', '${_num(w.end.feels)}°'),
        row(tr('Влажность', 'Humidity'), '${w.start.humidity.round()} %', '${w.end.humidity.round()} %'),
        row('${tr('Ветер (порывы)', 'Wind (gusts)')}, ${tr('м/с', 'm/s')}', wind(w.start), wind(w.end)),
        row('${tr('Осадки', 'Precipitation')}, ${tr('мм', 'mm')}', _num(w.start.precip),
            _num(w.end.precip)),
        row(tr('Облачность', 'Cloud cover'), '${w.start.cloud.round()} %', '${w.end.cloud.round()} %'),
        TableRow(children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
                switch (w.source) {
                  'watch' => tr('Из часов', 'From the watch'),
                  'visualcrossing' => 'Weather data by Visual Crossing',
                  _ => 'Weather data by Open-Meteo.com',
                },
                style: TextStyle(color: pal.muted, fontSize: 11)),
          ),
          const SizedBox(),
          const SizedBox(),
        ]),
      ],
    );
  }
}

/// "Summary" tab: what the watch computed and the weather.
class SummaryView extends StatelessWidget {
  final WorkoutData data;
  final ProcessedSeries series;
  final WorkoutWeather? weather;
  final Palette pal;
  const SummaryView(
      {super.key, required this.data, required this.series, required this.pal, this.weather});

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
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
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
      if (weather != null)
        SummaryCard(
          pal: pal,
          icon: Icons.wb_cloudy_outlined,
          title: tr('Погода', 'Weather'),
          children: [WeatherCard(w: weather!, pal: pal)],
        ),
    ]);
  }
}
