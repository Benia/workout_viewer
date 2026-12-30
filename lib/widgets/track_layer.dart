import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

/// A short stretch of the track of one colour, laid out once in px of [TrackPiece.zoom] from a
/// fixed origin: the map moves and zooms it, nothing is worked out again in every frame.
class TrackPiece {
  static const zoom = 17.0;
  final List<Offset> pts;
  final List<double> t; // time of each point
  final Color color;
  late final Path path = pathOf(pts);
  late final Rect bounds = () {
    var r = Rect.fromPoints(pts.first, pts.first);
    for (final p in pts) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    return r;
  }();
  TrackPiece(this.pts, this.t, this.color);

  static Path pathOf(List<Offset> pts) => Path()..addPolygon(pts, false);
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

  Path? _part;
  int _partKey = 0;

  /// The pieces in [seen] as one line: where two of them meet nothing is painted twice, which
  /// would show in a see-through colour. Kept while the same pieces are seen.
  Path inView(Rect seen) {
    var key = 7;
    for (var n = 0; n < pieces.length; n++) {
      if (pieces[n].bounds.overlaps(seen)) key = Object.hash(key, n);
    }
    if (_part != null && key == _partKey) return _part!;
    final path = Path();
    var line = <Offset>[];
    void close() {
      if (line.length > 1) path.addPolygon(line, false);
      line = [];
    }

    for (final p in pieces) {
      if (!p.bounds.overlaps(seen)) {
        close();
      } else {
        line.addAll(line.isEmpty ? p.pts : p.pts.skip(1));
      }
    }
    close();
    _partKey = key;
    return _part = path;
  }

  void add(List<LatLng> pts, List<double> t, Color c) {
    for (var a = 0; a < pts.length - 1; a += _most) {
      final b = math.min(a + _most, pts.length - 1);
      pieces.add(TrackPiece([for (var k = a; k <= b; k++) place(pts[k])], t.sublist(a, b + 1), c));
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
    if (w.thin case final t?) c.drawPath(shape.inView(seen), line(t.$1, t.$2));
    if (w.base) {
      for (final p in shape.pieces) {
        if (p.bounds.overlaps(seen)) c.drawPath(p.path, line(p.color, w.width));
      }
    }
    for (final s in w.stretches) {
      final parts = <(Path, Color)>[];
      for (final p in shape.pieces) {
        if (p.t.last <= s.t0) continue;
        if (p.t.first >= s.t1) break;
        if (!p.bounds.overlaps(seen)) continue;
        if (p.t.first >= s.t0 && p.t.last <= s.t1) {
          parts.add((p.path, p.color));
          continue;
        }
        final pts = <Offset>[
          if (p.t.first < s.t0 && s.p0 != null) shape.place(s.p0!),
          for (var n = 0; n < p.pts.length; n++)
            if (p.t[n] >= s.t0 && p.t[n] <= s.t1) p.pts[n],
          if (p.t.last > s.t1 && s.p1 != null) shape.place(s.p1!),
        ];
        if (pts.length >= 2) parts.add((TrackPiece.pathOf(pts), p.color));
      }
      final under = line(w.contourColor, w.contour);
      for (final (path, _) in parts) {
        c.drawPath(path, under);
      }
      for (final (path, col) in parts) {
        c.drawPath(path, line(col, w.width));
      }
    }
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
