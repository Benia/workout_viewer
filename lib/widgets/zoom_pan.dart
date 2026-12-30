import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

/// Horizontal window of a chart: [zoom] times wider than the plot, [shift] = the share of
/// the whole width hidden on the left.
@immutable
class ZoomView {
  final double zoom, shift;
  const ZoomView([this.zoom = 1, this.shift = 0]);

  /// Screen x of a place given as a share (0..1) of the whole chart.
  double x(Rect plot, double share) => plot.left + (share - shift) * zoom * plot.width;

  /// The other way round.
  double share(Rect plot, double x) => shift + (x - plot.left) / plot.width / zoom;

  @override
  bool operator ==(Object other) => other is ZoomView && other.zoom == zoom && other.shift == shift;
  @override
  int get hashCode => Object.hash(zoom, shift);
}

/// Lets a chart be stretched sideways with two fingers and moved with one; every chart has a
/// window of its own. While it is not stretched, one finger scrolls the page as usual.
/// A finger held down for a moment then goes along the points instead ([onScrub]).
class ZoomPan extends StatefulWidget {
  final double height;
  final double plotLeft, plotRight; // margins beside the plot
  final double maxZoom;
  final Widget Function(BuildContext, ZoomView) builder;
  final void Function(Offset at, Size size, ZoomView view)? onTap;
  final VoidCallback? onMove;

  /// The finger was held down and is now at this place; at the edge of a stretched chart the
  /// window goes on by itself and this is called again.
  final void Function(Offset at, Size size, ZoomView view)? onScrub;
  const ZoomPan(
      {super.key,
      required this.height,
      required this.plotLeft,
      required this.plotRight,
      required this.builder,
      this.maxZoom = 8,
      this.onTap,
      this.onMove,
      this.onScrub});

  @override
  State<ZoomPan> createState() => _ZoomPanState();
}

class _ZoomPanState extends State<ZoomPan> {
  ZoomView _v = const ZoomView();
  double _w = 300;
  // at the start of a gesture
  double _z0 = 1, _anchor = 0;
  int _fingers = 0;

  Rect get _plot => Rect.fromLTRB(
      widget.plotLeft, 0, math.max(widget.plotLeft + 1, _w - widget.plotRight), widget.height);

  void _set(double zoom, double shift) {
    final z = zoom.clamp(1.0, math.max(1.0, widget.maxZoom)).toDouble();
    final v = ZoomView(z, shift.clamp(0.0, 1 - 1 / z).toDouble());
    if (v != _v) setState(() => _v = v);
  }

  // ---- held finger: from point to point ----
  Offset? _held;
  Timer? _run;

  void _scrub(Offset at) {
    _held = at;
    final r = _plot;
    widget.onScrub?.call(Offset(at.dx.clamp(r.left, r.right).toDouble(), at.dy), Size(_w, widget.height), _v);
    // near an edge of a stretched chart: the window moves on
    if (_push(at.dx) == 0) {
      _run?.cancel();
      _run = null;
    } else {
      _run ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _step());
    }
  }

  /// How fast the window goes on, -1..1: only within 28 px of an edge that hides something.
  double _push(double x) {
    const near = 28.0;
    if (_v.zoom <= 1.001) return 0;
    final r = _plot;
    if (x < r.left + near && _v.shift > 0) return -((r.left + near - x) / near).clamp(0.0, 1.0).toDouble();
    if (x > r.right - near && _v.shift < 1 - 1 / _v.zoom) return ((x - r.right + near) / near).clamp(0.0, 1.0).toDouble();
    return 0;
  }

  void _step() {
    final at = _held;
    if (!mounted || at == null) return _release();
    // at the very edge the whole width of the plot goes by in 1.2 s
    _set(_v.zoom, _v.shift + _push(at.dx) / _v.zoom * 0.016 / 1.2);
    _scrub(at);
  }

  void _release() {
    _run?.cancel();
    _run = null;
    _held = null;
  }

  @override
  void dispose() {
    _run?.cancel();
    super.dispose();
  }

  void _start(ScaleStartDetails d) {
    _fingers = d.pointerCount;
    _z0 = _v.zoom;
    _anchor = _v.share(_plot, d.localFocalPoint.dx);
    widget.onMove?.call();
  }

  void _update(ScaleUpdateDetails d) {
    if (d.pointerCount != _fingers) {
      // a finger put down or lifted: go on from here
      _fingers = d.pointerCount;
      _z0 = _v.zoom / (d.horizontalScale > 0 ? d.horizontalScale : 1);
      _anchor = _v.share(_plot, d.localFocalPoint.dx);
      return;
    }
    // the place under the fingers stays under them
    final z = d.pointerCount >= 2 ? (_z0 * d.horizontalScale).clamp(1.0, math.max(1.0, widget.maxZoom)).toDouble() : _v.zoom;
    _set(z, _anchor - (d.localFocalPoint.dx - _plot.left) / _plot.width / z);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: widget.height,
        child: LayoutBuilder(builder: (ctx, bc) {
          _w = bc.maxWidth;
          return RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              _SidewaysRecognizer: GestureRecognizerFactoryWithHandlers<_SidewaysRecognizer>(
                () => _SidewaysRecognizer(() => _v.zoom > 1.001),
                (r) => r
                  ..onStart = _start
                  ..onUpdate = _update,
              ),
              TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(),
                (r) => r.onTapUp = (d) => widget.onTap?.call(d.localPosition, Size(_w, widget.height), _v),
              ),
              if (widget.onScrub != null)
                LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                  () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 400)),
                  (r) => r
                    ..onLongPressStart = (d) {
                      HapticFeedback.vibrate(); // the phone's own "long press"
                      _scrub(d.localPosition);
                    }
                    ..onLongPressMoveUpdate = ((d) => _scrub(d.localPosition))
                    ..onLongPressEnd = ((_) => _release())
                    ..onLongPressCancel = _release,
                ),
            },
            child: widget.builder(ctx, _v),
          );
        }),
      );
}

/// Pinch and sideways drag that win over the page scrolling and the tab swiping around the
/// chart: two fingers at once, one finger only when it goes sideways on a stretched chart.
class _SidewaysRecognizer extends ScaleGestureRecognizer {
  final bool Function() stretched;
  _SidewaysRecognizer(this.stretched);

  final Map<int, Offset> _down = {};
  bool _won = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (_down.isEmpty) _won = false;
    _down[event.pointer] = event.position;
    if (_down.length >= 2) _take();
  }

  /// One finger goes to the page and the tabs, however fast it starts: a quick flick over a chart
  /// used to be taken here, and the page stood still.
  @override
  void resolve(GestureDisposition disposition) {
    if (disposition == GestureDisposition.accepted && !_won) return;
    super.resolve(disposition);
  }

  void _take() {
    if (_won) return;
    _won = true;
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && !_won && _down.length == 1 && stretched()) {
      final from = _down[event.pointer];
      if (from != null) {
        final d = event.position - from;
        if (d.dx.abs() > 8 && d.dx.abs() > d.dy.abs() * 1.3) _take();
      }
    }
    super.handleEvent(event);
    if (event is PointerUpEvent || event is PointerCancelEvent) _down.remove(event.pointer);
  }

  @override
  void rejectGesture(int pointer) {
    _down.remove(pointer);
    super.rejectGesture(pointer);
  }
}
