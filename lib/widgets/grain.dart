import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A white fade from [top] opacity to nothing over [height] px, with a grain finer than the eye
/// sees. A screen has only 256 steps of each colour, and a pale fade takes a few dozen of them:
/// without the grain they show as stripes, purple and green where the colours step apart.
/// One texel is one pixel of the screen; the tile repeats sideways.
class GrainFade {
  final ui.Image image;
  final ui.ImageShader shader;
  final double dpr;
  GrainFade._(this.image, this.dpr)
      : shader = ui.ImageShader(image, ui.TileMode.repeated, ui.TileMode.clamp, Matrix4Id.storage,
            filterQuality: ui.FilterQuality.none);

  static const height = 34.0, top = 0.51;
  static const _w = 256;

  /// Opacity at [f] of the depth: falls steadily and comes to nothing without an edge.
  static double at(double f) => top * (1 - f) * (1 - f);

  static GrainFade? now; // null until it is made: the fade is drawn plain
  static Future<void>? _making;

  /// Makes the tile for this screen, once.
  static Future<void> prepare(double dpr) {
    if (now?.dpr == dpr) return Future.value();
    return _making ??= _make(dpr).whenComplete(() => _making = null);
  }

  static Future<void> _make(double dpr) async {
    final h = (height * dpr).ceil();
    final px = Uint8List(_w * h * 4);
    final r = math.Random(7);
    for (var y = 0, i = 0; y < h; y++) {
      final v = at(math.min(1, (y + 0.5) / (height * dpr))) * 255;
      for (var x = 0; x < _w; x++) {
        // each colour has a grain of its own, wide enough to hide the steps of the screen
        for (var c = 0; c < 3; c++) {
          px[i++] = (v + r.nextDouble() * 2 - 0.5).floor().clamp(0, 255);
        }
        px[i++] = (v + r.nextDouble()).floor().clamp(0, 255);
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, _w, h, ui.PixelFormat.rgba8888, done.complete);
    now = GrainFade._(await done.future, dpr);
  }
}

/// No turning, no scaling.
class Matrix4Id {
  static final Float64List storage = Float64List.fromList([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
}
