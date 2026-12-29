import 'package:flutter/widgets.dart';

/// The ground of the night map: under the tiles that are still on their way.
const nightMapGround = Color(0xFF2B2926);

/// The day map made dark: what is light becomes dark and the other way round, but the colours
/// stay what they are, only quieter (woods dark green, water blue). For a colour c with the
/// brightness L: 0.62 (c - L) + 0.8 (255 - L) + 26.
const nightMapColors = ColorFilter.matrix(<double>[
  0.318108, -1.015584, -0.102524, 0, 230, //
  -0.301892, -0.395584, -0.102524, 0, 230,
  -0.301892, -1.015584, 0.517476, 0, 230,
  0, 0, 0, 1, 0,
]);

/// One filter over all the [tiles], not one on each: no seams between them, and less work.
Widget nightMap(bool dark, Widget tiles) => dark ? ColorFiltered(colorFilter: nightMapColors, child: tiles) : tiles;
