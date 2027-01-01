import 'dart:convert';
import 'dart:typed_data';

/// A feature of a vector tile: points in units of the tile (extent, usually 4096), y down.
class MvtFeature {
  final int type; // 1 points, 2 lines, 3 polygons
  final Map<String, Object> tags;
  final List<Float32List> parts; // rings / lines / runs of points: x, y, x, y…
  MvtFeature(this.type, this.tags, this.parts);
}

class MvtLayer {
  final String name;
  final int extent;
  final List<MvtFeature> features;
  MvtLayer(this.name, this.extent, this.features);
}

class _Pb {
  final Uint8List b;
  int p, end;
  _Pb(this.b, this.p, this.end);
  bool get more => p < end;
  int varint() {
    var r = 0, s = 0;
    while (true) {
      final c = b[p++];
      r |= (c & 0x7f) << s;
      if (c < 0x80) return r;
      s += 7;
    }
  }

  _Pb sub() {
    final n = varint(), a = p;
    p += n;
    return _Pb(b, a, a + n);
  }

  String str() {
    final n = varint();
    final s = utf8.decode(Uint8List.sublistView(b, p, p + n), allowMalformed: true);
    p += n;
    return s;
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        p += 8;
      case 2:
        final n = varint();
        p += n;
      case 5:
        p += 4;
    }
  }
}

/// Mapbox vector tile 2.1.
Map<String, MvtLayer> parseMvt(Uint8List bytes, {Set<String>? only}) {
  final out = <String, MvtLayer>{};
  final t = _Pb(bytes, 0, bytes.length);
  while (t.more) {
    final k = t.varint();
    if (k >> 3 != 3) {
      t.skip(k & 7);
      continue;
    }
    final l = t.sub();
    var name = '', extent = 4096;
    final keys = <String>[], vals = <Object>[], feats = <_Pb>[];
    while (l.more) {
      final k = l.varint();
      switch (k >> 3) {
        case 1:
          name = l.str();
        case 2:
          feats.add(l.sub());
        case 3:
          keys.add(l.str());
        case 4:
          final v = l.sub();
          Object o = '';
          while (v.more) {
            final k = v.varint();
            switch (k >> 3) {
              case 1:
                o = v.str();
              case 2:
                o = ByteData.sublistView(v.b, v.p, v.p + 4).getFloat32(0, Endian.little);
                v.p += 4;
              case 3:
                o = ByteData.sublistView(v.b, v.p, v.p + 8).getFloat64(0, Endian.little);
                v.p += 8;
              case 4 || 5:
                o = v.varint();
              case 6:
                final n = v.varint();
                o = (n >> 1) ^ -(n & 1);
              case 7:
                o = v.varint() != 0;
              default:
                v.skip(k & 7);
            }
          }
          vals.add(o);
        case 5:
          extent = l.varint();
        default:
          l.skip(k & 7);
      }
    }
    if (only != null && !only.contains(name)) continue;
    out[name] = MvtLayer(name, extent, [for (final f in feats) _feature(f, keys, vals)]);
  }
  return out;
}

MvtFeature _feature(_Pb f, List<String> keys, List<Object> vals) {
  final tags = <String, Object>{};
  var type = 0;
  final parts = <Float32List>[];
  while (f.more) {
    final k = f.varint();
    switch (k >> 3) {
      case 2:
        final g = f.sub();
        while (g.more) {
          final a = g.varint(), b = g.varint();
          tags[keys[a]] = vals[b];
        }
      case 3:
        type = f.varint();
      case 4:
        final g = f.sub();
        var x = 0, y = 0;
        var cur = <double>[];
        void close() {
          if (cur.length >= 2) parts.add(Float32List.fromList(cur));
          cur = [];
        }

        int zz() {
          final n = g.varint();
          return (n >> 1) ^ -(n & 1);
        }

        while (g.more) {
          final c = g.varint(), id = c & 7, n = c >> 3;
          if (id == 1) {
            for (var i = 0; i < n; i++) {
              close();
              x += zz();
              y += zz();
              cur
                ..add(x.toDouble())
                ..add(y.toDouble());
            }
          } else if (id == 2) {
            for (var i = 0; i < n; i++) {
              x += zz();
              y += zz();
              cur
                ..add(x.toDouble())
                ..add(y.toDouble());
            }
          }
        }
        close();
      default:
        f.skip(k & 7);
    }
  }
  return MvtFeature(type, tags, parts);
}

/// Twice the signed area of a ring (positive: an outer ring, y down).
double ringArea(Float32List r) {
  var s = 0.0;
  for (var i = 0, j = r.length - 2; i < r.length; j = i, i += 2) {
    s += r[j] * r[i + 1] - r[i] * r[j + 1];
  }
  return s;
}
