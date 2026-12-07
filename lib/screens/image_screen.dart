import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../l10n.dart';

/// Viewer for ready-made PNG/JPG charts: fit to height, scroll sideways,
/// pinch to zoom.
class ImageScreen extends StatelessWidget {
  final String path;
  const ImageScreen({super.key, required this.path});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(p.basename(path), style: const TextStyle(fontSize: 15))),
      backgroundColor: const Color(0xFFE8E6E3),
      body: LayoutBuilder(builder: (ctx, box) {
        final dpr = MediaQuery.of(ctx).devicePixelRatio;
        final h = box.maxHeight;
        return InteractiveViewer(
          constrained: false,
          minScale: 0.2,
          maxScale: 6,
          boundaryMargin: const EdgeInsets.all(40),
          child: SizedBox(
            height: h,
            child: Image.file(
              File(path),
              fit: BoxFit.fitHeight,
              height: h,
              // decode no taller than 1280 px: very wide images stay light
              cacheHeight: math.min(h * dpr * 1.5, 1280.0).round(),
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, e, __) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text('${tr('Не удалось открыть', 'Cannot open')}: $e'),
              ),
            ),
          ),
        );
      }),
    );
  }
}
