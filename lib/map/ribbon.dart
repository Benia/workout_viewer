import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// Lines of many colours as one set of triangles: drawn in one go, where a stroke for every colour
/// would be worked out anew in every frame. Round at the turns and at the ends, as the strokes were;
/// what is added later lies over what was added before.
class Ribbon {
  static const _room = 65000; // vertices in one set: the indices have 16 bits
  var _pos = Float32List(8192);
  var _col = Int32List(4096);
  var _idx = Uint16List(12288);
  int _v = 0, _e = 0;
  final _full = <Vertices>[];

  void _grow(int v, int e) {
    if (_v + v > _room) {
      _close();
    }
    if (_v + v > _col.length) {
      final n = math.min(_room + 8, math.max(_col.length * 2, _v + v));
      _pos = Float32List(n * 2)..setRange(0, _v * 2, _pos);
      _col = Int32List(n)..setRange(0, _v, _col);
    }
    if (_e + e > _idx.length) _idx = Uint16List(math.max(_idx.length * 2, _e + e))..setRange(0, _e, _idx);
  }

  void _close() {
    if (_e > 0) {
      _full.add(Vertices.raw(VertexMode.triangles, Float32List.sublistView(_pos, 0, _v * 2),
          colors: Int32List.sublistView(_col, 0, _v), indices: Uint16List.sublistView(_idx, 0, _e)));
    }
    _v = _e = 0;
  }

  int _at(double x, double y, int c) {
    _pos[_v * 2] = x;
    _pos[_v * 2 + 1] = y;
    _col[_v] = c;
    return _v++;
  }

  void _tri(int a, int b, int c) {
    _idx[_e++] = a;
    _idx[_e++] = b;
    _idx[_e++] = c;
  }

  /// A slice of a circle round (x, y) from the angle [a] over [turn].
  void _fan(double x, double y, double r, double a, double turn, int c, double fine) {
    final n = math.max(1, (turn.abs() / fine).ceil());
    _grow(n + 2, n * 3);
    final mid = _at(x, y, c);
    var last = _at(x + math.cos(a) * r, y + math.sin(a) * r, c);
    for (var i = 1; i <= n; i++) {
      final u = a + turn * i / n, p = _at(x + math.cos(u) * r, y + math.sin(u) * r, c);
      _tri(mid, last, p);
      last = p;
    }
  }

  /// The line through [pts], [width] wide. [end]: false, when the next line goes on from its end
  /// and covers it with its own round start. [from]: the direction the line before came in with, no
  /// round start is needed when this one goes straight on. Gives the direction at the end.
  /// [px]: how large one unit is on the screen.
  double? add(List<Offset> pts, double width, Color color, {double? from, bool end = true, double px = 1}) {
    final r = width / 2, c = color.toARGB32();
    final fine = math.pi / math.max(5, (r * px * 2.4).ceil()); // the steps of the round parts
    var i = 0;
    final n = pts.length;
    double? ang; // of the piece before
    double ox = 0, oy = 0; // its side
    var a = 0, b = 0; // the vertices at its end
    while (i + 1 < n) {
      final p = pts[i];
      var k = i + 1;
      // points that lie on one another have no direction
      while (k < n && (pts[k] - p).distanceSquared < 1e-8) {
        k++;
      }
      if (k == n) break;
      final q = pts[k], dx = q.dx - p.dx, dy = q.dy - p.dy, l = math.sqrt(dx * dx + dy * dy);
      final nx = -dy / l * r, ny = dx / l * r, u = math.atan2(dy, dx);
      var turn = 0.0;
      if (ang != null) {
        turn = u - ang;
        if (turn > math.pi) turn -= 2 * math.pi;
        if (turn < -math.pi) turn += 2 * math.pi;
      }
      if (ang != null && turn.abs() < .22 && _v + 2 < _room) {
        // nearly straight on: the corners of both pieces are the same
        final mx = ox + nx, my = oy + ny, s = 2 * r * r / (mx * mx + my * my);
        _pos[a * 2] = p.dx + mx * s;
        _pos[a * 2 + 1] = p.dy + my * s;
        _pos[b * 2] = p.dx - mx * s;
        _pos[b * 2 + 1] = p.dy - my * s;
        _grow(2, 6);
      } else {
        if (ang != null) {
          // the outer side of the turn is round
          _fan(p.dx, p.dy, r, ang + (turn > 0 ? -math.pi / 2 : math.pi / 2), turn, c, fine);
        } else if (from == null || math.cos(u - from) < .985) {
          _fan(p.dx, p.dy, r, u + math.pi / 2, math.pi, c, fine);
        }
        _grow(4, 6);
        a = _at(p.dx + nx, p.dy + ny, c);
        b = _at(p.dx - nx, p.dy - ny, c);
      }
      final a1 = _at(q.dx + nx, q.dy + ny, c), b1 = _at(q.dx - nx, q.dy - ny, c);
      _tri(a, b, a1);
      _tri(b, b1, a1);
      a = a1;
      b = b1;
      ox = nx;
      oy = ny;
      ang = u;
      i = k;
    }
    if (end && ang != null) _fan(pts.last.dx, pts.last.dy, r, ang - math.pi / 2, math.pi, c, fine);
    return ang;
  }

  /// What has been added so far, ready to be drawn; the ribbon is empty again.
  List<Vertices> take() {
    _close();
    final out = [..._full];
    _full.clear();
    return out;
  }

  static final _paint = Paint();
  static void draw(Canvas c, List<Vertices> v) {
    for (final m in v) {
      c.drawVertices(m, BlendMode.dst, _paint);
    }
  }
}
