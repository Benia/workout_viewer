import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'earcut.dart';
import 'mvt.dart';

/// The colours of the map: a day palette, the night one by the formula of the app.
class MapInk {
  final bool dark;
  const MapInk(this.dark);

  static Color night(Color c) {
    final r = c.r * 255, g = c.g * 255, b = c.b * 255, l = .2126 * r + .7152 * g + .0722 * b;
    int f(double v) => ((v - l) * .62 + (255 - l) * .8 + 26).round().clamp(0, 255);
    return Color.fromARGB((c.a * 255).round(), f(r), f(g), f(b));
  }

  Color call(int rgb) => dark ? night(Color(0xFF000000 | rgb)) : Color(0xFF000000 | rgb);

  static const land = 0xF2EFE9, building = 0xD9D0C9, buildingRim = 0xC5B9AD, water = 0xAAD3DF;

  static const areas = <String, int>{
    'residential': 0xE0DFDF, 'suburb': 0xE0DFDF, 'neighbourhood': 0xE0DFDF, 'quarter': 0xE0DFDF, //
    'commercial': 0xF2DAD9, 'retail': 0xFFD6D1, 'industrial': 0xEBDBE8, 'garages': 0xDFDDCE, 'railway': 0xEBDBE8,
    'school': 0xFFFFE5, 'kindergarten': 0xFFFFE5, 'university': 0xFFFFE5, 'college': 0xFFFFE5, 'hospital': 0xFFFFE5,
    'military': 0xF3E3DD, 'cemetery': 0xAACBAF, 'stadium': 0xDFFCE2, 'playground': 0xDFFCE2, 'pitch': 0x88E0BE,
    'track': 0x88E0BE, 'dam': 0xB5D0D0, 'zoo': 0xDFFCE2, 'theme_park': 0xDFFCE2, 'library': 0xFFFFE5,
    'wood': 0xADD19E, 'grass': 0xCDEBB0, 'park': 0xC8FACC, 'garden': 0xCDEBB0, 'scrub': 0xC8D7AB, 'meadow': 0xCDEBB0,
    'farmland': 0xEEF0D5, 'orchard': 0xAEDFA3, 'vineyard': 0xAEDFA3, 'allotments': 0xC9E1BF, 'plant_nursery': 0xAEDFA3,
    'village_green': 0xCDEBB0, 'recreation_ground': 0xDFFCE2, 'golf_course': 0xDEF6C0, 'heath': 0xD6D99F,
    'flowerbed': 0xCDEBB0, 'sand': 0xF5E9C6, 'rock': 0xEEE5DC, 'wetland': 0xCDEBB0, 'ice': 0xDDECEC,
  };
}

/// An area or a line of the map in units of its tile, with its bounds.
class _Shape {
  final List<Float32List> parts;
  final bool closed;
  final double l, t, r, b;
  final String cls;
  final int over; // -1 tunnel, 0, 1 bridge
  _Shape._(this.parts, this.closed, this.l, this.t, this.r, this.b, this.cls, this.over);

  factory _Shape(List<Float32List> parts, bool closed, String cls, [int over = 0]) {
    var l = 1e9, t = 1e9, r = -1e9, b = -1e9;
    for (final p in parts) {
      for (var i = 0; i < p.length; i += 2) {
        l = math.min(l, p[i]);
        r = math.max(r, p[i]);
        t = math.min(t, p[i + 1]);
        b = math.max(b, p[i + 1]);
      }
    }
    return _Shape._(parts, closed, l, t, r, b, cls, over);
  }

  Rect get bounds => Rect.fromLTRB(l, t, r, b);
  static final _paths = Expando<Path>();
  Path get path => _paths[this] ??= () {
        final p = Path()..fillType = PathFillType.evenOdd;
        for (final q in parts) {
          if (q.length >= (closed ? 6 : 4)) {
            p.addPolygon([for (var i = 0; i < q.length; i += 2) Offset(q[i], q[i + 1])], closed);
          }
        }
        return p;
      }();
}

/// A house: its walls and roof in units of the tile, heights in metres.
class House {
  final Float32List ring; // walls: x0, y0, x1, y1 for every wall, outside on the left
  final Float32List roof; // corners of the roof
  final List<int> tri; // triangles of the roof
  final double lo, hi, cx, cy, r;
  House(this.ring, this.roof, this.tri, this.lo, this.hi, this.cx, this.cy, this.r);
}

/// A name or a sign. [at]: a place in shares of the world. [dir]: along a street.
class Tag {
  final double x, y; // 0..1, Web Mercator
  final double dx, dy; // direction of a street, 0 0: none
  final double room; // length of the straight piece, shares of the world
  final String text, kind; // kind: street, house, poi class, lake, place
  final double from; // the zoom it is seen from
  final int rank;
  Tag(this.x, this.y, this.dx, this.dy, this.room, this.text, this.kind, this.from, this.rank);
}

/// One tile of the map, taken apart and ready to be drawn at any zoom.
class MapTile {
  final int z, x, y;
  final List<_Shape> _areas = [], _waters = [], _builds = [], _roads = [], _rivers = [], _rails = [], _squares = [];
  final List<House> houses = [];
  final List<Tag> tags = [];
  MapTile(this.z, this.x, this.y, Uint8List bytes) {
    final l = parseMvt(bytes);
    for (final n in ['landuse', 'landcover', 'park']) {
      for (final f in l[n]?.features ?? const <MvtFeature>[]) {
        if (f.type != 3) continue;
        final sub = '${f.tags['subclass'] ?? ''}', c = '${f.tags['class'] ?? ''}';
        if (n == 'park' && c != 'nature_reserve') continue;
        final cls = MapInk.areas.containsKey(sub) ? sub : c;
        if (!MapInk.areas.containsKey(cls)) continue;
        _areas.add(_Shape(f.parts, true, cls));
      }
    }
    // big ones first, what lies in them over them
    _areas.sort((a, b) => ((b.r - b.l) * (b.b - b.t)).compareTo((a.r - a.l) * (a.b - a.t)));
    for (final f in l['water']?.features ?? const <MvtFeature>[]) {
      if (f.type == 3) _waters.add(_Shape(f.parts, true, 'water'));
    }
    for (final f in l['waterway']?.features ?? const <MvtFeature>[]) {
      if (f.type != 2) continue;
      _rivers.add(_Shape(f.parts, false, '${f.tags['class']}', f.tags['brunnel'] == 'tunnel' ? -1 : 0));
    }
    for (final f in l['transportation']?.features ?? const <MvtFeature>[]) {
      final c = '${f.tags['class']}', sub = '${f.tags['subclass'] ?? ''}';
      if (f.type == 3) {
        _squares.add(_Shape(f.parts, true, sub));
        continue;
      }
      if (f.type != 2) continue;
      final over = switch (f.tags['brunnel']) { 'tunnel' => -1, 'bridge' => 1, _ => 0 };
      if (c == 'rail' || c == 'transit') {
        _rails.add(_Shape(f.parts, false, c, over));
      } else {
        _roads.add(_Shape(f.parts, false, c == 'path' ? (sub.isEmpty ? 'path' : sub) : c, over));
      }
    }
    for (final f in l['building']?.features ?? const <MvtFeature>[]) {
      if (f.type != 3) continue;
      _builds.add(_Shape(f.parts, true, 'building'));
      if (z < 14 || f.tags['hide_3d'] == true) continue;
      final hi = (f.tags['render_height'] as num? ?? 5).toDouble(), lo = (f.tags['render_min_height'] as num? ?? 0).toDouble();
      var i = 0;
      while (i < f.parts.length) {
        // an outer ring and its holes
        final rings = [f.parts[i++]];
        while (i < f.parts.length && ringArea(f.parts[i]) < 0) {
          rings.add(f.parts[i++]);
        }
        if (rings.first.length < 6) continue;
        final w = <double>[];
        for (final r in rings) {
          final n = r.length;
          for (var a = 0; a < n; a += 2) {
            final b = (a + 2) % n;
            final x0 = r[a], y0 = r[a + 1], x1 = r[b], y1 = r[b + 1];
            if (x0 == x1 && y0 == y1) continue;
            // the cut along the edge of the tile is no wall
            if (x0 == x1 && (x0 <= -60 || x0 >= 4156) || y0 == y1 && (y0 <= -60 || y0 >= 4156)) continue;
            w.addAll([x0, y0, x1, y1]);
          }
        }
        final (roof, tri) = triangulate(rings);
        var x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
        for (var k = 0; k < rings.first.length; k += 2) {
          x0 = math.min(x0, rings.first[k]);
          x1 = math.max(x1, rings.first[k]);
          y0 = math.min(y0, rings.first[k + 1]);
          y1 = math.max(y1, rings.first[k + 1]);
        }
        final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
        if (cx < 0 || cx >= 4096 || cy < 0 || cy >= 4096) {
          if (x1 - x0 < 300 && y1 - y0 < 300) continue; // the neighbour has it whole
        }
        houses.add(House(Float32List.fromList(w), roof, tri, lo, hi, cx, cy, math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)) / 2));
      }
    }
    _readTags(l);
    tags.sort((a, b) => a.rank.compareTo(b.rank));
  }

  void _readTags(Map<String, MvtLayer> l) {
    final n = math.pow(2, z).toDouble();
    double wx(double v) => (x + v / 4096) / n;
    double wy(double v) => (y + v / 4096) / n;
    bool inside(double a, double b) => a >= 0 && a < 4096 && b >= 0 && b < 4096;
    String name(MvtFeature f) => '${f.tags['name'] ?? ''}';
    for (final f in l['transportation_name']?.features ?? const <MvtFeature>[]) {
      final t = name(f), c = '${f.tags['class']}';
      if (t.isEmpty) continue;
      final from = switch (c) { 'motorway' || 'trunk' || 'primary' => 13.0, 'secondary' || 'tertiary' => 14.0, 'minor' => 15.0, _ => 16.0 };
      for (final r in f.parts) {
        // the straight pieces: a turn of more than 12 degrees ends one
        var a = 0;
        double ang(int i) => math.atan2(r[i + 3] - r[i + 1], r[i + 2] - r[i]);
        while (a + 3 < r.length) {
          var b = a + 2;
          final a0 = ang(a);
          while (b + 3 < r.length && (math.sin(ang(b) - a0)).abs() < .21 && math.cos(ang(b) - a0) > 0) {
            b += 2;
          }
          final dx = r[b] - r[a], dy = r[b + 1] - r[a + 1], len = math.sqrt(dx * dx + dy * dy);
          // long ones carry the name more than once
          final times = math.max(1, (len / 1100).floor());
          for (var k = 0; k < times; k++) {
            final u = (k + .5) / times, px = r[a] + dx * u, py = r[a + 1] + dy * u;
            if (len > 60 && inside(px, py)) {
              tags.add(Tag(wx(px), wy(py), dx / len, dy / len, len / times / 4096 / n, t, 'street', from,
                  switch (c) { 'motorway' || 'trunk' || 'primary' => 2, 'secondary' => 3, 'tertiary' => 4, 'minor' => 6, _ => 9 }));
            }
          }
          a = b;
        }
      }
    }
    for (final f in l['water_name']?.features ?? const <MvtFeature>[]) {
      final t = name(f);
      if (t.isEmpty) continue;
      final r = f.parts.first, m = f.type == 1 ? 0 : (r.length ~/ 4) * 2;
      if (inside(r[m], r[m + 1])) tags.add(Tag(wx(r[m]), wy(r[m + 1]), 0, 0, 0, t, 'lake', 14, 1));
    }
    for (final f in l['place']?.features ?? const <MvtFeature>[]) {
      final t = name(f), c = '${f.tags['class']}', r = f.parts.first;
      if (t.isEmpty || !inside(r[0], r[1])) continue;
      tags.add(Tag(wx(r[0]), wy(r[1]), 0, 0, 0, t, 'place', switch (c) { 'city' || 'town' => 8, 'village' => 11, 'suburb' => 12, _ => 14 }, 0));
    }
    for (final f in l['mountain_peak']?.features ?? const <MvtFeature>[]) {
      final r = f.parts.first;
      if (inside(r[0], r[1])) tags.add(Tag(wx(r[0]), wy(r[1]), 0, 0, 0, '${name(f)} ${f.tags['ele'] ?? ''}'.trim(), 'peak', 15, 5));
    }
    for (final f in l['housenumber']?.features ?? const <MvtFeature>[]) {
      for (final r in f.parts) {
        if (inside(r[0], r[1])) tags.add(Tag(wx(r[0]), wy(r[1]), 0, 0, 0, '${f.tags['housenumber']}', 'house', 17, 30));
      }
    }
    for (final f in l['poi']?.features ?? const <MvtFeature>[]) {
      final c = '${f.tags['class']}', sub = '${f.tags['subclass']}', r = f.parts.first;
      if (!inside(r[0], r[1])) continue;
      final k = Poi.of(c, sub);
      if (k == null) continue;
      tags.add(Tag(wx(r[0]), wy(r[1]), 0, 0, 0, k.named ? name(f) : '', Poi.all.containsKey(sub) ? sub : c, k.from,
          10 + ((f.tags['rank'] as num?)?.toInt() ?? 50).clamp(0, 100) ~/ 10));
    }
  }

  // ---- widths of the roads in px at a zoom (256 px tiles), as on the map people know
  static const _w = <String, List<(double, double)>>{
    'motorway': [(8, 1), (12, 3.5), (13, 6), (15, 10), (17, 18), (19, 27)],
    'trunk': [(8, 1), (12, 3.5), (13, 6), (15, 10), (17, 18), (19, 27)],
    'primary': [(9, 1), (12, 3.5), (13, 5), (15, 10), (17, 18), (19, 27)],
    'secondary': [(10, 1), (12, 3.5), (13, 5), (15, 9), (16, 10), (17, 18), (19, 27)],
    'tertiary': [(11, 1), (12, 2.5), (13, 4), (15, 9), (16, 10), (17, 18), (19, 27)],
    'minor': [(12, .6), (13, 2.5), (14, 3), (15, 5), (16, 6), (17, 12), (18, 13), (19, 17)],
    'service': [(14, 1), (15, 2), (16, 3.5), (17, 7), (18, 8.5), (19, 11)],
    'pedestrian': [(13, 1), (15, 5), (16, 6), (17, 12), (19, 17)],
    'track': [(13, .6), (15, 1.2), (18, 1.6)],
    'rail': [(10, .6), (13, 1.4), (17, 3), (19, 4)],
  };
  static double width(String c, double z) {
    final l = _w[c];
    if (l == null) return 0;
    if (z <= l.first.$1) return l.first.$2 * math.pow(1.6, z - l.first.$1).toDouble();
    for (var i = 1; i < l.length; i++) {
      if (z <= l[i].$1) {
        final u = (z - l[i - 1].$1) / (l[i].$1 - l[i - 1].$1);
        return l[i - 1].$2 + (l[i].$2 - l[i - 1].$2) * u;
      }
    }
    return l.last.$2 * math.pow(1.6, z - l.last.$1).toDouble();
  }

  static const _order = ['service', 'pedestrian', 'minor', 'tertiary', 'secondary', 'primary', 'trunk', 'motorway'];
  static const _face = {
    'motorway': (0xE892A2, 0xDC2A67), 'trunk': (0xF9B29C, 0xC84E2F), 'primary': (0xFCD6A4, 0xA06B00), //
    'secondary': (0xF7FABF, 0x707D05), 'tertiary': (0xFFFFFF, 0x8F8F8F), 'minor': (0xFFFFFF, 0xBBBBBB),
    'service': (0xFFFFFF, 0xBBBBBB), 'pedestrian': (0xDDDDE8, 0x999999),
  };
  static const _foot = {'footway', 'path', 'steps', 'cycleway', 'bridleway', 'corridor'};

  /// Draws the part [seen] (units of the tile) with [k] px in a unit at the zoom [zoom] (256 px tiles).
  /// [flatHouses]: the houses as they lie on the ground.
  void paint(Canvas c, MapInk ink, double zoom, double k, Rect seen, {bool flatHouses = true, bool trees = true}) {
    _now = seen;
    Paint fill(int rgb) => Paint()..color = ink(rgb);
    bool on(_Shape s, [double grow = 0]) => s.bounds.inflate(grow / k + 1).overlaps(seen);
    for (final a in _areas) {
      if (!on(a)) continue;
      c.drawPath(a.path, fill(MapInk.areas[a.cls]!));
      if (trees && a.cls == 'wood' && zoom >= 15) _trees(c, ink, a, k, seen);
      if (zoom >= 16 && (a.cls == 'pitch' || a.cls == 'track' || a.cls == 'playground')) {
        c.drawPath(a.path, Paint()..color = ink(a.cls == 'playground' ? 0x9FD9A6 : 0x55B88F)..style = PaintingStyle.stroke..strokeWidth = .8 / k);
      }
    }
    for (final r in _rivers) {
      if (!on(r, 8) || zoom < 13) continue;
      final w = (r.cls == 'river' ? 3.0 : 1.6) * math.pow(1.5, zoom - 15).clamp(.5, 4);
      _stroke(c, r, ink(MapInk.water), w / k, dash: r.over < 0 ? [6 / k, 4 / k] : null);
    }
    for (final w in _waters) {
      if (on(w)) c.drawPath(w.path, fill(MapInk.water));
    }
    for (final s in _squares) {
      if (!on(s)) continue;
      c.drawPath(s.path, fill(0xDDDDE8));
      c.drawPath(s.path, Paint()..color = ink(0x999999)..style = PaintingStyle.stroke..strokeWidth = .6 / k);
    }
    if (flatHouses && zoom >= 14) {
      for (final b in _builds) {
        if (!on(b)) continue;
        c.drawPath(b.path, fill(MapInk.building));
        if (zoom >= 15) {
          c.drawPath(b.path, Paint()..color = ink(0xB8A99C)..style = PaintingStyle.stroke..strokeWidth = .75 / k);
        }
      }
    }
    for (final lvl in [-1, 0, 1]) {
      // tracks and paths under the streets, dashed
      for (final r in _roads) {
        if (r.over != lvl || zoom < 14 || !on(r, 6)) continue;
        if (r.cls == 'track') {
          _stroke(c, r, ink(0xFFFFFF).withValues(alpha: .6), (width('track', zoom) + 1.6) / k);
          _stroke(c, r, ink(0x996600), width('track', zoom) / k, dash: [5 / k, 3 / k, 2 / k, 3 / k]);
        } else if (_foot.contains(r.cls)) {
          final w = zoom < 15 ? .9 : zoom < 16 ? 1.1 : zoom < 18 ? 1.3 : 1.6;
          if (r.cls == 'steps') {
            _stroke(c, r, ink(0xFA8072), (zoom < 16 ? 2.5 : 4.5) / k, dash: [1.4 / k, 1.2 / k], cap: StrokeCap.butt);
          } else {
            final col = r.cls == 'cycleway' ? 0x0000FF : 0xFA8072;
            if (zoom >= 15) _stroke(c, r, ink(0xFFFFFF).withValues(alpha: .5), (w + 1.4) / k);
            _stroke(c, r, ink(col), w / k, dash: r.cls == 'path' ? [4 / k, 3 / k] : [1.6 / k, 2.8 / k]);
          }
        }
      }
      for (final casing in [true, false]) {
        for (final cls in _order) {
          final w = width(cls, zoom);
          if (w < .5) continue;
          final f = _face[cls]!, rim = zoom < 14 ? .8 : 1.2;
          for (final r in _roads) {
            if (r.cls != cls || r.over != lvl || !on(r, w)) continue;
            if (casing) {
              _stroke(c, r, ink(f.$2).withValues(alpha: lvl < 0 ? .5 : 1), w / k,
                  dash: lvl < 0 ? [5 / k, 3 / k] : null, cap: lvl > 0 ? StrokeCap.butt : StrokeCap.round);
            } else {
              _stroke(c, r, lvl < 0 ? Color.lerp(ink(f.$1), ink(MapInk.land), .5)! : ink(f.$1), (w - rim) / k);
            }
          }
        }
      }
      for (final r in _rails) {
        if (r.over != lvl || !on(r, 5)) continue;
        final w = width('rail', zoom);
        _stroke(c, r, ink(0x707070), w / k);
        if (zoom >= 14) _stroke(c, r, ink(0xFFFFFF), w * .6 / k, dash: [8 / k, 8 / k], cap: StrokeCap.butt);
      }
    }
  }

  /// What is drawn now, in units of the tile: dashes outside of it are not worked out.
  Rect _now = Rect.zero;

  void _stroke(Canvas c, _Shape s, Color col, double w, {List<double>? dash, StrokeCap cap = StrokeCap.round}) {
    c.drawPath(
        dash == null ? s.path : _dashed(s, dash, _now.inflate(w * 2)),
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = dash == null ? cap : (cap == StrokeCap.round && dash.first > w ? StrokeCap.butt : cap)
          ..strokeJoin = StrokeJoin.round);
  }

  static Path _dashed(_Shape s, List<double> d, Rect seen) {
    final out = Path(), total = d.fold(0.0, (a, v) => a + v);
    for (final q in s.parts) {
      var gone = 0.0; // the way from the start of the line
      for (var i = 0; i + 3 < q.length; i += 2) {
        final x0 = q[i], y0 = q[i + 1], dx = q[i + 2] - x0, dy = q[i + 3] - y0, len = math.sqrt(dx * dx + dy * dy);
        if (len == 0) continue;
        // the share of the piece inside [seen]
        var a = 0.0, b = 1.0;
        void cut(double p, double v) {
          // p * u <= v
          if (p == 0) {
            if (v < 0) b = -1;
          } else if (p < 0) {
            a = math.max(a, v / p);
          } else {
            b = math.min(b, v / p);
          }
        }

        cut(-dx, x0 - seen.left);
        cut(dx, seen.right - x0);
        cut(-dy, y0 - seen.top);
        cut(dy, seen.bottom - y0);
        if (a < b) {
          var at = gone + a * len;
          final end = gone + b * len;
          var into = at % total, k = 0;
          while (into >= d[k]) {
            into -= d[k];
            k = (k + 1) % d.length;
          }
          var left = d[k] - into;
          while (at < end) {
            final to = math.min(at + left, end);
            if (k.isEven) {
              final u = (at - gone) / len, v = (to - gone) / len;
              out
                ..moveTo(x0 + dx * u, y0 + dy * u)
                ..lineTo(x0 + dx * v, y0 + dy * v);
            }
            at = to;
            k = (k + 1) % d.length;
            left = d[k];
          }
        }
        gone += len;
      }
    }
    return out;
  }

  /// Little trees scattered over a wood, in the same places at every drawing.
  static void _trees(Canvas c, MapInk ink, _Shape a, double k, Rect seen) {
    final step = 30 / k, r = a.bounds.intersect(seen.inflate(step));
    if (r.isEmpty) return;
    final p = Paint()
      ..color = ink(0x7FB06E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .9 / k
      ..strokeCap = StrokeCap.round;
    final round = Path(), stem = Path();
    for (var j = (r.top / step).floor(); j <= r.bottom / step; j++) {
      for (var i = (r.left / step).floor(); i <= r.right / step; i++) {
        final h = (i * 73856093 ^ j * 19349663) & 0xffff;
        final x = (i + .5 + ((h & 15) - 7.5) / 26 + (j.isOdd ? .5 : 0)) * step, y = (j + .5 + ((h >> 4 & 15) - 7.5) / 26) * step, u = 1 / k;
        // whole trees only, none cut by the edge of the wood
        if (!a.path.contains(Offset(x - 3.5 * u, y - 5 * u)) || !a.path.contains(Offset(x + 3.5 * u, y + 4 * u))) continue;
        if (h & 256 == 0) {
          round.addOval(Rect.fromCircle(center: Offset(x, y - 3 * u), radius: 2.9 * u));
          stem
            ..moveTo(x, y - .1 * u)
            ..lineTo(x, y + 4 * u);
        } else {
          stem
            ..moveTo(x, y - 6.5 * u)
            ..lineTo(x - 3 * u, y - 1.5 * u)
            ..lineTo(x + 3 * u, y - 1.5 * u)
            ..close()
            ..moveTo(x, y - 1.5 * u)
            ..lineTo(x, y + 4 * u);
        }
      }
    }
    c.drawPath(round, p);
    c.drawPath(stem, p);
  }
}

/// Signs of the places: the picture (a code of the MaterialIcons font), the colour, the zoom.
class Poi {
  final int icon, color;
  final double from;
  final bool named;
  const Poi(this.icon, this.color, this.from, [this.named = true]);
  static const _shop = 0xAC39AC, _eat = 0xC77400, _home = 0x734A08, _way = 0x0092DA, _med = 0xBF0000, _green = 0x0E8517;
  static const all = <String, Poi>{
    'bus_stop': Poi(0xe1d5, _way, 16.5, false), 'bus': Poi(0xe1d5, _way, 16.5, false), //
    'parking': Poi(0xe39d, _way, 16.5, false), 'bicycle_parking': Poi(0xe483, _way, 18, false), 'fuel': Poi(0xe394, _way, 16),
    'railway': Poi(0xe675, _way, 14), 'pharmacy': Poi(0xe39e, _med, 17), 'hospital': Poi(0xe396, _med, 15.5),
    'dentist': Poi(0xe3d8, _med, 17.5), 'clinic': Poi(0xe396, _med, 17), 'doctors': Poi(0xe3d8, _med, 17.5), 'veterinary': Poi(0xe4a1, _med, 17.5),
    'cafe': Poi(0xe38d, _eat, 17), 'restaurant': Poi(0xe532, _eat, 17), 'fast_food': Poi(0xe25a, _eat, 17), 'bar': Poi(0xe38c, _eat, 17),
    'pub': Poi(0xe5e4, _eat, 17), 'beer': Poi(0xe5e4, _eat, 17), 'ice_cream': Poi(0xe331, _eat, 17.5),
    'supermarket': Poi(0xe59c, _shop, 16.5), 'grocery': Poi(0xe59c, _shop, 16.5), 'convenience': Poi(0xe59b, _shop, 17.5), 'shop': Poi(0xe60c, _shop, 17.5),
    'hairdresser': Poi(0xe191, _shop, 17.5), 'clothing_store': Poi(0xe15d, _shop, 17.5), 'alcohol_shop': Poi(0xe383, _shop, 17.5), 'alcohol': Poi(0xe383, _shop, 17.5),
    'butcher': Poi(0xf052a, _shop, 17.5), 'bakery': Poi(0xe0c9, _shop, 17.5), 'florist': Poi(0xe393, _shop, 17.5), 'mall': Poi(0xe39a, _shop, 16),
    'bank': Poi(0xe040, _home, 17), 'atm': Poi(0xe38b, _home, 18, false), 'post': Poi(0xe3a3, _home, 17), 'library': Poi(0xe399, _home, 17), 'school': Poi(0xe559, _home, 16.5),
    'kindergarten': Poi(0xe160, _home, 17), 'college': Poi(0xe559, _home, 16), 'police': Poi(0xe3a2, _home, 17), 'place_of_worship': Poi(0xf04cd, _home, 16), 'religious_worship': Poi(0xf04cd, _home, 16),
    'toilets': Poi(0xe6dc, _home, 17.5, false), 'drinking_water': Poi(0xf05a2, _way, 16.5), 'fountain': Poi(0xf05a2, _way, 17, false), 'spring': Poi(0xf05a2, _way, 15.5),
    'hotel': Poi(0xe322, _way, 17), 'lodging': Poi(0xe322, _way, 17), 'museum': Poi(0xe414, _home, 16), 'theatre': Poi(0xe654, _home, 16), 'cinema': Poi(0xe40d, _home, 16),
    'playground': Poi(0xe672, _green, 17, false), 'park': Poi(0xe478, _green, 16), 'garden': Poi(0xe6fb, _green, 18), 'pitch': Poi(0xe5f2, _green, 17.5, false), 'stadium': Poi(0xf0572, _green, 15.5),
    'sports_centre': Poi(0xe28d, _green, 17), 'fitness_centre': Poi(0xe28d, _green, 17), 'swimming': Poi(0xe4dc, _green, 17), 'monument': Poi(0xe040, _home, 17), 'memorial': Poi(0xe315, _home, 17),
    'attraction': Poi(0xe0b4, _home, 16.5), 'information': Poi(0xe33c, _home, 17.5, false), 'viewpoint': Poi(0xe4b6, _home, 16), 'car': Poi(0xe1d7, _shop, 17.5), 'car_repair': Poi(0xe13d, _shop, 17.5),
    'gate': Poi(0, 0x3F3F3F, 17.5, false), 'lift_gate': Poi(0, 0x3F3F3F, 17.5, false), 'bollard': Poi(0, 0x7D7C7C, 18, false), 'town_hall': Poi(0xe040, _home, 16), 'laundry': Poi(0xe398, _shop, 17.5),
  };
  static Poi? of(String c, String sub) => all[sub] ?? all[c];
}
