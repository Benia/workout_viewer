import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../l10n.dart';

/// Where the wind comes from: С, СВ, … (N, NE, … in other languages).
String compass(double deg) {
  const names = {
    'ru': ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'],
    'en': ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'],
    'de': ['N', 'NO', 'O', 'SO', 'S', 'SW', 'W', 'NW'],
    'ro': ['N', 'NE', 'E', 'SE', 'S', 'SV', 'V', 'NV'],
    'es': ['N', 'NE', 'E', 'SE', 'S', 'SO', 'O', 'NO'],
    'fr': ['N', 'NE', 'E', 'SE', 'S', 'SO', 'O', 'NO'],
    'it': ['N', 'NE', 'E', 'SE', 'S', 'SO', 'O', 'NO'],
    'pl': ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'],
    'pt': ['N', 'NE', 'L', 'SE', 'S', 'SO', 'O', 'NO'],
    'ja': ['北', '北東', '東', '南東', '南', '南西', '西', '北西'],
    'uk': ['Пн', 'ПнС', 'С', 'ПдС', 'Пд', 'ПдЗ', 'З', 'ПнЗ'],
    'nl': ['N', 'NO', 'O', 'ZO', 'Z', 'ZW', 'W', 'NW'],
  };
  final n = names[Lang.code.value] ?? names['en']!;
  return n[(((deg % 360) + 22.5) ~/ 45) % 8];
}

/// Wind arrow: thin stem and a solid head, pointing up (turned by the caller).
class WindArrow extends CustomPainter {
  const WindArrow();

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.width / 15;
    final cx = sz.width / 2;
    const red = Color(0xFFE53935);
    c.drawLine(Offset(cx, 13.5 * k), Offset(cx, 6 * k), Paint()
      ..color = red
      ..strokeWidth = 2 * k
      ..strokeCap = StrokeCap.round);
    c.drawPath(
        ui.Path()
          ..moveTo(cx, 1.5 * k)
          ..lineTo(cx + 4.5 * k, 7.5 * k)
          ..lineTo(cx - 4.5 * k, 7.5 * k)
          ..close(),
        Paint()..color = red);
  }

  @override
  bool shouldRepaint(covariant WindArrow old) => false;
}
