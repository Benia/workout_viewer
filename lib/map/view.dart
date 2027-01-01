import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'dart:ui' as ui;

import '../widgets/track_layer.dart';
import 'ground.dart';
import 'ribbon.dart';
import 'tiles.dart';

/// The camera: [cx], [cy] in shares of the world, [zoom] as on maps of 256 px tiles.
class MapCam {
  final double cx, cy, zoom, bearing, pitch; // degrees
  final Size size;
  MapCam(this.cx, this.cy, this.zoom, this.size, {this.bearing = 0, this.pitch = 0});

  late final double world = 256 * math.pow(2, zoom).toDouble();
  late final double dist = size.height * 1.5; // of the eye from the middle, px
  late final double _cb = math.cos(bearing * math.pi / 180), _sb = math.sin(bearing * math.pi / 180);
  late final double _cp = math.cos(pitch * math.pi / 180), _sp = math.sin(pitch * math.pi / 180);
  late final double metre = world / (40075016.7 * math.cos(math.atan(_sinh(math.pi * (1 - 2 * cy)))));
  static double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

  /// From a plane in px of this zoom, its zero at ([ox], [oy]), [k] of its units in a px, to the screen.
  Float64List ground(double ox, double oy, double k) {
    // x' = a x + b y + tx, y' likewise; then the tilt and the perspective
    final dx = (ox - cx) * world, dy = (oy - cy) * world;
    final a = _cb * k, b = _sb * k, c = -_sb * k, d = _cb * k;
    final tx = dx * _cb + dy * _sb, ty = -dx * _sb + dy * _cb;
    final w = size.width / 2, h = size.height / 2;
    // screen = (w * W + x' D, h * W + y' cp D) / W,  W = D - y' sp
    final m = Float64List(16);
    void col(int i, double x, double y, double one) {
      final ww = dist * one - y * _sp;
      m[i * 4] = w * ww + x * dist;
      m[i * 4 + 1] = h * ww + y * _cp * dist;
      m[i * 4 + 3] = ww;
    }

    col(0, a, c, 0);
    col(1, b, d, 0);
    m[10] = dist;
    col(3, tx, ty, 1);
    for (var i = 0; i < 16; i++) {
      m[i] /= dist;
    }
    return m;
  }

  static double lonOf(double x) => x * 360 - 180;
  static double latOf(double y) => math.atan(_sinh(math.pi * (1 - 2 * y))) * 180 / math.pi;
  static double xOf(double lon) => (lon + 180) / 360;
  static double yOf(double lat) {
    final a = lat * math.pi / 180;
    return (1 - math.log(math.tan(a) + 1 / math.cos(a)) / math.pi) / 2;
  }

  /// The ground under a place of the screen, in shares of the world.
  (double, double) under(Offset p) {
    // near the horizon the ground runs away: no farther than the upper tenth of the screen
    final sx = p.dx - size.width / 2, sy = math.max(p.dy, size.height * .1) - size.height / 2;
    final y = sy * dist / (_cp * dist + sy * _sp), x = sx * (dist - y * _sp) / dist;
    return (cx + (x * _cb - y * _sb) / world, cy + (x * _sb + y * _cb) / world);
  }

  MapCam to({double? cx, double? cy, double? zoom, double? bearing, double? pitch, Size? size}) =>
      MapCam(cx ?? this.cx, cy ?? this.cy, zoom ?? this.zoom, size ?? this.size, bearing: bearing ?? this.bearing, pitch: pitch ?? this.pitch);

  /// A course over the ground as it is seen on the screen, 0–360 degrees from the upper edge.
  double course(double deg) {
    final a = (deg - bearing) * math.pi / 180;
    return (math.atan2(math.sin(a), math.cos(a) * _cp) * 180 / math.pi + 360) % 360;
  }

  /// A place at a height in metres on the screen and how near it is (1 in the middle); null: behind the eye.
  (Offset, double)? point(double x, double y, [double h = 0]) {
    final dx = (x - cx) * world, dy = (y - cy) * world, z = h * metre;
    final px = dx * _cb + dy * _sb, py = -dx * _sb + dy * _cb;
    final w = dist - py * _sp - z * _cp;
    if (w < dist * .05) return null;
    final k = dist / w;
    return (Offset(size.width / 2 + px * k, size.height / 2 + (py * _cp - z * _sp) * k), k);
  }
}

/// The track on the tilted map.
class MapTrack {
  final TrackShape shape;
  final double x, y; // the origin of [shape], shares of the world
  final (Color, double)? thin; // the whole track in one colour; null: in its own ones, [width] wide
  final List<Stretch> stretches;
  final double width, rim;
  final Color rimColor;
  const MapTrack(this.shape, this.x, this.y, this.thin, this.stretches, this.width, this.rim, this.rimColor);
}

/// The map: the ground (ready pictures), in 3D the houses and the track, the names over them.
class MapPainter extends CustomPainter {
  final MapCam Function() camera;
  final MapPictures pictures;
  final MapInk ink;
  final bool d3;
  final MapTrack? Function()? track;

  /// Places the map will show next (shares of the world) and the zoom there, the nearest first.
  final List<(double, double, double)> Function()? ahead;
  MapPainter(this.camera, this.pictures, this.ink, {this.d3 = false, this.track, this.ahead, Listenable? moved})
      : super(repaint: Listenable.merge([pictures, moved]));

  late MapCam cam;
  static (double, double, double, double, double)? _at; // the camera of the frame before
  static Duration _when = Duration.zero;

  /// How fast the picture goes, px in a ms.
  double _speed((double, double, double, double, double) at) {
    final was = _at, now = SchedulerBinding.instance.currentSystemFrameTimeStamp, ms = (now - _when).inMicroseconds / 1000;
    _when = now;
    if (was == null || ms <= 0 || ms > 200) return 0;
    final dx = at.$1 - was.$1, dy = at.$2 - was.$2, far = cam.size.longestSide / 2;
    return (math.sqrt(dx * dx + dy * dy) * cam.world + (at.$3 - was.$3).abs() * far * math.ln2) / ms;
  }

  @override
  void paint(Canvas c, Size size) {
    cam = camera();
    if (cam.size.isEmpty) return;
    c.save();
    c.clipRect(Offset.zero & size);
    c.drawRect(Offset.zero & size, Paint()..color = ink(MapInk.land));
    final p = Paint()..filterQuality = FilterQuality.medium;
    // in 3D the lines have one width over the whole picture, as wide as the streets are
    final Look look = (ink.dark, !d3, d3 ? _style(cam.zoom) : 0);
    Look of(TileId id) => d3 && id.$1 < 15 ? (ink.dark, true, look.$3) : look;
    final at = (cam.cx, cam.cy, cam.zoom, cam.bearing, cam.pitch);
    _new = at == _at ? 1000 : 3;
    final fast = at != _at && _speed(at) > .1;
    pictures.begin(at != _at, fast: fast);
    _at = at;
    final tiles = _ground(of, fast);
    // the middle of the screen is drawn first
    tiles.sort((a, b) => _away(a).compareTo(_away(b)));
    for (final id in tiles) {
      final l = of(id);
      final img = pictures.find(id, l) ?? pictures.some(id, l);
      if (img != null) {
        _lay(c, id, img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), p);
      } else {
        _standIn(c, id, l, p);
      }
    }
    final data = _data(tiles);
    if (d3) {
      _houses(c, data);
      if (track?.call() case final t?) _track(c, t);
    }
    _labels(c, size, data);
    c.restore();
    if (_new < 0) pictures.again();
    if (pictures.still) {
      if (ahead?.call() case final a? when a.isNotEmpty) pictures.soon(_next(a, tiles), of);
    }
  }

  /// The tiles of the places [a] that are not on the screen now, as many as can be kept: near ones of
  /// their own size, far ones larger, to stand in.
  Iterable<TileId> _next(List<(double, double, double)> a, List<TileId> now) {
    final out = <TileId>{}, room = pictures.most - now.length - 4, size = d3 ? Size.square(cam.size.longestSide * 1.1) : cam.size;
    final most = d3 ? (cam.zoom - .322).ceil().clamp(0, 19) : _level;
    bool take((double, double, double) p, int up) {
      final (x, y, zoom) = p;
      // zooming in goes slowly: the larger sizes are not needed while the chart moves
      final z = math.max(0, math.min(_levelOf(zoom), most) - up), n = 1 << z, world = 256 * math.pow(2, zoom);
      final w = size.width / world / 2, h = size.height / world / 2;
      for (var j = ((y - h) * n).floor(); j <= ((y + h) * n).floor(); j++) {
        for (var i = ((x - w) * n).floor(); i <= ((x + w) * n).floor(); i++) {
          if (out.length >= room) return false;
          final id = (z, i, j);
          if (!now.contains(id)) out.add(id);
        }
      }
      return true;
    }

    const near = 4;
    a.take(near).every((p) => take(p, 0)) && a.every((p) => take(p, 1)) && a.skip(near).every((p) => take(p, 0));
    return out;
  }

  /// Every tile of the size [z] on the screen has its picture.
  bool _all(int z, Look Function(TileId id) of) {
    final n = 1 << z, w = cam.size.width / cam.world / 2, h = cam.size.height / cam.world / 2;
    for (var j = ((cam.cy - h) * n).floor(); j <= ((cam.cy + h) * n).floor(); j++) {
      for (var i = ((cam.cx - w) * n).floor(); i <= ((cam.cx + w) * n).floor(); i++) {
        if (!pictures.has((z, i, j), of((z, i, j)))) return false;
      }
    }
    return true;
  }

  static int _levelOf(double zoom) => (zoom - .251).ceil().clamp(0, 19);

  /// The size of the tiles of the flat map. While the map moves and its zoom breathes, the pictures it
  /// has go on a little larger or smaller; once it stands, they are of the right size again.
  static int _level = 0;

  /// Names that may be laid out in this frame: it takes long, in a moving map a few at a time.
  static int _new = 0;

  static int _last = 17;
  static int _style(double z) {
    // a little late both ways: no changing to and fro at the border
    if (z > 15.7) _last = 17;
    if (z < 15.5 && z > 14.7 || _last == 17 && z < 15.5) _last = 16;
    if (z < 14.5) _last = 15;
    return _last;
  }

  double _away(TileId id) {
    final n = (1 << id.$1).toDouble(), dx = (id.$2 + .5) / n - cam.cx, dy = (id.$3 + .5) / n - cam.cy;
    return dx * dx + dy * dy;
  }

  void _lay(Canvas c, TileId id, ui.Image img, Rect src, Paint p) {
    final n = (1 << id.$1).toDouble(), k = cam.world / n / 256;
    c.save();
    c.transform(cam.ground(id.$2 / n, id.$3 / n, k));
    // a hair wider: no seams between the tiles
    c.drawImageRect(img, src, Rect.fromLTWH(0, 0, 256 + .25 / k, 256 + .25 / k), p);
    c.restore();
  }

  /// No picture yet: a piece of a larger one, or the four smaller ones.
  void _standIn(Canvas c, TileId id, Look look, Paint p) {
    final (z, x, y) = id;
    for (var up = 1; up <= 5 && z - up > 0; up++) {
      final img = pictures.some((z - up, x >> up, y >> up), look);
      if (img == null) continue;
      final n = 1 << up, w = img.width / n, h = img.height / n;
      _lay(c, id, img, Rect.fromLTWH((x & (n - 1)) * w, (y & (n - 1)) * h, w, h), p);
      return;
    }
    for (final (i, j) in const [(0, 0), (1, 0), (0, 1), (1, 1)]) {
      final q = (z + 1, x * 2 + i, y * 2 + j), img = pictures.some(q, look);
      if (img != null) _lay(c, q, img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), p);
    }
  }

  /// The tiles to lay: smaller ones near, larger ones far away.
  List<TileId> _ground(Look Function(TileId id) of, bool fast) {
    final out = <TileId>[];
    final top = cam.zoom.ceil().clamp(1, 19), still = pictures.still;
    if (!d3) {
      final over = cam.zoom - _level;
      // the smaller ones stay only while all of them are there: new ones would be many
      if (still || over > (fast ? .9 : .46) || over < -1 || _levelOf(cam.zoom) < _level && !_all(_level, of)) {
        _level = _levelOf(cam.zoom);
      }
    }
    // 3D: in a moving map what is ready is good enough, a little larger or smaller than it should be
    bool finer(int z, int x, int y, double scale) {
      final want = scale > 1.25;
      if (still || scale > (fast ? 2.2 : 1.6) || scale < .85) return want;
      final four = [for (final (i, j) in const [(0, 0), (1, 0), (0, 1), (1, 1)]) (z + 1, x * 2 + i, y * 2 + j)];
      final here = pictures.has((z, x, y), of((z, x, y))), ready = four.every((q) => pictures.has(q, of(q)));
      // neither is there and it goes fast: one large picture is made sooner than four small ones
      return here == ready ? want && (here || !fast) : ready;
    }

    void look(int z, int x, int y) {
      final n = math.pow(2, z).toDouble();
      var near = 0.0, l = 1e9, t = 1e9, r = -1e9, b = -1e9;
      // the tile on the ground turned to the camera; what lies under the eye and behind it is cut off
      final q = <(double, double)>[
        for (final (u, v) in const [(0, 0), (1, 0), (1, 1), (0, 1)])
          () {
            final dx = ((x + u) / n - cam.cx) * cam.world, dy = ((y + v) / n - cam.cy) * cam.world;
            return (dx * cam._cb + dy * cam._sb, -dx * cam._sb + dy * cam._cb);
          }()
      ];
      final low = cam._sp < .01 ? 1e12 : cam.dist * .4 / cam._sp;
      void take(double px, double py) {
        final k = cam.dist / (cam.dist - py * cam._sp), sx = cam.size.width / 2 + px * k, sy = cam.size.height / 2 + py * cam._cp * k;
        near = math.max(near, math.min(k, 1.8)); // nearer than the lower edge of the screen: not seen
        l = math.min(l, sx);
        r = math.max(r, sx);
        t = math.min(t, sy);
        b = math.max(b, sy);
      }

      for (var i = 0; i < 4; i++) {
        final (ax, ay) = q[i];
        final (bx, by) = q[(i + 1) % 4];
        if (ay <= low) take(ax, ay);
        if ((ay <= low) != (by <= low)) take(ax + (bx - ax) * (low - ay) / (by - ay), low);
      }
      if (near == 0 || r < 0 || b < 0 || l > cam.size.width || t > cam.size.height) return;
      final scale = cam.world / n / 256 * near; // how much its picture would be stretched
      if (z < math.min(19, top + 1) && (d3 ? finer(z, x, y, scale) : z < _level)) {
        for (final (i, j) in const [(0, 0), (1, 0), (0, 1), (1, 1)]) {
          look(z + 1, x * 2 + i, y * 2 + j);
        }
      } else {
        out.add((z, x, y));
      }
    }

    final z0 = math.max(0, top - 4), n = math.pow(2, z0), x = (cam.cx * n).floor(), y = (cam.cy * n).floor();
    for (var j = -1; j <= 1; j++) {
      for (var i = -1; i <= 1; i++) {
        look(z0, x + i, y + j);
      }
    }
    return out;
  }

  List<MapTile> _data(List<TileId> tiles) {
    final done = <TileId>{}, out = <MapTile>[];
    for (final id in tiles) {
      final v = MapPictures.source(id);
      if (!done.add(v)) continue;
      if (MapData.it.tile(v) case final t?) out.add(t);
    }
    return out;
  }

  // ---- houses: every wall and roof is put on the screen here, the far ones first ----
  static const _cap = 60000, _steps = 4096;
  static final _pos = Float32List(_cap * 2), _col = Int32List(_cap), _idx = Uint16List(_cap * 3);
  static final _few = Int32List(_steps + 1); // houses at every distance
  static var _far = Float32List(4096), _who = Int32List(4096), _row = Int32List(4096);

  void _houses(Canvas c, List<MapTile> data) {
    if (cam.zoom < 14.2) return;
    final cb = cam._cb, sb = cam._sb, cp = cam._cp, sp = cam._sp, d = cam.dist, w2 = cam.size.width / 2, h2 = cam.size.height / 2;
    final wide = cam.size.width, high = cam.size.height;
    // the houses on the screen and how far they are: (tile, house) in one number
    final n0 = data.length, oxs = Float64List(n0), oys = Float64List(n0), ks = Float64List(n0);
    var many = 0;
    for (var ti = 0; ti < n0; ti++) {
      final t = data[ti];
      if (t.z < MapData.deep) continue;
      final n = math.pow(2, t.z).toDouble(), k = ks[ti] = cam.world / n / 4096;
      final ox = oxs[ti] = (t.x / n - cam.cx) * cam.world, oy = oys[ti] = (t.y / n - cam.cy) * cam.world;
      final hs = t.houses;
      for (var i = 0; i < hs.length; i++) {
        final h = hs[i], dx = ox + h.cx * k, dy = oy + h.cy * k, y = -dx * sb + dy * cb, w = d - y * sp;
        if (w < d * .1) continue;
        final q = d / w;
        if (q < .28) continue;
        final r = (h.r * k + 4) * q, sx = w2 + (dx * cb + dy * sb) * q, sy = h2 + y * cp * q;
        if (sx + r < 0 || sx - r > wide || sy - h.hi * cam.metre * q - r > high || sy + r < 0) continue;
        if (many == _far.length) {
          _far = Float32List(many * 2)..setAll(0, _far);
          _who = Int32List(many * 2)..setAll(0, _who);
          _row = Int32List(many * 2);
        }
        _far[many] = w;
        _who[many++] = ti << 20 | i;
      }
    }
    if (many == 0) return;
    // put in order by counting: w goes from d * .1 to d / .28
    final few = _few..fillRange(0, _steps + 1, 0), far = _far, who = _who, row = _row, per = _steps / (d * 3.6);
    int step(int i) => _steps - 1 - (far[i] * per).toInt().clamp(0, _steps - 1);
    for (var i = 0; i < many; i++) {
      few[step(i) + 1]++;
    }
    for (var i = 0; i < _steps; i++) {
      few[i + 1] += few[i];
    }
    for (var i = 0; i < many; i++) {
      row[few[step(i)]++] = i;
    }
    final eye = d * sp; // the place on the ground under the eye: (0, eye)
    final dark = ink.dark;
    final roof = dark ? const Color(0xFF7B7874) : const Color(0xFFDDD2C6);
    final lit = dark ? const Color(0xFF6B6865) : const Color(0xFFBBB1A5), dim = dark ? const Color(0xFF4E4C49) : const Color(0xFF8C847B);
    final shades = Int32List.fromList([for (var i = 0; i <= 16; i++) Color.lerp(dim, lit, i / 16)!.toARGB32()]);
    final low = Int32List.fromList([for (var i = 0; i <= 16; i++) Color.lerp(Color.lerp(dim, lit, i / 16)!, const Color(0xFF000000), .12)!.toARGB32()]);
    final top = roof.toARGB32();
    final pos = _pos, col = _col, idx = _idx;
    var v = 0, e = 0;
    void flush() {
      if (e == 0) return;
      c.drawVertices(
          ui.Vertices.raw(VertexMode.triangles, Float32List.sublistView(pos, 0, v * 2),
              colors: Int32List.sublistView(col, 0, v), indices: Uint16List.sublistView(idx, 0, e)),
          BlendMode.dst,
          Paint());
      v = e = 0;
    }

    for (var g = 0; g < many; g++) {
      final id = who[row[g]], ti = id >> 20, h = data[ti].houses[id & 0xFFFFF], ox = oxs[ti], oy = oys[ti], k = ks[ti];
      final m = h.ring.length ~/ 4, rn = h.roof.length ~/ 2;
      if (m * 4 + rn > _cap || m * 6 + h.tri.length > _cap * 3) continue;
      if (v + m * 4 + rn > _cap || e + m * 6 + h.tri.length > _cap * 3) flush();
      final z0 = h.lo * cam.metre, z1 = h.hi * cam.metre;
      for (var i = 0; i < m; i++) {
        final ax = ox + h.ring[i * 4] * k, ay = oy + h.ring[i * 4 + 1] * k, bx = ox + h.ring[i * 4 + 2] * k, by = oy + h.ring[i * 4 + 3] * k;
        final x0 = ax * cb + ay * sb, y0 = -ax * sb + ay * cb, x1 = bx * cb + by * sb, y1 = -bx * sb + by * cb;
        // the back of the house is not seen
        if ((x1 - x0) * (eye - y0) + (y1 - y0) * x0 >= 0) continue;
        final wa = d - y0 * sp - z0 * cp, wb = d - y1 * sp - z0 * cp, wA = d - y0 * sp - z1 * cp, wB = d - y1 * sp - z1 * cp;
        if (wa < 20 || wb < 20 || wA < 20 || wB < 20) continue;
        final pax = x0 / wa, pay = (y0 * cp - z0 * sp) / wa, pbx = x1 / wb, pby = (y1 * cp - z0 * sp) / wb;
        final pBx = x1 / wB, pBy = (y1 * cp - z1 * sp) / wB, pAx = x0 / wA, pAy = (y0 * cp - z1 * sp) / wA;
        /*OLD*/
        final lx = x1 - x0, ly = y1 - y0, l = math.sqrt(lx * lx + ly * ly);
        final shade = ((.5 - .5 * (ly / l)) * 16).round().clamp(0, 16);
        pos
          ..[v * 2] = w2 + pax * d
          ..[v * 2 + 1] = h2 + pay * d
          ..[v * 2 + 2] = w2 + pbx * d
          ..[v * 2 + 3] = h2 + pby * d
          ..[v * 2 + 4] = w2 + pBx * d
          ..[v * 2 + 5] = h2 + pBy * d
          ..[v * 2 + 6] = w2 + pAx * d
          ..[v * 2 + 7] = h2 + pAy * d;
        col
          ..[v] = low[shade]
          ..[v + 1] = low[shade]
          ..[v + 2] = shades[shade]
          ..[v + 3] = shades[shade];
        idx
          ..[e] = v
          ..[e + 1] = v + 1
          ..[e + 2] = v + 2
          ..[e + 3] = v
          ..[e + 4] = v + 2
          ..[e + 5] = v + 3;
        v += 4;
        e += 6;
      }
      final base = v;
      var ok = true;
      for (var i = 0; i < rn; i++) {
        final ax = ox + h.roof[i * 2] * k, ay = oy + h.roof[i * 2 + 1] * k, x = ax * cb + ay * sb, y = -ax * sb + ay * cb, w = d - y * sp - z1 * cp;
        if (w < 20) {
          ok = false;
          break;
        }
        pos[v * 2] = w2 + x * d / w;
        pos[v * 2 + 1] = h2 + (y * cp - z1 * sp) * d / w;
        col[v++] = top;
      }
      if (!ok) {
        v = base;
        continue;
      }
      for (final t in h.tri) {
        idx[e++] = base + t;
      }
    }
    flush();
  }

  // ---- the track ----
  void _track(Canvas c, MapTrack t) {
    final k = math.pow(2, TrackPiece.zoom).toDouble() * 256; // px of the shape in the world
    final z = cam.zoom.ceil(), all = t.shape.pieces.length;
    Offset? on(Offset p) => cam.point(t.x + p.dx / k, t.y + p.dy / k)?.$1;
    final view = (Offset.zero & cam.size).inflate(t.rim + 2);
    // only the pieces that touch the screen
    final seen = List<bool>.filled(all, false);
    for (var n = 0; n < all; n++) {
      final b = t.shape.pieces[n].bounds;
      var l = 1e9, u = 1e9, r = -1e9, d = -1e9, far = true;
      for (final q in [b.topLeft, b.topRight, b.bottomLeft, b.bottomRight]) {
        final s = on(q);
        if (s == null) {
          l = u = -1e9; // it goes under the eye
          r = d = 1e9;
        } else {
          far = false;
          l = math.min(l, s.dx);
          r = math.max(r, s.dx);
          u = math.min(u, s.dy);
          d = math.max(d, s.dy);
        }
      }
      seen[n] = !far && r >= view.left && l <= view.right && d >= view.top && u <= view.bottom;
    }
    // the lines as they lie on the screen; what is under the eye is left out
    List<(List<Offset>, Color)> laid(List<(List<Offset>, Color)> parts) {
      final out = <(List<Offset>, Color)>[];
      for (final (pts, col) in parts) {
        // pieces of one colour that follow one another are one line
        var run = <Offset>[];
        for (final p in pts) {
          final s = on(p);
          if (s != null) {
            run.add(s);
          } else if (run.isNotEmpty) {
            if (run.length > 1) out.add((run, col));
            run = [];
          }
        }
        if (run.length < 2) continue;
        if (out.isNotEmpty && out.last.$2 == col && out.last.$1.last == run.first) {
          out.last.$1.addAll(run.skip(1));
        } else {
          out.add((run, col));
        }
      }
      return out;
    }

    final ribbon = Ribbon();
    final whole = <(List<Offset>, Color)>[];
    for (var n = 0; n < all; n++) {
      if (seen[n]) whole.add((t.shape.pieces[n].at(z), t.shape.pieces[n].color));
    }
    final way = laid(whole);
    if (t.thin case final h?) {
      c.drawPath(
          t.shape.whole(way),
          Paint()
            ..color = h.$1
            ..style = PaintingStyle.stroke
            ..strokeWidth = h.$2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round);
    } else {
      TrackShape.addLines(ribbon, way, t.width, null, 1);
    }
    for (final s in t.stretches) {
      final parts = <(List<Offset>, Color)>[];
      for (var n = 0; n < all; n++) {
        final p = t.shape.pieces[n];
        if (!seen[n] || p.t.last <= s.t0 || p.t.first >= s.t1) continue;
        if (p.t.first >= s.t0 && p.t.last <= s.t1) {
          parts.add((p.at(z), p.color));
          continue;
        }
        final pts = <Offset>[
          if (p.t.first < s.t0 && s.p0 != null) t.shape.place(s.p0!),
          for (var i = 0; i < p.pts.length; i++)
            if (p.t[i] >= s.t0 && p.t[i] <= s.t1) p.pts[i],
          if (p.t.last > s.t1 && s.p1 != null) t.shape.place(s.p1!),
        ];
        if (pts.length >= 2) parts.add((pts, p.color));
      }
      final lines = laid(parts);
      TrackShape.addLines(ribbon, lines, t.rim, t.rimColor, 1);
      TrackShape.addLines(ribbon, lines, t.width, null, 1);
    }
    Ribbon.draw(c, ribbon.take());
  }

  // ---- names and signs: the important ones first, none over another ----
  static final _text = <(String, double, int, int, bool), (TextPainter, TextPainter)>{};
  /// The name and its halo; null: not in this frame any more.
  (TextPainter, TextPainter)? _tp(String s, double size, Color col, Color halo, {bool bold = false, String? font, double? wide}) {
    final key = (s, size, col.toARGB32(), halo.toARGB32(), bold);
    final hit = _text[key];
    if (hit != null) return hit;
    if (--_new < 0) return null;
    return _text[key] = () {
        if (_text.length > 1500) _text.clear();
        TextPainter make(Paint? stroke) => TextPainter(
            text: TextSpan(
                text: s,
                style: TextStyle(
                    fontSize: size,
                    height: 1.1,
                    fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
                    color: stroke == null ? col : null,
                    foreground: stroke).copyWith(fontFamily: font)),
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            maxLines: 3)
          ..layout(maxWidth: wide ?? double.infinity);
        return (
          make(Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6
            ..strokeJoin = StrokeJoin.round
            ..color = halo),
          make(null)
        );
      }();
  }

  // the names of the same tiles at the same zoom: put in order once
  static Object? _tagsKey;
  static List<Tag> _tags = const [];

  void _labels(Canvas c, Size size, List<MapTile> data) {
    final z = cam.zoom, key = Object.hash((z * 4).floor(), Object.hashAll(data));
    if (key != _tagsKey) {
      _tagsKey = key;
      _tags = [
        for (final t in data)
          for (final g in t.tags)
            if (g.from <= z + .26) g
      ]..sort((a, b) => a.rank.compareTo(b.rank));
    }
    final all = _tags;
    final taken = <Rect>[], said = <String, List<Offset>>{}; // what is already on the screen
    bool free(Rect r) => !taken.any(r.overlaps);
    final halo = (ink.dark ? const Color(0xFF1F1D1B) : const Color(0xFFFFFFFF)).withValues(alpha: .85);
    final view = Offset.zero & size;
    for (final g in all) {
      if (g.from > z + .01) continue;
      final q = cam.point(g.x, g.y);
      if (q == null || !view.inflate(20).contains(q.$1)) continue;
      final (at, near) = q;
      if (d3 && near < .55) continue;
      final street = g.kind == 'street';
      if (street) {
        final b = cam.point(g.x + g.dx * 1e-7, g.y + g.dy * 1e-7);
        if (b == null) continue;
        var a = (b.$1 - at).direction;
        if (a.abs() > math.pi / 2) a += a > 0 ? -math.pi : math.pi;
        final name = _tp(g.text, g.rank <= 4 ? 12 : 11, ink.dark ? const Color(0xFFD8D4CE) : const Color(0xFF222222), halo);
        if (name == null) {
          taken.add(Rect.fromCircle(center: at, radius: 8)); // the place stays its own
          continue;
        }
        final (h, t) = name;
        final stretch = (b.$1 - at).distance / (1e-7 * cam.world); // tilted streets are shorter on the screen
        if (t.width > g.room * cam.world * stretch * 1.05) continue;
        if (said[g.text]?.any((o) => (o - at).distance < 230) ?? false) continue;
        // boxes along the name
        final n = (t.width / 11).ceil(), boxes = [
          for (var i = 0; i <= n; i++) Rect.fromCircle(center: at + Offset.fromDirection(a, (i / n - .5) * (t.width - 8)), radius: 6.5)
        ];
        if (!boxes.every(free)) continue;
        taken.addAll(boxes);
        (said[g.text] ??= []).add(at);
        c.save();
        c.translate(at.dx, at.dy);
        c.rotate(a);
        h.paint(c, Offset(-t.width / 2, -t.height / 2));
        t.paint(c, Offset(-t.width / 2, -t.height / 2));
        c.restore();
        continue;
      }
      if (g.kind == 'house' || g.kind == 'lake' || g.kind == 'place' || g.kind == 'peak') {
        final col = switch (g.kind) { 'house' => 0x666666, 'lake' => 0x4D80B3, 'peak' => 0xD08F55, _ => 0x555555 };
        final ic = ink.dark ? Color.lerp(MapInk.night(Color(0xFF000000 | col)), const Color(0xFFFFFFFF), .25)! : Color(0xFF000000 | col);
        final name = _tp(g.text, switch (g.kind) { 'house' => 9.5, 'place' => 13, _ => 11.5 }, ic, halo, bold: g.kind == 'place', wide: 110);
        if (name == null) {
          taken.add(Rect.fromCenter(center: at, width: 30, height: 12));
          continue;
        }
        final (h, t) = name;
        final r = Rect.fromCenter(center: at, width: t.width + 4, height: t.height + 2);
        if (!free(r)) continue;
        taken.add(r);
        h.paint(c, r.topLeft + const Offset(2, 1));
        t.paint(c, r.topLeft + const Offset(2, 1));
        continue;
      }
      final k = Poi.all[g.kind];
      if (k == null) continue;
      final col = ink.dark ? Color.lerp(MapInk.night(Color(0xFF000000 | k.color)), const Color(0xFFFFFFFF), .2)! : Color(0xFF000000 | k.color);
      final icon = k.icon;
      final swing = g.kind == 'playground'; // the font has none
      if (icon == null && !swing) {
        final r = Rect.fromCenter(center: at, width: 4, height: 4);
        if (free(r)) c.drawRect(r, Paint()..color = col);
        continue;
      }
      final ir = Rect.fromCenter(center: at, width: 15, height: 15);
      if (!free(ir)) continue;
      // a shop of any kind says nothing without its name: it comes with the name or not at all
      final shop = icon == Icons.storefront;
      final named = g.text.isNotEmpty && (shop || z >= k.from + .4);
      final name = named ? _tp(g.text, 10, col, halo, wide: 84) : null;
      final nr = name == null ? null : Rect.fromLTWH(at.dx - name.$2.width / 2, at.dy + 8, name.$2.width, name.$2.height);
      if (shop && (nr == null || !free(nr))) continue;
      taken.add(ir);
      if (icon == null) {
        _swing(c, at, col, halo);
      } else {
        final sign = _tp(String.fromCharCode(icon.codePoint), 13.5, col, halo, font: icon.fontFamily);
        if (sign == null) continue;
        final (ih, it) = sign;
        ih.paint(c, at - Offset(it.width / 2, it.height / 2));
        it.paint(c, at - Offset(it.width / 2, it.height / 2));
      }
      if (!named) continue;
      if (name == null || nr == null) {
        taken.add(Rect.fromLTWH(at.dx - 30, at.dy + 8, 60, 12));
        continue;
      }
      if (!free(nr)) continue;
      taken.add(nr);
      name.$1.paint(c, nr.topLeft);
      name.$2.paint(c, nr.topLeft);
    }
  }

  /// A swing: two legs on each side, the bar, the seat on its ropes.
  void _swing(Canvas c, Offset at, Color col, Color halo) {
    final frame = Path()
      ..addPolygon([at + const Offset(-6, 5.5), at + const Offset(-3.6, -5), at + const Offset(3.6, -5), at + const Offset(6, 5.5)], false)
      ..addPolygon([at + const Offset(-1.9, -5), at + const Offset(-1.9, 2)], false)
      ..addPolygon([at + const Offset(1.9, -5), at + const Offset(1.9, 2)], false);
    final seat = Path()..addPolygon([at + const Offset(-2.6, 2.2), at + const Offset(2.6, 2.2)], false);
    Paint pen(Color col, double w) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    c.drawPath(frame, pen(halo, 3.6));
    c.drawPath(seat, pen(halo, 4));
    c.drawPath(frame, pen(col, 1.3));
    c.drawPath(seat, pen(col, 2));
  }

  @override
  bool shouldRepaint(MapPainter old) => true;
}
