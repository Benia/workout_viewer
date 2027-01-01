import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart' show IconData, Icons;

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

  /// Only what can be seen in [seen], and how many points it has: a shape of one kind of road or wood
  /// goes over the whole tile, a picture shows a piece of it.
  (Path, int) near(Rect seen) {
    final p = Path()..fillType = PathFillType.evenOdd;
    var n = 0;
    for (final q in parts) {
      if (q.length < (closed ? 6 : 4)) continue;
      if (closed) {
        var l = 1e9, t = 1e9, r = -1e9, b = -1e9;
        for (var i = 0; i < q.length; i += 2) {
          l = math.min(l, q[i]);
          r = math.max(r, q[i]);
          t = math.min(t, q[i + 1]);
          b = math.max(b, q[i + 1]);
        }
        if (r < seen.left || l > seen.right || b < seen.top || t > seen.bottom) continue;
        p.addPolygon([for (var i = 0; i < q.length; i += 2) Offset(q[i], q[i + 1])], true);
        n += q.length >> 1;
        continue;
      }
      // a line: the run of its pieces that touch the picture
      var run = <Offset>[];
      for (var i = 0; i + 3 < q.length; i += 2) {
        final x0 = q[i], y0 = q[i + 1], x1 = q[i + 2], y1 = q[i + 3];
        if (math.max(x0, x1) < seen.left || math.min(x0, x1) > seen.right || math.max(y0, y1) < seen.top || math.min(y0, y1) > seen.bottom) {
          if (run.isNotEmpty) {
            p.addPolygon(run, false);
            n += run.length;
            run = [];
          }
          continue;
        }
        if (run.isEmpty) run.add(Offset(x0, y0));
        run.add(Offset(x1, y1));
      }
      if (run.isNotEmpty) {
        p.addPolygon(run, false);
        n += run.length;
      }
    }
    return (p, n);
  }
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
      if (k == null || k.icon == Icons.storefront && name(f).isEmpty) continue;
      tags.add(Tag(wx(r[0]), wy(r[1]), 0, 0, 0, k.named ? name(f) : '', Poi.all.containsKey(sub) ? sub : c, k.from,
          // the shops after all the other places
          (k.icon == Icons.storefront ? 21 : 10) + ((f.tags['rank'] as num?)?.toInt() ?? 50).clamp(0, 80) ~/ 10));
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
  ///
  /// Goes by steps: the canvas of [pen] may be changed for another one between them, so that a tile
  /// is drawn over several frames.
  Iterable<void> steps(MapPen pen, MapInk ink, double zoom, double k, Rect seen, {bool flatHouses = true, bool trees = true}) sync* {
    final wide = seen.inflate(24 / k); // with the width of the lines
    Paint fill(int rgb) => Paint()..color = ink(rgb);
    bool on(_Shape s, [double grow = 0]) => s.bounds.inflate(grow / k + 1).overlaps(seen);
    for (final a in _areas) {
      if (!on(a)) continue;
      yield null;
      pen.work += pen._of(a, wide).$2;
      pen.c.drawPath(pen._of(a, wide).$1, fill(MapInk.areas[a.cls]!));
      if (trees && a.cls == 'wood' && zoom >= 15) _trees(pen, ink, a, k, seen);
      if (zoom >= 16 && (a.cls == 'pitch' || a.cls == 'track' || a.cls == 'playground')) {
        pen.work += pen._of(a, wide).$2 * 3;
        pen.c.drawPath(pen._of(a, wide).$1, Paint()..color = ink(a.cls == 'playground' ? 0x9FD9A6 : 0x55B88F)..style = PaintingStyle.stroke..strokeWidth = .8 / k);
      }
    }
    for (final r in _rivers) {
      if (!on(r, 8) || zoom < 13) continue;
      yield null;
      final w = (r.cls == 'river' ? 3.0 : 1.6) * math.pow(1.5, zoom - 15).clamp(.5, 4);
      _stroke(pen, seen, wide, r, ink(MapInk.water), w / k, dash: r.over < 0 ? [6 / k, 4 / k] : null);
    }
    for (final w in _waters) {
      if (!on(w)) continue;
      yield null;
      pen.work += pen._of(w, wide).$2;
      pen.c.drawPath(pen._of(w, wide).$1, fill(MapInk.water));
    }
    for (final s in _squares) {
      if (!on(s)) continue;
      pen.work += pen._of(s, wide).$2;
      pen.c.drawPath(pen._of(s, wide).$1, fill(0xDDDDE8));
      pen.work += pen._of(s, wide).$2 * 3;
      pen.c.drawPath(pen._of(s, wide).$1, Paint()..color = ink(0x999999)..style = PaintingStyle.stroke..strokeWidth = .6 / k);
    }
    if (flatHouses && zoom >= 14) {
      for (final b in _builds) {
        if (!on(b)) continue;
        yield null;
        pen.work += pen._of(b, wide).$2;
        pen.c.drawPath(pen._of(b, wide).$1, fill(MapInk.building));
        if (zoom >= 15) {
          pen.work += pen._of(b, wide).$2 * 3;
          pen.c.drawPath(pen._of(b, wide).$1, Paint()..color = ink(0xB8A99C)..style = PaintingStyle.stroke..strokeWidth = .75 / k);
        }
      }
    }
    for (final lvl in [-1, 0, 1]) {
      // tracks and paths under the streets, dashed
      for (final r in _roads) {
        if (r.over != lvl || zoom < 14 || !on(r, 6)) continue;
        yield null;
        if (r.cls == 'track') {
          _stroke(pen, seen, wide, r, ink(0xFFFFFF).withValues(alpha: .6), (width('track', zoom) + 1.6) / k);
          _stroke(pen, seen, wide, r, ink(0x996600), width('track', zoom) / k, dash: [5 / k, 3 / k, 2 / k, 3 / k]);
        } else if (_foot.contains(r.cls)) {
          final w = zoom < 15 ? .9 : zoom < 16 ? 1.1 : zoom < 18 ? 1.3 : 1.6;
          if (r.cls == 'steps') {
            _stroke(pen, seen, wide, r, ink(0xFA8072), (zoom < 16 ? 2.5 : 4.5) / k, dash: [1.4 / k, 1.2 / k], cap: StrokeCap.butt);
          } else {
            final col = r.cls == 'cycleway' ? 0x0000FF : 0xFA8072;
            if (zoom >= 15) _stroke(pen, seen, wide, r, ink(0xFFFFFF).withValues(alpha: .5), (w + 1.4) / k);
            _stroke(pen, seen, wide, r, ink(col), w / k, dash: r.cls == 'path' ? [4 / k, 3 / k] : [1.6 / k, 2.8 / k]);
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
            yield null;
            if (casing) {
              _stroke(pen, seen, wide, r, ink(f.$2).withValues(alpha: lvl < 0 ? .5 : 1), w / k,
                  dash: lvl < 0 ? [5 / k, 3 / k] : null, cap: lvl > 0 ? StrokeCap.butt : StrokeCap.round);
            } else {
              _stroke(pen, seen, wide, r, lvl < 0 ? Color.lerp(ink(f.$1), ink(MapInk.land), .5)! : ink(f.$1), (w - rim) / k);
            }
          }
        }
      }
      for (final r in _rails) {
        if (r.over != lvl || !on(r, 5)) continue;
        yield null;
        final w = width('rail', zoom);
        _stroke(pen, seen, wide, r, ink(0x707070), w / k);
        if (zoom >= 14) _stroke(pen, seen, wide, r, ink(0xFFFFFF), w * .6 / k, dash: [8 / k, 8 / k], cap: StrokeCap.butt);
      }
    }
  }

  /// [seen]: what is drawn now, in units of the tile; dashes outside of it are not worked out.
  void _stroke(MapPen pen, Rect seen, Rect wide, _Shape s, Color col, double w, {List<double>? dash, StrokeCap cap = StrokeCap.round}) {
    pen.work += 12;
    if (dash == null) pen.work += pen._of(s, wide).$2 * 3;
    pen.c.drawPath(
        dash == null ? pen._of(s, wide).$1 : _dashed(pen, s, dash, seen.inflate(w * 2)),
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = dash == null ? cap : (cap == StrokeCap.round && dash.first > w ? StrokeCap.butt : cap)
          ..strokeJoin = StrokeJoin.round);
  }

  static Path _dashed(MapPen pen, _Shape s, List<double> d, Rect seen) {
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
              pen.work += 5;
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
  static void _trees(MapPen pen, MapInk ink, _Shape a, double k, Rect seen) {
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
        pen.work += 20;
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
    pen.c.drawPath(round, p);
    pen.c.drawPath(stem, p);
  }
}

/// Where a tile is drawn now.
class MapPen {
  late Canvas c;

  /// How much there has been to draw: points of the lines and shapes, more or less.
  int work = 0;

  final _near = <_Shape, (Path, int)>{};
  (Path, int) _of(_Shape s, Rect seen) => _near[s] ??= s.near(seen);
}

/// Signs of the places: the picture, the colour, the zoom.
class Poi {
  // the icon itself, not its number: the release build keeps in the font only the icons it finds as
  // [IconData], in place of any other the phone draws whatever it has under that number
  final IconData? icon; // null: a small square, of a playground a swing
  final int color;
  final double from;
  final bool named;
  const Poi(this.icon, this.color, this.from, [this.named = true]);
  static const _shop = 0xAC39AC, _eat = 0xC77400, _home = 0x734A08, _way = 0x0092DA, _med = 0xBF0000, _green = 0x0E8517;
  static const all = <String, Poi>{
    'bus_stop': Poi(Icons.directions_bus, _way, 16.5, false), 'bus': Poi(Icons.directions_bus, _way, 16.5, false), //
    'parking': Poi(Icons.local_parking, _way, 16.5, false), 'bicycle_parking': Poi(Icons.pedal_bike, _way, 18, false), 'fuel': Poi(Icons.local_gas_station, _way, 16),
    'railway': Poi(Icons.train, _way, 14), 'pharmacy': Poi(Icons.local_pharmacy, _med, 17), 'hospital': Poi(Icons.local_hospital, _med, 15.5),
    'dentist': Poi(Icons.medical_services, _med, 17.5), 'clinic': Poi(Icons.local_hospital, _med, 17), 'doctors': Poi(Icons.medical_services, _med, 17.5), 'veterinary': Poi(Icons.pets, _med, 17.5),
    'cafe': Poi(Icons.local_cafe, _eat, 17), 'restaurant': Poi(Icons.restaurant, _eat, 17), 'fast_food': Poi(Icons.fastfood, _eat, 17), 'bar': Poi(Icons.local_bar, _eat, 17),
    'pub': Poi(Icons.sports_bar, _eat, 17), 'beer': Poi(Icons.sports_bar, _eat, 17), 'ice_cream': Poi(Icons.icecream, _eat, 17.5),
    'supermarket': Poi(Icons.shopping_cart, _shop, 16.5), 'grocery': Poi(Icons.shopping_cart, _shop, 16.5), 'convenience': Poi(Icons.shopping_basket, _shop, 17.5), 'shop': Poi(Icons.storefront, _shop, 17.5),
    'hairdresser': Poi(Icons.content_cut, _shop, 17.5), 'clothing_store': Poi(Icons.checkroom, _shop, 17.5), 'alcohol_shop': Poi(Icons.liquor, _shop, 17.5), 'alcohol': Poi(Icons.liquor, _shop, 17.5),
    'butcher': Poi(Icons.kebab_dining, _shop, 17.5), 'bakery': Poi(Icons.bakery_dining, _shop, 17.5), 'florist': Poi(Icons.local_florist, _shop, 17.5), 'mall': Poi(Icons.local_mall, _shop, 16),
    'bank': Poi(Icons.account_balance, _home, 17), 'atm': Poi(Icons.local_atm, _home, 18, false), 'post': Poi(Icons.local_post_office, _home, 17), 'library': Poi(Icons.local_library, _home, 17), 'school': Poi(Icons.school, _home, 16.5),
    'kindergarten': Poi(Icons.child_care, _home, 17), 'college': Poi(Icons.school, _home, 16), 'police': Poi(Icons.local_police, _home, 17), 'place_of_worship': Poi(Icons.church, _home, 16), 'religious_worship': Poi(Icons.church, _home, 16),
    'toilets': Poi(Icons.wc, _home, 17.5, false), 'drinking_water': Poi(Icons.water_drop, _way, 16.5), 'fountain': Poi(Icons.water_drop, _way, 17, false), 'spring': Poi(Icons.water_drop, _way, 15.5),
    'hotel': Poi(Icons.hotel, _way, 17), 'lodging': Poi(Icons.hotel, _way, 17), 'museum': Poi(Icons.museum, _home, 16), 'theatre': Poi(Icons.theater_comedy, _home, 16), 'cinema': Poi(Icons.movie, _home, 16),
    'playground': Poi(null, _green, 17, false), 'park': Poi(Icons.park, _green, 16), 'garden': Poi(Icons.yard, _green, 18), 'pitch': Poi(Icons.sports_soccer, _green, 17.5, false), 'stadium': Poi(Icons.stadium, _green, 15.5),
    'sports_centre': Poi(Icons.fitness_center, _green, 17), 'fitness_centre': Poi(Icons.fitness_center, _green, 17), 'swimming': Poi(Icons.pool, _green, 17), 'monument': Poi(Icons.account_balance, _home, 17), 'memorial': Poi(Icons.history_edu, _home, 17),
    'attraction': Poi(Icons.attractions, _home, 16.5), 'information': Poi(Icons.info, _home, 17.5, false), 'viewpoint': Poi(Icons.photo_camera, _home, 16), 'car': Poi(Icons.directions_car, _shop, 17.5), 'car_repair': Poi(Icons.car_repair, _shop, 17.5),
    'gate': Poi(null, 0x3F3F3F, 17.5, false), 'lift_gate': Poi(null, 0x3F3F3F, 17.5, false), 'bollard': Poi(null, 0x7D7C7C, 18, false), 'town_hall': Poi(Icons.account_balance, _home, 16), 'laundry': Poi(Icons.local_laundry_service, _shop, 17.5),
  };
  static Poi? of(String c, String sub) => all[sub] ?? all[c];
}
