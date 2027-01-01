import 'dart:typed_data';

/// Triangles of a polygon without holes (ear clipping); holes are joined to the outer ring first.
/// [rings]: the outer ring, then its holes, x, y, x, y…
(Float32List, List<int>) triangulate(List<Float32List> rings) {
  var poly = _open(rings.first);
  if (_area(poly) < 0) poly = _rev(poly);
  final holes = [
    for (final h in rings.skip(1))
      if (h.length >= 6) _area(_open(h)) > 0 ? _rev(_open(h)) : _open(h)
  ]..sort((a, b) => _maxX(b).compareTo(_maxX(a)));
  for (final h in holes) {
    poly = _bridge(poly, h);
  }
  final n = poly.length ~/ 2, tri = <int>[];
  final idx = [for (var i = 0; i < n; i++) i];
  double x(int i) => poly[i * 2];
  double y(int i) => poly[i * 2 + 1];
  double cross(int a, int b, int c) => (x(b) - x(a)) * (y(c) - y(a)) - (y(b) - y(a)) * (x(c) - x(a));
  var guard = 0;
  var i = 0;
  while (idx.length > 3 && guard < idx.length) {
    final m = idx.length, a = idx[(i + m - 1) % m], b = idx[i % m], c = idx[(i + 1) % m];
    final cr = cross(a, b, c);
    var ear = cr > 0;
    if (ear) {
      for (final p in idx) {
        if (p == a || p == b || p == c) continue;
        if ((x(p) == x(a) && y(p) == y(a)) || (x(p) == x(b) && y(p) == y(b)) || (x(p) == x(c) && y(p) == y(c))) continue;
        if (cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0) {
          ear = false;
          break;
        }
      }
    }
    if (ear || cr == 0) {
      if (ear) tri.addAll([a, b, c]);
      idx.removeAt(i % m);
      guard = 0;
      if (i >= idx.length) i = 0;
    } else {
      i = (i + 1) % m;
      guard++;
    }
  }
  if (idx.length == 3) tri.addAll(idx);
  return (Float32List.fromList(poly), tri);
}

List<double> _open(List<double> r) {
  final n = r.length;
  return n >= 4 && r[0] == r[n - 2] && r[1] == r[n - 1] ? r.sublist(0, n - 2) : r.toList();
}

double _area(List<double> r) {
  var s = 0.0;
  for (var i = 0, j = r.length - 2; i < r.length; j = i, i += 2) {
    s += r[j] * r[i + 1] - r[i] * r[j + 1];
  }
  return s;
}

List<double> _rev(List<double> r) => [
      for (var i = r.length - 2; i >= 0; i -= 2) ...[r[i], r[i + 1]]
    ];

double _maxX(List<double> r) {
  var m = -1e18;
  for (var i = 0; i < r.length; i += 2) {
    if (r[i] > m) m = r[i];
  }
  return m;
}

/// The hole joined to the outer ring by a cut to its nearest corner.
List<double> _bridge(List<double> o, List<double> h) {
  var hi = 0;
  for (var i = 0; i < h.length; i += 2) {
    if (h[i] > h[hi]) hi = i;
  }
  var oi = 0, best = double.infinity;
  for (var i = 0; i < o.length; i += 2) {
    if (o[i] < h[hi]) continue;
    final dx = o[i] - h[hi], dy = o[i + 1] - h[hi + 1], d = dx * dx + dy * dy;
    if (d < best) {
      best = d;
      oi = i;
    }
  }
  return [
    ...o.sublist(0, oi + 2),
    ...h.sublist(hi),
    ...h.sublist(0, hi + 2),
    o[oi],
    o[oi + 1],
    ...o.sublist(oi + 2),
  ];
}
