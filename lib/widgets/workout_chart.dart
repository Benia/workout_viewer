import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../models/hr_zones.dart';
import '../services/series_processor.dart';

typedef TimeCallback = void Function(double elapsedSec);

/// Visible time window of the chart (seconds from start).
class ViewRange {
  final double t0;
  final double t1;
  const ViewRange(this.t0, this.t1);
}

/// Chart layout constants.
class _L {
  static const gap = 3.0; // same gap outside and inside the scale labels
  static const font = 10.0;
  static final double left = _w('190') + 2 * gap;
  static final double right = _w('10:00') + 2 * gap;
  static const top = 6.0;
  static const bottom = 34.0;

  static double _w(String s) {
    final tp = TextPainter(
      text: TextSpan(
          text: s, style: const TextStyle(fontSize: font, fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
    )..layout();
    return tp.width.ceilToDouble();
  }
}

/// One-window scrolling chart: horizontal pan (with fling), pinch zoom,
/// tap = put cursor + report time.
class WorkoutChart extends StatefulWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final bool showCadence;
  final double? cursorT;
  final TimeCallback? onTapTime;
  final TimeCallback? onDoubleTapTime;
  final ValueNotifier<ViewRange>? viewport;

  const WorkoutChart({
    super.key,
    required this.series,
    required this.zones,
    this.showCadence = true,
    this.cursorT,
    this.onTapTime,
    this.onDoubleTapTime,
    this.viewport,
  });

  @override
  State<WorkoutChart> createState() => WorkoutChartState();
}

class WorkoutChartState extends State<WorkoutChart>
    with SingleTickerProviderStateMixin {
  static const defaultPps = 2.0; // px per second -> 10 s = 20 px
  static const maxPps = 24.0;

  double _pps = defaultPps;
  double _tLeft = 0;
  double _plotW = 300;
  bool _laidOut = false;

  // gesture state
  double _startPps = defaultPps;
  double _focalT = 0;
  int _pointers = 0;
  late final AnimationController _fling;

  ProcessedSeries get s => widget.series;
  double get _span => _plotW / _pps;
  double get _minPps => _plotW / math.max(1.0, s.tMax - s.tMin);

  @override
  void initState() {
    super.initState();
    _fling = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        _tLeft = _fling.value;
        _clamp();
        setState(() {});
      });
    _tLeft = s.tMin;
  }

  @override
  void didUpdateWidget(covariant WorkoutChart old) {
    super.didUpdateWidget(old);
    if (old.series != widget.series) {
      _pps = defaultPps;
      _tLeft = s.tMin;
      _clamp();
    }
  }

  @override
  void dispose() {
    _fling.dispose();
    super.dispose();
  }

  // ---- public API --------------------------------------------------------

  /// Fit [t0, t1] into the screen (with a small margin).
  void showRange(double t0, double t1) {
    _fling.stop();
    final span = math.max(20.0, (t1 - t0) * 1.06);
    _pps = (_plotW / span).clamp(_minPps, maxPps).toDouble();
    _tLeft = (t0 + t1) / 2 - _span / 2;
    _clamp();
    setState(() {});
  }

  void centerOn(double t) {
    _fling.stop();
    _tLeft = t - _span / 2;
    _clamp();
    setState(() {});
  }

  void fitAll() => showRange(s.tMin, s.tMax);

  void resetZoom() {
    final mid = _tLeft + _span / 2;
    _pps = defaultPps.clamp(_minPps, maxPps).toDouble();
    _tLeft = mid - _span / 2;
    _clamp();
    setState(() {});
  }

  void zoomBy(double f) {
    final mid = _tLeft + _span / 2;
    _pps = (_pps * f).clamp(_minPps, maxPps).toDouble();
    _tLeft = mid - _span / 2;
    _clamp();
    setState(() {});
  }

  // ---- internals ----------------------------------------------------------

  void _clamp() {
    final total = s.tMax - s.tMin;
    if (_span >= total) {
      _tLeft = s.tMin - (_span - total) / 2;
    } else {
      _tLeft = _tLeft.clamp(s.tMin, s.tMax - _span).toDouble();
    }
    final vp = widget.viewport;
    if (vp != null) {
      final r = ViewRange(_tLeft, _tLeft + _span);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) vp.value = r;
      });
    }
  }

  void _onScaleStart(ScaleStartDetails d) {
    _fling.stop();
    _pointers = d.pointerCount;
    _startPps = _pps;
    _focalT = _tLeft + (d.localFocalPoint.dx - _L.left) / _pps;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    _pointers = d.pointerCount;
    if (d.pointerCount >= 2) {
      final sc = d.horizontalScale > 0 ? d.horizontalScale : d.scale;
      _pps = (_startPps * sc).clamp(_minPps, maxPps).toDouble();
      _tLeft = _focalT - (d.localFocalPoint.dx - _L.left) / _pps;
    } else {
      _tLeft -= d.focalPointDelta.dx / _pps;
    }
    _clamp();
    setState(() {});
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_pointers >= 2) return;
    final vx = d.velocity.pixelsPerSecond.dx;
    if (vx.abs() < 80) return;
    final sim = FrictionSimulation(0.12, _tLeft, -vx / _pps);
    _fling.animateWith(sim);
  }

  double? _timeAtX(double dx) {
    final x = dx - _L.left;
    if (x < 0 || x > _plotW) return null;
    return (_tLeft + x / _pps).clamp(s.tMin, s.tMax).toDouble();
  }

  // Double tap detected by hand: a GestureDetector double-tap recognizer
  // would delay single taps and compete with panning.
  DateTime? _lastTap;
  Offset? _lastTapPos;

  void _onTap(TapUpDetails d) {
    final t = _timeAtX(d.localPosition.dx);
    if (t == null) return;
    final now = DateTime.now();
    final prev = _lastTap;
    final prevPos = _lastTapPos;
    if (prev != null &&
        prevPos != null &&
        now.difference(prev).inMilliseconds < 350 &&
        (d.localPosition - prevPos).distance < 40) {
      _lastTap = null;
      widget.onDoubleTapTime?.call(t);
    } else {
      _lastTap = now;
      _lastTapPos = d.localPosition;
      widget.onTapTime?.call(t);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      final w = box.maxWidth - _L.left - _L.right;
      if (!_laidOut || (w - _plotW).abs() > 0.5) {
        final newW = math.max(50.0, w);
        if (_laidOut) {
          // screen rotated / resized: keep the same time window, rescale
          final span = _span;
          final t0 = _tLeft;
          _plotW = newW;
          _pps = (newW / span).clamp(_minPps, maxPps).toDouble();
          _tLeft = t0 + (span - _span) / 2;
        } else {
          _plotW = newW;
          _pps = _pps.clamp(_minPps, maxPps).toDouble();
        }
        _laidOut = true;
        _clamp();
      }
      return Column(
        children: [
          _Overview(
            series: s,
            t0: _tLeft,
            t1: _tLeft + _span,
            cursorT: widget.cursorT,
            onSeek: centerOn,
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onScaleStart: _onScaleStart,
              onScaleUpdate: _onScaleUpdate,
              onScaleEnd: _onScaleEnd,
              onTapUp: _onTap,
              child: CustomPaint(
                size: Size.infinite,
                painter: _ChartPainter(
                  series: s,
                  zones: widget.zones,
                  showCadence: widget.showCadence,
                  t0: _tLeft,
                  pps: _pps,
                  cursorT: widget.cursorT,
                ),
              ),
            ),
          ),
        ],
      );
    });
  }
}

// ---------------------------------------------------------------------------
// Overview strip: whole workout HR profile + current window, tap/drag to seek.

class _Overview extends StatelessWidget {
  final ProcessedSeries series;
  final double t0, t1;
  final double? cursorT;
  final ValueChanged<double> onSeek;

  const _Overview({
    required this.series,
    required this.t0,
    required this.t1,
    required this.onSeek,
    this.cursorT,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      double tAt(double dx) {
        final w = box.maxWidth - _L.left - _L.right;
        final u = ((dx - _L.left) / w).clamp(0.0, 1.0);
        return series.tMin + u * (series.tMax - series.tMin);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => onSeek(tAt(d.localPosition.dx)),
        onHorizontalDragUpdate: (d) => onSeek(tAt(d.localPosition.dx)),
        child: CustomPaint(
          size: Size(box.maxWidth, 30),
          painter: _OverviewPainter(series, t0, t1, cursorT),
        ),
      );
    });
  }
}

class _OverviewPainter extends CustomPainter {
  final ProcessedSeries s;
  final double t0, t1;
  final double? cursorT;
  _OverviewPainter(this.s, this.t0, this.t1, this.cursorT);

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(_L.left, 3, size.width - _L.right, size.height - 3);
    canvas.drawRect(r, Paint()..color = const Color(0xFFF7F5F2));
    final span = math.max(1.0, s.tMax - s.tMin);
    double x(double t) => r.left + (t - s.tMin) / span * r.width;

    // laps
    final lp = Paint()
      ..color = const Color(0xFF555555)
      ..strokeWidth = 1;
    for (final l in s.laps.skip(1)) {
      canvas.drawLine(Offset(x(l.startSec), r.top), Offset(x(l.startSec), r.bottom), lp);
    }

    // HR profile 90..185
    final path = Path();
    var st = false;
    final step = math.max(1, s.length ~/ 800);
    for (var i = 0; i < s.length; i += step) {
      final h = s.hr[i];
      if (h.isNaN) continue;
      final y = r.bottom - ((h - 90) / 95).clamp(0.0, 1.0) * r.height;
      if (!st) {
        path.moveTo(x(s.t[i]), y);
        st = true;
      } else {
        path.lineTo(x(s.t[i]), y);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFFC0392B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);

    final win = Rect.fromLTRB(
        x(t0).clamp(r.left, r.right).toDouble(), r.top, x(t1).clamp(r.left, r.right).toDouble(), r.bottom);
    canvas.drawRect(win, Paint()..color = const Color(0x331565C0));
    canvas.drawRect(
        win,
        Paint()
          ..color = const Color(0xFF1565C0)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
    if (cursorT != null) {
      final cx = x(cursorT!);
      canvas.drawLine(Offset(cx, r.top), Offset(cx, r.bottom),
          Paint()..color = Colors.black87..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(covariant _OverviewPainter o) =>
      o.t0 != t0 || o.t1 != t1 || o.cursorT != cursorT || o.s != s;
}

// ---------------------------------------------------------------------------

class _ChartPainter extends CustomPainter {
  final ProcessedSeries series;
  final HrZones zones;
  final bool showCadence;
  final double t0;
  final double pps;
  final double? cursorT;

  _ChartPainter({
    required this.series,
    required this.zones,
    required this.showCadence,
    required this.t0,
    required this.pps,
    this.cursorT,
  });

  static const hrColor = Color(0xFFC62828);
  static const paceColor = Color(0xFF1565C0);
  static const cadColor = Color(0xFF2E7D32);
  static const eleFill = Color(0xFF8D6E4F);

  late Rect plot;
  late double t1;
  late double hrLo, hrHi, paceLo, paceHi;
  static const cadLo = 110.0, cadHi = 195.0;

  double xT(double t) => plot.left + (t - t0) * pps;
  double yHr(double v) => plot.bottom - (v - hrLo) / (hrHi - hrLo) * plot.height;
  double yPace(double p) =>
      plot.top + ((p - paceLo) / (paceHi - paceLo)).clamp(0.0, 1.0) * plot.height;
  double yCad(double c) =>
      plot.bottom - ((c - cadLo) / (cadHi - cadLo)).clamp(0.0, 1.0) * plot.height;

  @override
  void paint(Canvas canvas, Size size) {
    if (series.length < 2) return;
    plot = Rect.fromLTRB(_L.left, _L.top, size.width - _L.right, size.height - _L.bottom);
    t1 = t0 + plot.width / pps;
    _ranges();

    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFE8E6E3));

    canvas.save();
    canvas.clipRect(plot);
    _zonesBg(canvas);
    _grid(canvas);
    _elevation(canvas);
    _laps(canvas);
    _hrMaxLine(canvas);
    if (showCadence) _cadence(canvas);
    _line(canvas, series.paceMin, yPace, paceColor, 2.0, gapColor: paceColor);
    _line(canvas, series.hr, (v) => yHr(v.clamp(hrLo, hrHi).toDouble()), hrColor, 2.2,
        gapColor: const Color(0xFFFFC400));
    _units(canvas);
    _valueLabels(canvas);
    _cursor(canvas);
    canvas.restore();

    _axes(canvas, size);
  }

  void _ranges() {
    hrLo = 80;
    hrHi = 190;
    final fin = series.paceMin.where((v) => v.isFinite).toList()..sort();
    if (fin.length > 10) {
      final p90 = fin[(fin.length * 0.90).floor()];
      paceLo = 3.0;
      paceHi = math.min(16.0, (p90 * 2).ceil() / 2 + 2.5);
    } else {
      paceLo = 3;
      paceHi = 10;
    }
  }

  // Indices of the visible slice (+1 margin each side).
  (int, int) _vis() {
    final a = math.max(0, series.lowerBound(t0) - 1);
    final b = math.min(series.length - 1, series.lowerBound(t1) + 1);
    return (a, b);
  }

  void _zonesBg(Canvas c) {
    for (final z in zones.bands) {
      final top = yHr(math.min(z.high.toDouble(), hrHi));
      final bot = yHr(math.max(z.low.toDouble(), hrLo));
      if (bot <= top) continue;
      c.drawRect(Rect.fromLTRB(plot.left, top, plot.right, bot), Paint()..color = z.color);
    }
    final line = Paint()
      ..color = Colors.black.withOpacity(0.18)
      ..strokeWidth = 0.8;
    for (final z in zones.bands.skip(1)) {
      final y = yHr(z.low.toDouble());
      c.drawLine(Offset(plot.left, y), Offset(plot.right, y), line);
    }
    // big zone digits, fixed on screen
    for (var k = 0; k < zones.bands.length; k++) {
      final z = zones.bands[k];
      final top = yHr(math.min(z.high.toDouble(), hrHi));
      final bot = yHr(math.max(z.low.toDouble(), hrLo));
      if (bot - top < 14) continue;
      _text(c, '${k + 1}', Offset(plot.left + 14, (top + bot) / 2),
          Colors.black.withOpacity(0.16), math.min(28.0, (bot - top) * 0.8),
          bold: true, center: true);
    }
  }

  void _grid(Canvas c) {
    // 10-second lines (faint)
    if (pps * 10 >= 5) {
      final p = Paint()
        ..color = Colors.black.withOpacity(0.09)
        ..strokeWidth = 0.6;
      for (var t = (t0 / 10).ceil() * 10.0; t <= t1; t += 10) {
        if (t % 60 == 0) continue;
        final x = xT(t);
        c.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), p);
      }
    }
    // minute lines (strong)
    final mStep = pps * 60 >= 6 ? 60.0 : (pps * 300 >= 6 ? 300.0 : 600.0);
    final p = Paint()
      ..color = Colors.black.withOpacity(0.42)
      ..strokeWidth = 1.2;
    for (var t = (t0 / mStep).ceil() * mStep; t <= t1; t += mStep) {
      final x = xT(t);
      c.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), p);
    }
  }

  void _elevation(Canvas c) {
    final (a, b) = _vis();
    var lo = double.infinity, hi = -double.infinity;
    for (final e in series.ele) {
      if (e.isNaN) continue;
      lo = math.min(lo, e);
      hi = math.max(hi, e);
    }
    if (!lo.isFinite || hi - lo < 1) {
      lo = (lo.isFinite ? lo : 0) - 5;
      hi = lo + 10;
    }
    final h = plot.height * 0.22;
    double y(double e) => plot.bottom - 2 - (e - lo) / (hi - lo) * h;
    final path = Path()..moveTo(xT(series.t[a]), plot.bottom);
    for (var i = a; i <= b; i++) {
      path.lineTo(xT(series.t[i]), y(series.ele[i]));
    }
    path
      ..lineTo(xT(series.t[b]), plot.bottom)
      ..close();
    c.drawPath(path, Paint()..color = eleFill.withOpacity(0.35));
    final edge = Path();
    for (var i = a; i <= b; i++) {
      final p = Offset(xT(series.t[i]), y(series.ele[i]));
      i == a ? edge.moveTo(p.dx, p.dy) : edge.lineTo(p.dx, p.dy);
    }
    c.drawPath(
        edge,
        Paint()
          ..color = eleFill.withOpacity(0.8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
  }

  void _laps(Canvas c) {
    final p = Paint()
      ..color = const Color(0xFF263238)
      ..strokeWidth = 2;
    for (final l in series.laps) {
      if (l.startSec < t0 - 1 || l.startSec > t1 + 1) continue;
      final x = xT(l.startSec);
      if (l.index > 1) c.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), p);
      _tag(c, 'К${l.index}', Offset(x + 3, plot.top + 2), const Color(0xFF263238), Colors.white);
    }
  }

  /// Solid polyline over the data; holes (NaN or time gaps > 15 s) are
  /// bridged with a dashed segment in [gapColor].
  void _line(Canvas c, List<double> v, double Function(double) y, Color color, double w,
      {required Color gapColor, bool dashedAll = false}) {
    final (a, b) = _vis();
    // extend to the nearest valid samples outside the window so gaps at the
    // edges are bridged too
    var a2 = a, b2 = b;
    while (a2 > 0 && v[a2].isNaN) {
      a2--;
    }
    while (b2 < series.length - 1 && v[b2].isNaN) {
      b2++;
    }
    final runs = <List<Offset>>[];
    final gaps = <List<Offset>>[];
    var run = <Offset>[];
    Offset? last;
    double? lastT;
    for (var i = a2; i <= b2; i++) {
      final val = v[i];
      if (val.isNaN) continue;
      final t = series.t[i];
      final p = Offset(xT(t), y(val));
      if (last != null) {
        final hole = (i > 0 && v[i - 1].isNaN) || (t - lastT! > 15);
        if (hole) {
          gaps.add([last, p]);
          if (run.length > 1) runs.add(run);
          run = <Offset>[];
        }
      }
      run.add(p);
      last = p;
      lastT = t;
    }
    if (run.length > 1) runs.add(run);

    final sp = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final solid = Path();
    for (final r in runs) {
      if (dashedAll) {
        _dashInto(solid, r, 6, 4);
      } else {
        solid.addPolygon(r, false);
      }
    }
    c.drawPath(solid, sp);
    if (gaps.isNotEmpty) {
      final gp = Paint()
        ..color = gapColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = w
        ..isAntiAlias = true;
      final gpath = Path();
      for (final g in gaps) {
        _dashInto(gpath, g, 5, 4);
      }
      c.drawPath(gpath, gp);
    }
  }

  void _cadence(Canvas c) {
    _line(c, series.cad, yCad, cadColor.withOpacity(0.85), 1.6,
        gapColor: cadColor.withOpacity(0.45), dashedAll: true);
  }

  void _hrMaxLine(Canvas c) {
    final m = zones.hrMax.toDouble();
    if (m < hrLo || m > hrHi) return;
    final y = yHr(m);
    final path = Path();
    _dashInto(path, [Offset(plot.left, y), Offset(plot.right, y)], 9, 5);
    final paint = Paint()
      ..color = hrColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    c.drawPath(path, paint);
    _text(c, 'макс ${zones.hrMax}', Offset(plot.left + 4, y - 13), hrColor, 9.5, bold: true);
  }

  /// Appends a dashed version of polyline [pts] to [out] (cheap: no PathMetrics).
  static void _dashInto(Path out, List<Offset> pts, double on, double off) {
    var drawing = true;
    var left = on; // length left in the current dash/gap
    for (var k = 1; k < pts.length; k++) {
      var a = pts[k - 1];
      final b = pts[k];
      var segLen = (b - a).distance;
      if (segLen == 0) continue;
      final dir = (b - a) / segLen;
      if (drawing) out.moveTo(a.dx, a.dy);
      while (segLen > 0) {
        final step = math.min(left, segLen);
        final nxt = a + dir * step;
        if (drawing) out.lineTo(nxt.dx, nxt.dy);
        a = nxt;
        segLen -= step;
        left -= step;
        if (left <= 0) {
          drawing = !drawing;
          left = drawing ? on : off;
          if (drawing) out.moveTo(a.dx, a.dy);
        }
      }
    }
  }

  void _valueLabels(Canvas c) {
    const steps = [10.0, 20.0, 30.0, 60.0, 120.0, 300.0, 600.0];
    var step = steps.last;
    for (final s in steps) {
      if (s * pps >= 46) {
        step = s;
        break;
      }
    }
    for (var t = (t0 / step).ceil() * step; t <= t1; t += step) {
      final i = series.indexNearTime(t);
      if ((series.t[i] - t).abs() > 5) continue;
      final x = xT(t);
      final h = series.hr[i];
      if (!h.isNaN) {
        final y = yHr(h.clamp(hrLo, hrHi).toDouble());
        _tag(c, '${h.round()}', Offset(x, y - 15), hrColor, Colors.white, center: true);
      }
      final p = series.paceMin[i];
      if (p.isFinite && p < paceHi) {
        _tag(c, _fmtPace(p), Offset(x, yPace(p) + 4), paceColor, Colors.white, center: true);
      }
      if (showCadence) {
        final cd = series.cad[i];
        if (!cd.isNaN) {
          _tag(c, '${cd.round()}', Offset(x, yCad(cd) - 15), cadColor, Colors.white,
              center: true);
        }
      }
      final e = series.ele[i];
      if (!e.isNaN) {
        final ia = series.indexNearTime(t - 8), ib = series.indexNearTime(t + 8);
        final de = series.ele[ib] - series.ele[ia];
        final col = de > 0.6
            ? const Color(0xFFD32F2F)
            : (de < -0.6 ? const Color(0xFF2E7D32) : const Color(0xFF1565C0));
        _text(c, '${e.round()}', Offset(x, plot.bottom - 14), col, 10,
            center: true, bold: true);
      }
    }
  }

  void _units(Canvas c) {
    _tag(c, 'уд/мин', Offset(plot.left + 30, plot.top + 2), hrColor, Colors.white);
    final tp = _tp('мин/км', paceColor, 9.5, true);
    _tag(c, 'мин/км', Offset(plot.right - tp.width - 10, plot.top + 2), paceColor, Colors.white);
  }

  void _cursor(Canvas c) {
    final ct = cursorT;
    if (ct == null || ct < t0 || ct > t1) return;
    final x = xT(ct);
    c.drawLine(Offset(x, plot.top), Offset(x, plot.bottom),
        Paint()..color = Colors.black87..strokeWidth = 1.4);
    final i = series.indexNearTime(ct);
    void dot(double y, Color col) {
      c.drawCircle(Offset(x, y), 5, Paint()..color = Colors.white);
      c.drawCircle(Offset(x, y), 3.5, Paint()..color = col);
    }

    if (!series.hr[i].isNaN) dot(yHr(series.hr[i].clamp(hrLo, hrHi).toDouble()), hrColor);
    if (series.paceMin[i].isFinite) dot(yPace(series.paceMin[i]), paceColor);
    if (showCadence && !series.cad[i].isNaN) dot(yCad(series.cad[i]), cadColor);
  }

  void _axes(Canvas c, Size size) {
    // HR ticks (left)
    for (var v = (hrLo / 10).ceil() * 10.0; v <= hrHi; v += 10) {
      final y = yHr(v);
      _text(c, '${v.round()}', Offset(_L.left - _L.gap, y), hrColor, _L.font,
          right: true, vcenter: true);
    }
    // pace ticks (right)
    final pStep = (paceHi - paceLo) > 6 ? 1.0 : 0.5;
    for (var p = (paceLo / pStep).ceil() * pStep; p <= paceHi; p += pStep) {
      _text(c, _fmtPace(p), Offset(plot.right + _L.gap, yPace(p)), paceColor, _L.font,
          vcenter: true);
    }

    // time row
    const tSteps = [10.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1200.0];
    var ts = tSteps.last;
    for (final s in tSteps) {
      if (s * pps >= 48) {
        ts = s;
        break;
      }
    }
    for (var t = (t0 / ts).ceil() * ts; t <= t1; t += ts) {
      final x = xT(t);
      final major = t % 60 == 0;
      _text(c, _fmtHms(t), Offset(x, plot.bottom + 3), major ? Colors.black87 : Colors.black45, 10,
          center: true, bold: major);
    }

    // distance row
    const dSteps = [0.05, 0.1, 0.2, 0.5, 1.0, 2.0];
    final d0 = series.dist[series.indexNearTime(t0)] / 1000;
    final d1 = series.dist[series.indexNearTime(t1)] / 1000;
    final kmPerPx = (d1 - d0) / math.max(1.0, plot.width);
    var ds = dSteps.last;
    for (final s in dSteps) {
      if (kmPerPx <= 0 || s / kmPerPx >= 44) {
        ds = s;
        break;
      }
    }
    for (var k = (d0 / ds).ceil(); k * ds <= d1 + 1e-9; k++) {
      final km = k * ds;
      final t = series.timeAtDist(km * 1000);
      if (t == null || t < t0 || t > t1) continue;
      final x = xT(t);
      final whole = (km - km.round()).abs() < 1e-6;
      _text(c, '${km.toStringAsFixed(ds < 0.1 ? 2 : (whole ? 0 : 1)).replaceAll('.', ',')} км',
          Offset(x, plot.bottom + 18), whole ? const Color(0xFF1565C0) : Colors.black54, 9,
          center: true, bold: whole);
    }
  }

  // ---- text helpers --------------------------------------------------------

  static final Map<String, TextPainter> _tpCache = {};
  static final Paint _fill = Paint();
  static final Paint _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.8;

  static TextPainter _tp(String s, Color color, double size, bool bold) {
    final key = '$s|${color.value}|$size|$bold';
    final hit = _tpCache[key];
    if (hit != null) return hit;
    if (_tpCache.length > 4000) _tpCache.clear();
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
            color: color, fontSize: size, fontWeight: bold ? FontWeight.w700 : FontWeight.w500),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return _tpCache[key] = tp;
  }

  void _text(Canvas c, String s, Offset o, Color color, double size,
      {bool bold = false, bool center = false, bool right = false, bool vcenter = false}) {
    final tp = _tp(s, color, size, bold);
    var dx = o.dx;
    var dy = o.dy;
    if (center) dx -= tp.width / 2;
    if (right) dx -= tp.width;
    if (vcenter || (center && size > 14)) dy -= tp.height / 2;
    tp.paint(c, Offset(dx, dy));
  }

  void _tag(Canvas c, String s, Offset o, Color fg, Color bg, {bool center = false}) {
    final tp = _tp(s, fg, 9.5, true);
    final w = tp.width + 6, h = tp.height + 2;
    final x = center ? o.dx - w / 2 : o.dx;
    final r = RRect.fromRectAndRadius(Rect.fromLTWH(x, o.dy, w, h), const Radius.circular(3));
    c.drawRRect(r, _fill..color = bg.withOpacity(0.9));
    c.drawRRect(r, _stroke..color = fg);
    tp.paint(c, Offset(x + 3, o.dy + 1));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) =>
      old.series != series ||
      old.t0 != t0 ||
      old.pps != pps ||
      old.cursorT != cursorT ||
      old.zones != zones ||
      old.showCadence != showCadence;
}

String _fmtHms(double s) {
  final v = s.round();
  final h = v ~/ 3600;
  final m = (v % 3600) ~/ 60;
  final sec = v % 60;
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  return '$m:${sec.toString().padLeft(2, '0')}';
}

String _fmtPace(double p) {
  if (!p.isFinite) return '–';
  var mins = p.floor();
  var secs = ((p - mins) * 60).round();
  if (secs == 60) {
    mins++;
    secs = 0;
  }
  return '$mins:${secs.toString().padLeft(2, '0')}';
}

String fmtHms(double s) => _fmtHms(s);
String fmtPace(double p) => _fmtPace(p);
