import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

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
class ZoomPan extends StatefulWidget {
  final double height;
  final double plotLeft, plotRight; // margins beside the plot
  final double maxZoom;
  final Widget Function(BuildContext, ZoomView) builder;
  final void Function(Offset at, Size size, ZoomView view)? onTap;
  final VoidCallback? onMove;
  const ZoomPan(
      {super.key,
      required this.height,
      required this.plotLeft,
      required this.plotRight,
      required this.builder,
      this.maxZoom = 8,
      this.onTap,
      this.onMove});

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
