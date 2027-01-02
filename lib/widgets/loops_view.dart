import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/scheduler.dart' show Ticker;

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/loops.dart';
import '../services/series_processor.dart';
import 'still.dart';
import 'vol.dart';
import 'workout_chart.dart' show chartBottomBand, fmtHms, fmtPace, speedMode;

/// Colour of the loop [k] of [n]: heart rate in reds, pace in blues, as everywhere in the app; the
/// later the loop, the fuller the colour (the darker by day).
Color loopColor(bool dark, int k, int n, {required bool hr}) {
  final (a, b) = hr
      ? (dark ? (const Color(0xFFFFD9D6), const Color(0xFFFF1F1F)) : (const Color(0xFFF29A94), const Color(0xFF9E0000)))
      : (dark ? (const Color(0xFFD6ECFF), const Color(0xFF1E88FF)) : (const Color(0xFF8CC0EE), const Color(0xFF0A3F8F)));
  return Color.lerp(a, b, n <= 1 ? 1 : k / (n - 1))!;
}

/// The number of the loop [k] of [n], half in the colour of its heart rate, half in that of its pace.
class LoopChip extends StatelessWidget {
  final int k, n;
  final bool dark;
  const LoopChip(this.k, this.n, this.dark, {super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 26,
        height: 16,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            gradient: LinearGradient(colors: [
              for (final hr in [true, true, false, false]) loopColor(dark, k, n, hr: hr)
            ], stops: const [0, .5, .5, 1]),
            borderRadius: BorderRadius.circular(4)),
        child: Text('${k + 1}',
            textScaler: TextScaler.noScaling,
            style: TextStyle(
                fontSize: 12.5, height: 1, fontWeight: FontWeight.w800, color: dark ? Colors.black87 : Colors.white)),
      );
}

/// Stands in place of the data row: number and time of every loop; of one left early or joined on
/// the way its length. A tap on a loop switches it on or off ([hot]: those that are on).
class LoopsBar extends StatelessWidget {
  final Loops loops;
  final Palette pal;
  final Set<int> hot; // the ones that are on, the others are pale
  final ValueChanged<int> onTap;
  final VoidCallback? onHold; // a long press on any of them
  final bool land; // one row
  final int now; // the loop the runner is in: in a frame; -1: none
  const LoopsBar({super.key, required this.loops, required this.pal, required this.hot, required this.onTap, this.onHold, this.land = false, this.now = -1});

  @override
  Widget build(BuildContext context) =>
      Still((loops, pal, hot.join(' '), land, now, Lang.code.value, MediaQuery.textScalerOf(context)), () => _bar());

  Widget _bar() {
    final all = loops.all, n = all.length;
    Widget cell(int k) {
      final l = all[k];
      final what = l.whole
          ? fmtHms(l.seconds)
          : '${Lang.num(((l.to - l.from) / 1000).toStringAsFixed(1))} ${tr('км', 'km')}';
      final parts = [
        LoopChip(k, n, pal.dark),
        if (land) const SizedBox(width: 5),
        Text(what,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
                fontSize: 13, height: 1.1, fontWeight: FontWeight.w800, color: l.whole ? pal.text : pal.muted)),
      ];
      return Semantics(
        button: true,
        label: '${tr('Круг', 'Loop')} ${k + 1}, $what',
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap(k),
          onLongPress: onHold == null
              ? null
              : () {
                  HapticFeedback.vibrate(); // the phone's own "long press"
                  onHold!();
                },
          child: Opacity(
            opacity: hot.contains(k) ? 1 : .4,
            child: Center(
              child: Container(
                // the frame of the strip above the chart: the same colour
                height: land ? 26 : 42,
                padding: EdgeInsets.symmetric(horizontal: land ? 6 : 8),
                foregroundDecoration: k == now
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                            width: 1.5, color: pal.dark ? const Color(0xFF90CAF9) : const Color(0xFF1565C0)))
                    : null,
                child: land
                    ? Row(mainAxisSize: MainAxisSize.min, children: parts)
                    : Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: parts),
              ),
            ),
          ),
        ),
      );
    }

    final least = land ? 92.0 : (all.any((l) => l.seconds >= 3600) ? 64.0 : 54.0);
    return Container(
      height: land ? 32 : 46,
      color: pal.panel,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: LayoutBuilder(
        // more loops than fit in the width: the row is scrolled
        builder: (_, box) => box.maxWidth / n >= least
            ? Row(children: [for (var k = 0; k < n; k++) Expanded(child: cell(k))])
            : ListView(
                scrollDirection: Axis.horizontal,
                children: [for (var k = 0; k < n; k++) SizedBox(width: least, child: cell(k))]),
      ),
    );
  }
}

/// The loops drawn over one another: heart rate on the zones above, pace below; metres from the
/// place where a loop begins. Stands in place of the chart.
class LoopsChart extends StatefulWidget {
  final ProcessedSeries series;
  final Loops loops;
  final HrZones zones;
  final Palette pal;
  final int? last; // of those that are on the one switched on last
  final Set<int> hot; // the ones that are on, the others are pale
  final double? cursorT;

  /// The scales: heart rate, pace; a folded one is a thin strip and leaves its room to the chart. A
  /// tap on a scale (true: the left one).
  final (bool, bool) scales;
  final ValueChanged<bool>? onScale;

  /// A finger on the chart: that moment of the loop switched on last, else of the one the cursor is in
  /// if it is on.
  final ValueChanged<double> onSeek;

  /// The part of the way on the stretched chart, metres; null: the whole of it.
  final ValueChanged<(double, double)?>? onView;
  const LoopsChart(
      {super.key,
      required this.series,
      required this.loops,
      this.last,
      required this.zones,
      required this.pal,
      required this.hot,
      this.cursorT,
      this.scales = (true, true),
      this.onScale,
      required this.onSeek,
      this.onView});

  static const left = 24.0, right = 33.0; // "12:00" has to go in
  static const folded = 7.0; // as on the ordinary chart

  /// What the scales take on the left and on the right.
  static (double, double) sides((bool, bool) scales) => (scales.$1 ? left : folded, scales.$2 ? right : folded);

  /// The loop with the moment [t]; -1: none.
  static int loopAt(Loops l, double? t) =>
      t == null ? -1 : l.all.indexWhere((q) => t >= q.t0 && t < q.t1 || t == q.t1 && q == l.all.last);

  /// Metres from the beginning of the way at the moment [t] of the loop [q]. Loops measured a
  /// little longer or shorter are brought to the same length, so the same place is over itself.
  static double metres(ProcessedSeries s, Loop q, double t) {
    final a = s.distAt(q.t0), b = s.distAt(q.t1);
    return q.from + (b > a ? (s.distAt(t) - a) / (b - a) : 0) * (q.to - q.from);
  }

  static double timeOf(ProcessedSeries s, Loop q, double m) {
    final a = s.distAt(q.t0), b = s.distAt(q.t1);
    final u = ((m - q.from) / (q.to - q.from)).clamp(0.0, 1.0);
    // the end belongs to the next loop already
    final last = math.max(q.t0, q.t1 - .5);
    return (s.timeAtDist(a + (b - a) * u) ?? q.t0).clamp(q.t0, last).toDouble();
  }

  @override
  State<LoopsChart> createState() => _LoopsChartState();
}

class _LoopsChartState extends State<LoopsChart> with SingleTickerProviderStateMixin {
  // the part of the way on the screen, metres; the whole of it at first
  double _a = 0;
  late double _span = widget.loops.length;
  double get _len => widget.loops.length;

  /// Nothing shorter is worth looking at.
  double get _least => math.min(_len, math.max(40, _len / 25));

  double _w = 1; // width of the field, px
  double get _l => LoopsChart.sides(widget.scales).$1;
  double? _sought; // the moment asked for by the finger
  final _at = <int, Offset>{}; // fingers
  bool _two = false; // there have been two of them since the first came down
  double _gap0 = 1, _span0 = 1, _under = 0; // when the second one came down: how far apart, the span, the place between
  late final Ticker _edge = createTicker(_slide);
  Duration _last = Duration.zero;
  double _finger = 0;
  DateTime _tap = DateTime(0);
  Offset _tapAt = Offset.zero;

  @override
  void dispose() {
    _edge.dispose();
    super.dispose();
  }

  void _show(double a, double span) {
    _span = span.clamp(_least, _len).toDouble();
    _a = a.clamp(0, _len - _span).toDouble();
    if (_telling || widget.onView == null) return;
    _telling = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _telling = false;
      if (mounted) widget.onView?.call(_span > _len - .5 ? null : (_a, _a + _span));
    });
  }

  bool _telling = false; // once a frame, when it is over

  @override
  void didUpdateWidget(LoopsChart old) {
    super.didUpdateWidget(old);
    if (!identical(old.loops, widget.loops)) {
      _show(0, _len);
      return;
    }
    // the runner goes on: the stretched chart goes along
    final t = widget.cursorT;
    if (t == null || t == old.cursorT || _at.isNotEmpty || _span >= _len) return;
    if (_sought != null && (t - _sought!).abs() < 2) return;
    _sought = null;
    final k = LoopsChart.loopAt(widget.loops, t);
    if (k < 0) return;
    final m = LoopsChart.metres(widget.series, widget.loops.all[k], t);
    if (m > _a + .85 * _span) _show(m - .85 * _span, _span);
    if (m < _a + .15 * _span) _show(m - .15 * _span, _span);
  }

  void _seek(double px) {
    final w = widget, all = w.loops.all, at = LoopsChart.loopAt(w.loops, w.cursorT);
    final k = w.last ??
        (at >= 0 && (w.hot.isEmpty || w.hot.contains(at))
            ? at
            : all.indexed
                .firstWhere((e) => w.hot.isEmpty ? e.$2.whole : w.hot.contains(e.$1) && (e.$2.whole || w.hot.length == 1),
                    orElse: () => (w.hot.isEmpty ? 0 : w.hot.first, all.first))
                .$1);
    final u = ((px - _l) / _w).clamp(0.0, 1.0);
    final t = LoopsChart.timeOf(w.series, all[k], _a + u * _span);
    _sought = t;
    w.onSeek(t);
  }

  // ---- one finger: the cursor; at the edge of a stretched chart the chart moves on under it ----
  void _drag(Offset p) {
    if (_two) return;
    _finger = p.dx;
    _seek(p.dx);
    if (_push() != 0 && !_edge.isActive) {
      _last = Duration.zero;
      _edge.start();
    }
  }

  /// How hard the finger pushes the edge, -1..1.
  double _push() {
    const zone = 28.0;
    final x = _finger - _l;
    if (x < zone && _a > 0) return -((zone - x) / zone).clamp(0.0, 1.0);
    if (x > _w - zone && _a + _span < _len) return ((x - _w + zone) / zone).clamp(0.0, 1.0);
    return 0;
  }

  void _slide(Duration el) {
    final ms = _last == Duration.zero ? 8.0 : ((el - _last).inMicroseconds / 1000).clamp(0.0, 50.0);
    _last = el;
    final v = _at.length == 1 && !_two ? _push() : 0.0;
    if (v == 0) {
      _edge.stop();
      return;
    }
    setState(() => _show(_a + v * _span * ms / 1100, _span));
    _seek(_finger);
  }

  // ---- two fingers: wider, narrower, aside ----
  void _down(PointerDownEvent e) {
    if (_at.isEmpty) _two = false;
    _at[e.pointer] = e.localPosition;
    if (_at.length == 2) {
      _two = true;
      _hold();
    }
  }

  (double, double) _pair() {
    final p = _at.values.take(2).toList();
    return ((p[0].dx + p[1].dx) / 2, math.max((p[0] - p[1]).distance, 40));
  }

  void _hold() {
    final (mid, gap) = _pair();
    _gap0 = gap;
    _span0 = _span;
    _under = _a + (mid - _l) / _w * _span;
  }

  void _move(PointerMoveEvent e) {
    _at[e.pointer] = e.localPosition;
    if (_at.length != 2) return;
    final (mid, gap) = _pair();
    setState(() {
      final span = (_span0 * _gap0 / gap).clamp(_least, _len).toDouble();
      _show(_under - (mid - _l) / _w * span, span);
    });
  }

  void _up(PointerEvent e) {
    _at.remove(e.pointer);
    if (_at.length == 2) _hold();
    if (_at.isEmpty && _two) setState(() {}); // the chart stands still: its picture may be kept
  }

  void _onTap(TapUpDetails d) {
    if (_two) return;
    // the scales; of a folded one a little more than is seen
    final px = d.localPosition.dx;
    final l = math.max(_l, 16), r = math.min(_l + _w, context.size!.width - 16);
    if (px < l || px > r) {
      _tap = DateTime(0);
      widget.onScale?.call(px < l);
      return;
    }
    final now = DateTime.now();
    if (now.difference(_tap).inMilliseconds < 300 && (d.localPosition - _tapAt).distance < 40) {
      _tap = DateTime(0);
      setState(() => _show(0, _len));
      return;
    }
    _tap = now;
    _tapAt = d.localPosition;
    _seek(d.localPosition.dx);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        final w = widget, view = (_a, _a + _span);
        final (l, r) = LoopsChart.sides(w.scales);
        _w = math.max(1, box.maxWidth - l - r);
        final at = LoopsChart.loopAt(w.loops, w.cursorT);
        double? x, m;
        if (at >= 0) {
          m = LoopsChart.metres(w.series, w.loops.all[at], w.cursorT!);
          x = l + (m - _a) / _span * _w;
          if (x < l - .5 || x > l + _w + .5) x = null;
        }
        return Listener(
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _up,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _onTap,
            onHorizontalDragUpdate: (d) => _drag(d.localPosition),
            child: Stack(fit: StackFit.expand, children: [
              RepaintBoundary(
                  child: CustomPaint(
                      painter: _LoopsPainter(w.series, w.loops, w.zones, w.pal, w.hot, speedMode, Lang.code.value, view, w.scales, at,
                          moving: _at.length > 1 || _edge.isActive || _span < _len && _sought == null))),
              CustomPaint(painter: _LinePainter(x, w.pal.cursor.withOpacity(.4), _Curves.of(w.series, w.loops, speedMode), w.scales)),
              CustomPaint(
                  painter: _WayPainter(w.pal, Lang.code.value, view, LoopsChart.sides(w.scales), x == null ? null : (x, m!), w.loops.length)),
              if (x != null) CustomPaint(painter: _ValuesPainter(w.series, w.loops, w.hot, w.pal, speedMode, w.scales, m!, x, at)),
            ]),
          ),
        );
      });
}

/// The readings of the loops and the scales they need: worked out once for a group.
class _Curves {
  final List<Float64List> way = [], hr = [], pace = []; // of every loop; NaN: no reading
  bool hasHr = false, hasPace = false;
  (double, double) hrFit = (0, 1), paceFit = (0, 1);
  final bool speed;

  static final _kept = Expando<(bool, _Curves)>();
  static _Curves of(ProcessedSeries s, Loops g, bool speed) {
    final hit = _kept[g];
    if (hit != null && hit.$1 == speed) return hit.$2;
    final v = _Curves._(s, g, speed);
    _kept[g] = (speed, v);
    return v;
  }

  _Curves._(ProcessedSeries s, Loops g, this.speed) {
    final hs = <double>[], ps = <double>[];
    for (final q in g.all) {
      final a = math.min(s.lowerBound(q.t0), s.length - 1), b = math.min(s.lowerBound(q.t1), s.length - 1);
      final n = b - a + 1, w = Float64List(n), h = Float64List(n), p = Float64List(n);
      for (var i = a; i <= b; i++) {
        w[i - a] = LoopsChart.metres(s, q, s.t[i].clamp(q.t0, q.t1).toDouble());
        var sum = 0.0;
        var many = 0;
        for (var k = math.max(0, i - 3); k <= i + 3 && k < s.hr.length; k++) {
          if (s.hr[k].isFinite) {
            sum += s.hr[k];
            many++;
          }
        }
        h[i - a] = many > 0 ? sum / many : double.nan;
        if (many > 0) hs.add(sum / many);
        final v = s.paceMin[i];
        final ok = v.isFinite && v > 0;
        p[i - a] = ok ? (speed ? 60 / v : v) : double.nan;
        if (ok) ps.add(p[i - a]);
      }
      way.add(w);
      hr.add(h);
      pace.add(p);
    }
    hasHr = hs.isNotEmpty;
    hasPace = ps.isNotEmpty;
    if (hasHr) hrFit = _fit(hs, 0, 1, 3, 20);
    if (hasPace) paceFit = speed ? _fit(ps, .03, .995, 1, 5) : _fit(ps, .005, .97, .15, 1);
  }

  // the scale takes what the loops hold, a share of the readings at each end aside
  static (double, double) _fit(List<double> o, double a, double b, double room, double least) {
    o.sort();
    var lo = o[((o.length - 1) * a).round()] - room, hi = o[((o.length - 1) * b).round()] + room;
    if (hi - lo < least) {
      final m = (lo + hi) / 2;
      lo = m - least / 2;
      hi = m + least / 2;
    }
    return (lo, hi);
  }

  /// The reading of the loop [k] at [m] metres of the way, where its line goes; null: none there.
  double? at(int k, double m, {required bool hr}) {
    final w = way[k], v = hr ? this.hr[k] : pace[k];
    if (w.isEmpty || m < w.first - 3 || m > w.last + 3) return null;
    var lo = 0, hi = w.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (w[mid] < m) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final i = math.max(lo - 1, 0), a = v[i], b = v[lo];
    if (a.isNaN || b.isNaN) return a.isNaN ? (b.isNaN ? null : b) : a;
    final d = w[lo] - w[i];
    return d <= 0 ? b : a + (b - a) * ((m - w[i]) / d).clamp(0.0, 1.0);
  }

  /// The two fields, one over the other.
  (Rect, Rect) fields(Size size, (bool, bool) scales) {
    final (l, r) = LoopsChart.sides(scales);
    final all = Rect.fromLTRB(l, 0, size.width - r, size.height - chartBottomBand);
    return hasHr && hasPace
        ? (Rect.fromLTRB(all.left, all.top, all.right, all.center.dy - 2), Rect.fromLTRB(all.left, all.center.dy + 2, all.right, all.bottom))
        : (all, all);
  }

  double yHr(Rect r, double v) => r.bottom - (v - hrFit.$1) / (hrFit.$2 - hrFit.$1) * r.height;
  double yPace(Rect r, double v) {
    final (lo, hi) = paceFit;
    final u = (v.clamp(lo - (hi - lo), hi + (hi - lo)) - lo) / (hi - lo);
    return speed ? r.bottom - u * r.height : r.top + u * r.height;
  }
}

/// Where the cursor crosses the loops that are on: a dot on the line, beside it the figure and the
/// number of the loop in a circle of its colour, as in the row of the loops.
class _ValuesPainter extends CustomPainter {
  final ProcessedSeries s;
  final Loops group;
  final Set<int> hot;
  final Palette pal;
  final bool speed;
  final (bool, bool) scales;
  final double m, x; // the place on the way and on the screen
  final int at; // the loop of the runner: its dot is larger
  _ValuesPainter(this.s, this.group, this.hot, this.pal, this.speed, this.scales, this.m, this.x, this.at);

  static final _text = <(String, int), TextPainter>{};
  static TextPainter _tp(String t, Color col) => _text[(t, col.toARGB32())] ??= () {
        if (_text.length > 600) _text.clear();
        return TextPainter(
            text: TextSpan(text: t, style: TextStyle(fontSize: 10.5, height: 1, fontWeight: FontWeight.w800, color: col)),
            textDirection: TextDirection.ltr)
          ..layout();
      }();

  @override
  void paint(Canvas c, Size size) {
    final v = _Curves.of(s, group, speed);
    final (hrBox, paceBox) = v.fields(size, scales);
    if (v.hasHr) _field(c, hrBox, v, true);
    if (v.hasPace) _field(c, paceBox, v, false);
  }

  void _field(Canvas c, Rect box, _Curves v, bool hr) {
    final n = group.all.length, list = <(int, double, TextPainter, Color)>[];
    for (final k in hot) {
      final q = v.at(k, m, hr: hr);
      if (q == null) continue;
      final col = loopColor(pal.dark, k, n, hr: hr);
      final t = hr ? '${q.round()}' : speed ? Lang.num(q.toStringAsFixed(1)) : fmtPace(q);
      list.add((k, (hr ? v.yHr(box, q) : v.yPace(box, q)).clamp(box.top + 2, box.bottom - 2).toDouble(), _tp(t, pal.dark ? col : Color.lerp(col, Colors.black, .35)!), col)); // the pale ones by day too
    }
    if (list.isEmpty) return;
    list.sort((a, b) => a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
    // the boxes: as near to their dots as they can be, none over another
    const gap = 2.0;
    final h = math.min(16.0, (box.height - 4) / list.length - gap);
    final ys = [for (final e in list) e.$2], lo = box.top + 2 + h / 2, hi = box.bottom - 2 - h / 2;
    for (var turn = 0; turn < 40; turn++) {
      var moved = false;
      for (var i = 0; i + 1 < ys.length; i++) {
        final d = h + gap - (ys[i + 1] - ys[i]);
        if (d > .05) {
          ys[i] -= d / 2;
          ys[i + 1] += d / 2;
          moved = true;
        }
      }
      if (ys.first < lo) ys.first = lo;
      if (ys.last > hi) ys.last = hi;
      if (!moved) break;
    }
    final ink = pal.dark ? Colors.black87 : Colors.white;
    final nums = [for (final e in list) _tp('${e.$1 + 1}', ink)];
    final round = math.max(h, nums.fold(0.0, (a, e) => math.max(a, e.width)) + 5); // two digits: a little wider
    final wide = list.fold(0.0, (a, e) => math.max(a, e.$3.width)) + 9, all = wide + 2 + round;
    final right = x + 9 + all < box.right;
    for (final (i, (_, y, tp, col)) in list.indexed) {
      final b = Rect.fromLTWH(right ? x + 9 : x - 9 - all, ys[i] - h / 2, wide, h);
      final o = Rect.fromLTWH(b.right + 2, b.top, round, h);
      c.drawLine(
          Offset(x, y),
          Offset(right ? b.left : o.right, ys[i]),
          Paint()
            ..color = col.withOpacity(.7)
            ..strokeWidth = 1);
      final rr = RRect.fromRectAndRadius(b, const Radius.circular(4));
      c.drawRRect(rr, Paint()..color = pal.dark ? const Color(0xF0222222) : const Color(0xF5FFFFFF));
      c.drawRRect(
          rr.deflate(.5),
          Paint()
            ..color = col
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
      tp.paint(c, b.center - Offset(tp.width / 2, tp.height / 2));
      c.drawRRect(RRect.fromRectAndRadius(o, Radius.circular(h / 2)), Paint()..color = col);
      nums[i].paint(c, o.center - Offset(nums[i].width / 2, nums[i].height / 2));
    }
    for (final (k, y, _, col) in list) {
      final big = k == at;
      c.drawCircle(Offset(x, y), big ? 4.6 : 3.6, Paint()..color = pal.dark ? Colors.black : Colors.white);
      c.drawCircle(Offset(x, y), big ? 3.4 : 2.6, Paint()..color = col);
    }
  }

  @override
  bool shouldRepaint(_ValuesPainter o) =>
      o.x != x || o.m != m || o.scales != scales || o.at != at || o.group != group || o.pal != pal || o.speed != speed || !setEquals(o.hot, hot);
}

/// The cursor line: over the fields and the scale of the way, not over the gaps between them.
class _LinePainter extends CustomPainter {
  final double? x;
  final Color color;
  final _Curves curves;
  final (bool, bool) scales;
  _LinePainter(this.x, this.color, this.curves, this.scales);

  @override
  void paint(Canvas c, Size size) {
    if (x == null) return;
    final (hr, pace) = curves.fields(size, scales);
    final low = size.height - chartBottomBand;
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.2;
    void line(double a, double b) => c.drawLine(Offset(x!, a), Offset(x!, b), p);
    line(hr.top, hr.bottom);
    if (pace.top > hr.bottom) line(pace.top, pace.bottom);
    line(low + 2, size.height - 1);
  }

  @override
  bool shouldRepaint(_LinePainter o) => o.x != x || o.color != color || !identical(o.curves, curves) || o.scales != scales;
}

/// Round steps of the way for [span] metres: about six figures, twice to five times as many thin lines.
(double, double) _steps(double span) => switch (span) {
      <= 130 => (20.0, 10.0),
      <= 260 => (50.0, 10.0),
      <= 700 => (100.0, 50.0),
      <= 1500 => (200.0, 50.0),
      <= 3500 => (500.0, 100.0),
      <= 7000 => (1000.0, 200.0),
      _ => (2000.0, 500.0),
    };

/// The scale of the way and, on the cursor, how far along the loop it stands. The figures it covers
/// are left out.
class _WayPainter extends CustomPainter {
  final Palette pal;
  final String lang;
  final (double, double) view; // the part of the way on the screen, metres
  final (double, double) sides; // the scales at the left and at the right
  final (double, double)? cursor; // on the screen and on the way
  final double length; // of a loop: a short one is told to a metre
  _WayPainter(this.pal, this.lang, this.view, this.sides, this.cursor, this.length);

  static final _text = <(String, int, double), TextPainter>{};
  static TextPainter _tp(String t, Color col, double fs) => _text[(t, col.toARGB32(), fs)] ??= () {
        if (_text.length > 400) _text.clear();
        return TextPainter(
            text: TextSpan(text: t, style: TextStyle(fontSize: fs, fontWeight: FontWeight.w800, color: col)),
            textDirection: TextDirection.ltr)
          ..layout();
      }();

  @override
  void paint(Canvas c, Size size) {
    final (m0, m1) = view;
    final (l, r) = sides;
    final span = m1 - m0, low = size.height - chartBottomBand / 2 + 1;
    final (mark, _) = _steps(span);
    double x(double m) => l + (m - m0) / span * (size.width - l - r);

    RRect? box;
    TextPainter? now;
    if (cursor case (final at, final m)) {
      now = _tp(Lang.num((m / 1000).toStringAsFixed(length < 400 ? 3 : 2)), pal.distAxis, 11.5);
      final wide = now.width + 12;
      box = RRect.fromRectAndRadius(
          Rect.fromLTWH((at - wide / 2).clamp(2.0, size.width - wide - 2), low - 10, wide, 20), const Radius.circular(5));
    }
    void text(String t, double at, double ax) {
      final tp = _tp(t, pal.distAxis, 10), left = at - tp.width * ax;
      if (box != null && left < box.right + 4 && left + tp.width > box.left - 4) return;
      tp.paint(c, Offset(left, low - tp.height / 2));
    }

    for (var k = (m0 / mark - 1e-6).ceil(); k * mark < m1 - .012 * span; k++) {
      final m = k * mark / 1000;
      final t = k == 0 ? '0' : Lang.num(mark >= 1000 ? '${m.round()}' : m.toStringAsFixed(mark < 100 ? 2 : 1));
      // "km" keeps its place at the right; a figure is not cut by the edge at the left
      if (x(k * mark) < size.width - LoopsChart.right - 6) text(t, k == 0 ? x(0) : math.max(x(k * mark), 14), .5);
    }
    text(tr('км', 'km'), size.width - LoopsChart.right + 6, 0);
    if (box == null || now == null) return;
    c.drawRRect(box, Paint()..color = pal.dark ? const Color(0xFF222222) : Colors.white);
    c.drawRRect(
        box.deflate(.5),
        Paint()
          ..color = pal.distAxis
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    now.paint(c, box.center - Offset(now.width / 2, now.height / 2));
  }

  @override
  bool shouldRepaint(_WayPainter o) =>
      o.cursor != cursor || o.view != view || o.sides != sides || o.pal != pal || o.lang != lang || o.length != length;
}

class _LoopsPainter extends CustomPainter {
  final ProcessedSeries s;
  final Loops group;
  final HrZones zones;
  final Palette pal;
  final Set<int> hot; // the ones that are on
  final bool speed;
  final String lang;
  final (double, double) view; // the part of the way on the screen, metres
  final (bool, bool) scales; // heart rate, pace
  final int now; // the loop the runner is in: its line is thicker and over the others
  final bool moving; // no picture of it is kept

  /// The zones are made anew at every build: told apart by their bounds.
  late final String _bands = [for (final z in zones.bands) '${z.low}-${z.high}'].join(',');
  _LoopsPainter(this.s, this.group, this.zones, this.pal, this.hot, this.speed, this.lang, this.view, this.scales, this.now, {this.moving = false});

  // painted once, then the ready picture lies under the cursor
  @override
  void paint(Canvas c, Size size) => moving
      ? _draw(c, size)
      : ready(c, Offset.zero & size, ('loops', s, group, _bands, pal, hot.join(' '), speed, lang, view, scales, now), (c) => _draw(c, size),
          pad: 0);

  void _draw(Canvas c, Size size) {
    const band = chartBottomBand;
    final (l, r) = LoopsChart.sides(scales);
    final (m0, m1) = view;
    final loops = group.all, curves = _Curves.of(s, group, speed), span = m1 - m0;
    c.drawRect(Offset.zero & size, Paint()..color = pal.gap);
    c.drawRect(Rect.fromLTRB(0, 0, size.width, size.height - band), Paint()..color = pal.bg);
    paintVol(c, Rect.fromLTRB(0, size.height - band + 2, size.width, size.height), VolDeco.panel(pal.dark));
    final all = Rect.fromLTRB(l, 0, size.width - r, size.height - band);
    double x(double m) => all.left + (m - m0) / span * all.width;

    void text(String t, Offset at, Color col, double fs, {double ax = .5, double ay = .5}) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontSize: fs, fontWeight: FontWeight.w800, color: col)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, at - Offset(tp.width * ax, tp.height * ay));
      tp.dispose();
    }

    void icon(IconData i, Offset at, Color col) {
      final tp = TextPainter(
          text: TextSpan(
              text: String.fromCharCode(i.codePoint),
              style: TextStyle(fontSize: 14, color: col).copyWith(fontFamily: i.fontFamily, package: i.fontPackage)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, at - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
    }

    final (mark, thin) = _steps(span);

    void lines(Rect box, List<Float64List> v, double Function(double) y, {required bool hr}) {
      for (var k = (m0 / thin - 1e-6).ceil(); k * thin <= m1 + 1e-6; k++) {
        final m = k * thin;
        c.drawLine(
            Offset(x(m), box.top),
            Offset(x(m), box.bottom),
            Paint()
              ..color = m % mark == 0 ? pal.gridMin : pal.grid10
              ..strokeWidth = .6);
      }
      c.save();
      c.clipRect(box);
      // the ones that are on over the others
      for (final k in [
        for (var i = 0; i < loops.length; i++)
          if (!hot.contains(i)) i,
        for (final k in hot)
          if (k != now) k,
        if (hot.contains(now)) now
      ]) {
        final p = Path(), way = curves.way[k], vals = v[k];
        var on = false;
        for (var i = 0; i < way.length; i++) {
          final q = vals[i];
          // one point beyond each edge is enough
          if (q.isNaN || i + 1 < way.length && way[i + 1] < m0) continue;
          final ox = x(way[i]), oy = y(q);
          on ? p.lineTo(ox, oy) : p.moveTo(ox, oy);
          on = true;
          if (way[i] > m1) break;
        }
        c.drawPath(
            p,
            Paint()
              ..color = loopColor(pal.dark, k, loops.length, hr: hr).withOpacity(hot.contains(k) ? 1 : .28)
              ..style = PaintingStyle.stroke
              ..strokeWidth = now < 0 ? 2 : k == now ? 2.2 : 1.5
              ..strokeJoin = StrokeJoin.round);
      }
      c.restore();
    }

    final both = curves.hasHr && curves.hasPace;
    final (hrBox, paceBox) = curves.fields(size, scales);
    if (curves.hasHr) {
      final (lo, hi) = curves.hrFit;
      double y(double v) => curves.yHr(hrBox, v);
      c.save();
      c.clipRect(hrBox);
      for (var k = 0; k < zones.bands.length; k++) {
        final z = zones.bands[k];
        c.drawRect(
            Rect.fromLTRB(hrBox.left, y(math.min(z.high.toDouble(), 250)), hrBox.right, y(z.low.toDouble())),
            Paint()..color = zoneColorOf(pal.zones, k, zones.bands.length));
      }
      c.restore();
      lines(hrBox, curves.hr, y, hr: true);
      final step = hrBox.height / (hi - lo) * 10 < 13 ? 20.0 : 10.0;
      if (!scales.$1) c.drawRect(Rect.fromLTRB(1, hrBox.top, l - 2, hrBox.bottom), Paint()..color = pal.hr.withOpacity(.45));
      for (var v = (lo / step).ceil() * step; scales.$1 && v < hi; v += step) {
        if (y(v) > hrBox.top + 5 && y(v) < hrBox.bottom - 5) {
          text('${v.round()}', Offset(hrBox.left - 3, y(v)), pal.hr, 9.5, ax: 1);
        }
      }
      icon(Icons.favorite, Offset(hrBox.left + 11, hrBox.top + 11), pal.hr);
    }
    if (curves.hasPace) {
      final (lo, hi) = curves.paceFit;
      double y(double v) => curves.yPace(paceBox, v);
      lines(paceBox, curves.pace, y, hr: false);
      var step = speed ? 1.0 : .5;
      for (final k in speed ? const [2.0, 5.0, 10.0, 20.0] : const [1.0, 2.0, 5.0]) {
        if (paceBox.height / (hi - lo) * step < 13) step = k;
      }
      if (!scales.$2) {
        c.drawRect(Rect.fromLTRB(paceBox.right + 2, paceBox.top, size.width - 1, paceBox.bottom), Paint()..color = pal.pace.withOpacity(.45));
      }
      for (var v = (lo / step).ceil() * step; scales.$2 && v < hi; v += step) {
        if (y(v) > paceBox.top + 5 && y(v) < paceBox.bottom - 5) {
          text(speed ? '${v.round()}' : fmtPace(v), Offset(paceBox.right + 3, y(v)), pal.pace, 9.5, ax: 0);
        }
      }
      icon(Icons.timer_outlined, Offset(paceBox.left + 11, paceBox.top + 11), pal.pace);
    }
    if (both) c.drawRect(Rect.fromLTRB(0, hrBox.bottom, size.width, paceBox.top), Paint()..color = pal.gap);
  }

  @override
  bool shouldRepaint(_LoopsPainter o) =>
      o.view != view || o.now != now || o.scales != scales || o.moving != moving || o.s != s || o.group != group || o._bands != _bands || o.pal != pal || o.hot.join(' ') != hot.join(' ') || o.speed != speed || o.lang != lang;
}
