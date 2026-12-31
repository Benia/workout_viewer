import 'dart:math' as math;

import 'package:flutter/material.dart';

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

/// Stands in place of the data row: number and time of every loop; of one left early or joined on
/// the way its length. A tap on a loop: it alone stays bright ([hot]).
class LoopsBar extends StatelessWidget {
  final Loops loops;
  final Palette pal;
  final Set<int> hot; // empty: all are bright
  final ValueChanged<int> onTap;
  final bool land; // one row
  const LoopsBar({super.key, required this.loops, required this.pal, this.hot = const {}, required this.onTap, this.land = false});

  @override
  Widget build(BuildContext context) =>
      Still((loops, pal, hot.join(' '), land, Lang.code.value, MediaQuery.textScalerOf(context)), () => _bar());

  Widget _bar() {
    final all = loops.all, n = all.length;
    Widget cell(int k) {
      final l = all[k];
      final what = l.whole
          ? fmtHms(l.seconds)
          : '${Lang.num(((l.to - l.from) / 1000).toStringAsFixed(1))} ${tr('км', 'km')}';
      final parts = [
        Container(
          width: 26,
          height: 16,
          alignment: Alignment.center,
          // half in the colour of its heart rate, half in that of its pace
          decoration: BoxDecoration(
              gradient: LinearGradient(colors: [
                for (final hr in [true, true, false, false]) loopColor(pal.dark, k, n, hr: hr)
              ], stops: const [0, .5, .5, 1]),
              borderRadius: BorderRadius.circular(4)),
          child: Text('${k + 1}',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1,
                  fontWeight: FontWeight.w800,
                  color: pal.dark ? Colors.black87 : Colors.white)),
        ),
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
          child: Opacity(
            opacity: hot.isEmpty || hot.contains(k) ? 1 : .4,
            child: land
                ? Row(mainAxisAlignment: MainAxisAlignment.center, children: parts)
                : Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: parts),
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
class LoopsChart extends StatelessWidget {
  final ProcessedSeries series;
  final Loops loops;
  final HrZones zones;
  final Palette pal;
  final int? last; // of the bright ones the one that was tapped last
  final Set<int> hot; // empty: all are bright
  final double? cursorT;

  /// A finger on the chart: that moment of the bright loop, else of the one the cursor is in.
  final ValueChanged<double> onSeek;
  const LoopsChart(
      {super.key,
      required this.series,
      required this.loops,
      this.last,
      required this.zones,
      required this.pal,
      this.hot = const {},
      this.cursorT,
      required this.onSeek});

  static const left = 24.0, right = 33.0; // "12:00" has to go in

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
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (_, box) {
      final w = box.maxWidth - left - right;
      final at = loopAt(loops, cursorT);
      void seek(Offset p) {
        final k = hot.isNotEmpty
            ? (last ?? hot.first)
            : at >= 0
                ? at
                : loops.all.indexWhere((l) => l.whole);
        final q = loops.all[k];
        onSeek(timeOf(series, q, (p.dx - left) / w * loops.length));
      }

      double? x;
      if (at >= 0) x = left + metres(series, loops.all[at], cursorT!) / loops.length * w;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => seek(d.localPosition),
        onHorizontalDragUpdate: (d) => seek(d.localPosition),
        child: Stack(fit: StackFit.expand, children: [
          RepaintBoundary(
              child: CustomPaint(
                  painter: _LoopsPainter(series, loops, zones, pal, hot, speedMode, Lang.code.value))),
          CustomPaint(painter: _LinePainter(x, pal.cursor.withOpacity(.4))),
        ]),
      );
    });
  }
}

class _LinePainter extends CustomPainter {
  final double? x;
  final Color color;
  _LinePainter(this.x, this.color);

  @override
  void paint(Canvas c, Size size) {
    if (x == null) return;
    c.drawLine(
        Offset(x!, 0),
        Offset(x!, size.height - 1),
        Paint()
          ..color = color
          ..strokeWidth = 1.2);
  }

  @override
  bool shouldRepaint(_LinePainter o) => o.x != x || o.color != color;
}

class _LoopsPainter extends CustomPainter {
  final ProcessedSeries s;
  final Loops group;
  final HrZones zones;
  final Palette pal;
  final Set<int> hot; // empty: all are bright
  final bool speed;
  final String lang;

  /// The zones are made anew at every build: told apart by their bounds.
  late final String _bands = [for (final z in zones.bands) '${z.low}-${z.high}'].join(',');
  _LoopsPainter(this.s, this.group, this.zones, this.pal, this.hot, this.speed, this.lang);

  // painted once, then the ready picture lies under the cursor
  @override
  void paint(Canvas c, Size size) => ready(c, Offset.zero & size, ('loops', s, group, _bands, pal, hot.join(' '), speed, lang),
      (c) => _draw(c, size),
      pad: 0);

  void _draw(Canvas c, Size size) {
    const l = LoopsChart.left, r = LoopsChart.right, band = chartBottomBand;
    final loops = group.all, len = group.length;
    c.drawRect(Offset.zero & size, Paint()..color = pal.gap);
    c.drawRect(Rect.fromLTRB(0, 0, size.width, size.height - band), Paint()..color = pal.bg);
    paintVol(c, Rect.fromLTRB(0, size.height - band + 2, size.width, size.height), VolDeco.panel(pal.dark));
    final all = Rect.fromLTRB(l, 0, size.width - r, size.height - band);
    double x(double m) => all.left + m / len * all.width;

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

    // the points of a loop: metres and values
    final spans = [
      for (final q in loops) (math.min(s.lowerBound(q.t0), s.length - 1), math.min(s.lowerBound(q.t1), s.length - 1))
    ];
    final hr = <int, double>{}, pace = <int, double>{};
    for (final (a, b) in spans) {
      for (var i = a; i <= b; i++) {
        var sum = 0.0;
        var n = 0;
        for (var k = math.max(0, i - 3); k <= i + 3 && k < s.hr.length; k++) {
          if (s.hr[k].isFinite) {
            sum += s.hr[k];
            n++;
          }
        }
        if (n > 0) hr[i] = sum / n;
        final p = s.paceMin[i];
        if (p.isFinite && p > 0) pace[i] = speed ? 60 / p : p;
      }
    }

    // the scale takes what the loops hold, a share of the readings at each end aside
    (double, double) fit(Iterable<double> v, double a, double b, double room, double least) {
      final o = v.toList()..sort();
      var lo = o[((o.length - 1) * a).round()] - room, hi = o[((o.length - 1) * b).round()] + room;
      if (hi - lo < least) {
        final m = (lo + hi) / 2;
        lo = m - least / 2;
        hi = m + least / 2;
      }
      return (lo, hi);
    }

    // round steps of the way: about six figures, twice to five times as many thin lines
    final (mark, thin) = switch (len) {
      <= 260 => (50.0, 10.0),
      <= 700 => (100.0, 50.0),
      <= 1500 => (200.0, 50.0),
      <= 3500 => (500.0, 100.0),
      <= 7000 => (1000.0, 200.0),
      _ => (2000.0, 500.0),
    };

    void lines(Rect box, Map<int, double> v, double Function(double) y, {required bool hr}) {
      for (var k = 0; k * thin <= len; k++) {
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
      // the bright one over the others
      for (final k in [
        for (var i = 0; i < loops.length; i++)
          if (!hot.contains(i)) i,
        ...hot
      ]) {
        final (a, b) = spans[k];
        final p = Path();
        var on = false;
        for (var i = a; i <= b; i++) {
          final q = v[i];
          if (q == null) continue;
          final ox = x(LoopsChart.metres(s, loops[k], s.t[i].clamp(loops[k].t0, loops[k].t1).toDouble())), oy = y(q);
          on ? p.lineTo(ox, oy) : p.moveTo(ox, oy);
          on = true;
        }
        c.drawPath(
            p,
            Paint()
              ..color = loopColor(pal.dark, k, loops.length, hr: hr).withOpacity(hot.isEmpty || hot.contains(k) ? 1 : .28)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..strokeJoin = StrokeJoin.round);
      }
      c.restore();
    }

    final both = hr.isNotEmpty && pace.isNotEmpty;
    final hrBox = both ? Rect.fromLTRB(all.left, all.top, all.right, all.center.dy - 2) : all;
    final paceBox = both ? Rect.fromLTRB(all.left, all.center.dy + 2, all.right, all.bottom) : all;
    if (hr.isNotEmpty) {
      final (lo, hi) = fit(hr.values, 0, 1, 3, 20);
      double y(double v) => hrBox.bottom - (v - lo) / (hi - lo) * hrBox.height;
      c.save();
      c.clipRect(hrBox);
      for (var k = 0; k < zones.bands.length; k++) {
        final z = zones.bands[k];
        c.drawRect(
            Rect.fromLTRB(hrBox.left, y(math.min(z.high.toDouble(), 250)), hrBox.right, y(z.low.toDouble())),
            Paint()..color = zoneColorOf(pal.zones, k, zones.bands.length));
      }
      c.restore();
      lines(hrBox, hr, y, hr: true);
      final step = hrBox.height / (hi - lo) * 10 < 13 ? 20.0 : 10.0;
      for (var v = (lo / step).ceil() * step; v < hi; v += step) {
        if (y(v) > hrBox.top + 5 && y(v) < hrBox.bottom - 5) {
          text('${v.round()}', Offset(hrBox.left - 3, y(v)), pal.hr, 9.5, ax: 1);
        }
      }
      icon(Icons.favorite, Offset(hrBox.left + 11, hrBox.top + 11), pal.hr);
    }
    if (pace.isNotEmpty) {
      final (lo, hi) = speed ? fit(pace.values, .03, .995, 1, 5) : fit(pace.values, .005, .97, .15, 1);
      double y(double v) {
        final u = (v.clamp(lo - (hi - lo), hi + (hi - lo)) - lo) / (hi - lo);
        return speed ? paceBox.bottom - u * paceBox.height : paceBox.top + u * paceBox.height;
      }

      lines(paceBox, pace, y, hr: false);
      var step = speed ? 1.0 : .5;
      for (final k in speed ? const [2.0, 5.0, 10.0, 20.0] : const [1.0, 2.0, 5.0]) {
        if (paceBox.height / (hi - lo) * step < 13) step = k;
      }
      for (var v = (lo / step).ceil() * step; v < hi; v += step) {
        if (y(v) > paceBox.top + 5 && y(v) < paceBox.bottom - 5) {
          text(speed ? '${v.round()}' : fmtPace(v), Offset(paceBox.right + 3, y(v)), pal.pace, 9.5, ax: 0);
        }
      }
      icon(Icons.timer_outlined, Offset(paceBox.left + 11, paceBox.top + 11), pal.pace);
    }
    if (both) c.drawRect(Rect.fromLTRB(0, hrBox.bottom, size.width, paceBox.top), Paint()..color = pal.gap);

    final low = size.height - band / 2 + 1;
    for (var k = 0; k * mark < len - 30; k++) {
      final m = k * mark / 1000;
      final t = k == 0 ? '0' : Lang.num(mark >= 1000 ? '${m.round()}' : m.toStringAsFixed(mark < 100 ? 2 : 1));
      if (x(k * mark) < size.width - r - 6) text(t, Offset(x(k * mark), low), pal.distAxis, 10);
    }
    text(tr('км', 'km'), Offset(size.width - r + 6, low), pal.distAxis, 10, ax: 0);
  }

  @override
  bool shouldRepaint(_LoopsPainter o) =>
      o.s != s || o.group != group || o._bands != _bands || o.pal != pal || o.hot.join(' ') != hot.join(' ') || o.speed != speed || o.lang != lang;
}
