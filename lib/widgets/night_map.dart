import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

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

/// A `tileBuilder` of the night map: the colours are turned while the tile is drawn, so the
/// phone needs no extra layer for them (a ColorFiltered over the tiles took a tenth of the frame).
Widget nightTile(BuildContext context, Widget tileWidget, TileImage tile) {
  final img = tile.imageInfo?.image;
  if (img == null) return tileWidget;
  return CustomPaint(painter: NightTilePainter(img, tile.animation), size: Size.infinite);
}

class NightTilePainter extends CustomPainter {
  final ui.Image image;
  final Animation<double>? fade;
  NightTilePainter(this.image, this.fade) : super(repaint: fade);

  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, fade?.value ?? 1)
        ..colorFilter = nightMapColors);

  @override
  bool shouldRepaint(NightTilePainter old) => old.image != image || old.fade != fade;
}
