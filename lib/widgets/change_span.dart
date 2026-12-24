import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/palette.dart';

/// " +0,2" / " −0,9" after a VO₂max: the change since the value before, of the figures as they
/// are shown (one decimal). Green up, red down, grey when nothing changed.
TextSpan changeSpan(double before, double now, Palette pal) {
  final d = (now * 10).round() - (before * 10).round();
  return TextSpan(
      text: ' ${d > 0 ? '+' : d < 0 ? '−' : ''}${Lang.num((d.abs() / 10).toStringAsFixed(1))}',
      style: TextStyle(
          // the palette names them by the slope of the ground: down = green, up = red
          color: d == 0 ? pal.muted : (d > 0 ? pal.down : pal.up),
          fontWeight: FontWeight.w800));
}
