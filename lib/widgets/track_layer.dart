import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../map/ribbon.dart';

/// A short stretch of the track of one colour, laid out once in px of [TrackPiece.zoom] from a
/// fixed origin: the map moves and zooms it, nothing is worked out again in every frame.
class TrackPiece {
  static const zoom = 17.0;
  final List<Offset> pts;
  final List<double> t; // time of each point
  final Color color;
  final _thin = <int, List<Offset>>{};

  /// The points that matter at a map zoom (whole number): what lies within a third of a pixel of
  /// the line is left out, the ends always stay.
  List<Offset> at(int z) => _thin[z] ??= _simple(pts, .3 / math.pow(2, z - zoom));

  static List<Offset> _simple(List<Offset> p, double tol) {
    if (p.length < 3) return p;
    final keep = List.filled(p.length, false)
      ..[0] = true
      ..[p.length - 1] = true;
    void split(int a, int b) {
      var far = tol * tol;
      var at = -1;
      final d = p[b] - p[a], len = d.distanceSquared;
      for (var i = a + 1; i < b; i++) {
        final v = p[i] - p[a];
        final u = len == 0 ? 0.0 : ((v.dx * d.dx + v.dy * d.dy) / len).clamp(0.0, 1.0);
        final e = (v - d * u).distanceSquared;
        if (e > far) {
          far = e;
          at = i;
        }
      }
      if (at < 0) return;
      keep[at] = true;
      split(a, at);
      split(at, b);
    }

    split(0, p.length - 1);
    return [
      for (var i = 0; i < p.length; i++)
        if (keep[i]) p[i]
    ];
  }

  late final Rect bounds = () {
    var r = Rect.fromPoints(pts.first, pts.first);
    for (final p in pts) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    return r;
  }();
  TrackPiece(this.pts, this.t, this.color);

}

/// The whole track cut into [pieces].
class TrackShape {
  static const _most = 48; // points in a piece: what is off the map is skipped piece by piece
  final Offset origin;
  final List<TrackPiece> pieces = [];
  TrackShape(LatLng at) : origin = _world(at);

  static Offset _world(LatLng p) {
    final q = const Epsg3857().latLngToPoint(p, TrackPiece.zoom);
    return Offset(q.x.toDouble(), q.y.toDouble());
  }

  Offset place(LatLng p) => _world(p) - origin;

  void add(List<LatLng> pts, List<double> t, Color c) {
    for (var a = 0; a < pts.length - 1; a += _most) {
      final b = math.min(a + _most, pts.length - 1);
      pieces.add(TrackPiece([for (var k = a; k <= b; k++) place(pts[k])], t.sublist(a, b + 1), c));
    }
  }

  final _lines = <int, (int, List<(List<Offset>, Color)>)>{};

  /// Pieces of the track in [seen], from [from] to [to], joined into lines of one colour. Kept,
  /// one set for every [slot], while the same pieces are seen at the same whole zoom [z].
  List<(List<Offset>, Color)> lines(int slot, Rect seen, int z, int from, int to) {
    var key = Object.hash(z, from, to);
    for (var n = from; n < to; n++) {
      if (pieces[n].bounds.overlaps(seen)) key = Object.hash(key, n);
    }
    final hit = _lines[slot];
    if (hit != null && hit.$1 == key) return hit.$2;
    final out = <(List<Offset>, Color)>[];
    var line = <Offset>[];
    Color? col;
    void close() {
      if (line.length > 1) out.add((line, col!));
      line = [];
    }

    for (var n = from; n < to; n++) {
      final p = pieces[n];
      if (!p.bounds.overlaps(seen)) {
        close();
        continue;
      }
      final pts = p.at(z);
      if (line.isNotEmpty && col == p.color && line.last == pts.first) {
        line.addAll(pts.skip(1));
      } else {
        close();
        col = p.color;
        line.addAll(pts);
      }
    }
    close();
    _lines[slot] = (key, out);
    return out;
  }

  (Object, Path)? _whole;

  /// The same lines in one shape, so that a see-through line is not darker where the way goes twice.
  Path whole(List<(List<Offset>, Color)> lines) {
    final hit = _whole;
    if (hit != null && identical(hit.$1, lines)) return hit.$2;
    final p = Path();
    for (final (pts, _) in lines) {
      p.addPolygon(pts, false);
    }
    _whole = (lines, p);
    return p;
  }

  /// The coloured track ready to be drawn, for its [lines] and the width of this zoom.
  (Object, double, List<ui.Vertices>)? _base;
  List<ui.Vertices> base(List<(List<Offset>, Color)> lines, double width, double px) {
    final hit = _base;
    // while the zoom glides the ready one goes along: a twentieth of the width is not seen
    if (hit != null && identical(hit.$1, lines) && (hit.$2 / width - 1).abs() < .05) return hit.$3;
    for (final v in hit?.$3 ?? const <ui.Vertices>[]) {
      v.dispose();
    }
    final r = Ribbon();
    addLines(r, lines, width, null, px);
    return (_base = (lines, width, r.take())).$3;
  }

  static void addLines(Ribbon r, List<(List<Offset>, Color)> lines, double width, Color? one, double px) {
    double? way; // the direction the line before came in with, when this one goes on from it
    for (final (n, (pts, col)) in lines.indexed) {
      final on = n + 1 < lines.length && lines[n + 1].$1.first == pts.last;
      final a = r.add(pts, width, one ?? col, from: way, end: !on, px: px);
      way = on ? a : null;
    }
  }
}

/// A stretch to show: its times and its very ends (between two points of the track).
typedef Stretch = ({double t0, double t1, LatLng? p0, LatLng? p1});

/// The track in its colours ([base] true) or as one thin line ([thin]), and the chosen stretches
/// over it, with a contour.
class TrackLayer extends StatelessWidget {
  final TrackShape shape;
  final bool base;
  final (Color, double)? thin; // colour and width
  final List<Stretch> stretches;
  final double width, contour; // of the line; of the contour under it, whole
  final Color contourColor;
  const TrackLayer(
      {super.key,
      required this.shape,
      this.base = false,
      this.thin,
      required this.stretches,
      required this.width,
      required this.contour,
      required this.contourColor});

  @override
  Widget build(BuildContext context) => MobileLayerTransformer(
      child: CustomPaint(size: Size.infinite, painter: _TrackPainter(this, MapCamera.of(context)), willChange: true));
}

class _TrackPainter extends CustomPainter {
  final TrackLayer w;
  final MapCamera cam;
  _TrackPainter(this.w, this.cam);

  @override
  void paint(Canvas c, Size size) {
    final shape = w.shape;
    final k = math.pow(2, cam.zoom - TrackPiece.zoom).toDouble();
    final mid = cam.project(cam.center);
    final at = shape.origin * k - Offset(mid.x - cam.size.x / 2, mid.y - cam.size.y / 2);
    // what is seen, in px of the shape
    final seen = Rect.fromLTRB(-at.dx / k, -at.dy / k, (cam.size.x - at.dx) / k, (cam.size.y - at.dy) / k)
        .inflate((w.contour + 2) / k);
    Paint line(Color col, double width) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = width / k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    c.save();
    c.translate(at.dx, at.dy);
    c.scale(k);
    final z = cam.zoom.ceil(), all = shape.pieces.length;
    if (w.thin case final t?) c.drawPath(shape.whole(shape.lines(-1, seen, z, 0, all)), line(t.$1, t.$2));
    if (w.base) Ribbon.draw(c, shape.base(shape.lines(-2, seen, z, 0, all), w.width / k, k));
    final ribbon = Ribbon();
    for (final (slot, s) in w.stretches.indexed) {
      // the pieces that lie in the stretch whole; one more on each side is cut
      var a = 0;
      while (a < all && shape.pieces[a].t.last <= s.t0) {
        a++;
      }
      var b = a;
      while (b < all && shape.pieces[b].t.first < s.t1) {
        b++;
      }
      if (a == b) continue;
      List<(List<Offset>, Color)> cut(int n) {
        final p = shape.pieces[n];
        final pts = <Offset>[
          if (p.t.first < s.t0 && s.p0 != null) shape.place(s.p0!),
          for (var i = 0; i < p.pts.length; i++)
            if (p.t[i] >= s.t0 && p.t[i] <= s.t1) p.pts[i],
          if (p.t.last > s.t1 && s.p1 != null) shape.place(s.p1!),
        ];
        return [if (pts.length >= 2) (pts, p.color)];
      }

      bool whole(int n) => shape.pieces[n].t.first >= s.t0 && shape.pieces[n].t.last <= s.t1;
      final from = whole(a) ? a : a + 1, to = b - 1 > a && !whole(b - 1) ? b - 1 : b;
      final parts = [
        if (from > a) ...cut(a),
        if (to > from) ...shape.lines(slot, seen, z, from, to),
        if (to < b) ...cut(b - 1),
      ];
      TrackShape.addLines(ribbon, parts, w.contour / k, w.contourColor, k);
      TrackShape.addLines(ribbon, parts, w.width / k, null, k);
    }
    Ribbon.draw(c, ribbon.take());
    c.restore();
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.cam != cam ||
      old.w.shape != w.shape ||
      old.w.base != w.base ||
      old.w.thin != w.thin ||
      old.w.contourColor != w.contourColor ||
      !identical(old.w.stretches, w.stretches);
}
