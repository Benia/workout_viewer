import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/series_processor.dart';
import 'workout_chart.dart' show ViewRange;
import '../l10n.dart';

/// Map of the track: whole route thin, the selected segment bold,
/// a marker at the cursor. [fitToken] change => re-fit to the segment.
class TrackMap extends StatefulWidget {
  final ProcessedSeries series;
  final double segT0;
  final double segT1;
  final double? cursorT;
  final int fitToken;
  final bool satellite;
  final VoidCallback? onToggleSatellite;
  final VoidCallback? onClose;
  final String? title;
  final ValueChanged<double>? onPickTime;
  /// Long press + drag on the map selects a stretch of the track.
  final ValueChanged<ViewRange>? onSelect;
  final VoidCallback? onSelectEnd;
  /// Keep the segment in view while the chart is scrolled.
  final bool follow;
  final bool dark;

  const TrackMap({
    super.key,
    required this.series,
    required this.segT0,
    required this.segT1,
    this.cursorT,
    this.fitToken = 0,
    this.satellite = true,
    this.onToggleSatellite,
    this.onClose,
    this.title,
    this.onPickTime,
    this.onSelect,
    this.onSelectEnd,
    this.follow = true,
    this.dark = false,
  });

  @override
  State<TrackMap> createState() => _TrackMapState();
}

class _TrackMapState extends State<TrackMap> with SingleTickerProviderStateMixin {
  // runner marker: slides to the new cursor position, legs move while sliding
  late final AnimationController _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 500))
    ..addListener(() => setState(() {}));
  LatLng? _from, _to;

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  LatLng? _shown() {
    final a = _from, b = _to;
    if (b == null) return null;
    if (a == null || !_anim.isAnimating) return b;
    final u = Curves.easeOut.transform(_anim.value);
    return LatLng(a.latitude + (b.latitude - a.latitude) * u,
        a.longitude + (b.longitude - a.longitude) * u);
  }

  void _moveRunner() {
    final next = _cursor();
    if (next == null) {
      _to = null;
      return;
    }
    final cur = _shown();
    _from = cur;
    _to = next;
    if (cur != null && _dM(cur, next) < 600) {
      _anim.forward(from: 0);
    } else {
      _anim.value = 1;
    }
  }

  /// Direction of running at the cursor, degrees clockwise from north.
  double _bearing() {
    final ct = widget.cursorT;
    if (ct == null) return 90;
    final s = widget.series;
    final i = s.indexNearTime(ct);
    int? a, b;
    for (var k = i; k >= 0 && k >= i - 8; k--) {
      if (s.lat[k] != null) a = k;
    }
    for (var k = i; k < s.length && k <= i + 8; k++) {
      if (s.lat[k] != null) b = k;
    }
    if (a == null || b == null || a == b) return 90;
    final dy = s.lat[b]! - s.lat[a]!;
    final dx = (s.lon[b]! - s.lon[a]!) * math.cos(s.lat[i]! * math.pi / 180);
    return (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
  }

  Widget _runner() {
    final deg = _bearing();
    final west = deg > 180;
    final legs = _anim.isAnimating && (DateTime.now().millisecondsSinceEpoch ~/ 130).isOdd;
    return Stack(alignment: Alignment.center, children: [
      // direction arrow around the badge
      Transform.rotate(
        angle: deg * math.pi / 180,
        child: const Align(
          alignment: Alignment.topCenter,
          child: Icon(Icons.navigation, size: 14, color: Color(0xFFFFC107)),
        ),
      ),
      Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: const Color(0xFFFFC107),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
        ),
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(west ? -1 : 1, 1, 1),
          child: Icon(legs ? Icons.directions_walk : Icons.directions_run,
              size: 18, color: Colors.black87),
        ),
      ),
    ]);
  }
  final _ctrl = MapController();
  bool _ready = false;
  late List<LatLng> _all;
  late List<int> _idx; // series index of each _all point

  @override
  void initState() {
    super.initState();
    _buildAll();
    _to = _cursor();
  }

  @override
  void didUpdateWidget(covariant TrackMap old) {
    super.didUpdateWidget(old);
    if (old.series != widget.series) _buildAll();
    if (old.cursorT != widget.cursorT) _moveRunner();
    if (old.fitToken != widget.fitToken) {
      _fitSegment();
    } else if (widget.follow &&
        !_selecting &&
        (old.segT0 != widget.segT0 || old.segT1 != widget.segT1)) {
      _scheduleFollow();
    }
  }

  // ---- follow the chart ------------------------------------------------------

  bool _followQueued = false;

  void _scheduleFollow() {
    if (_followQueued) return;
    _followQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followQueued = false;
      if (mounted) _follow();
    });
  }

  /// Pan (or zoom out) only when the segment leaves the visible map.
  void _follow() {
    if (!_ready) return;
    final seg = _segment();
    if (seg.length < 2) return;
    final b = LatLngBounds.fromPoints(seg);
    final cam = _ctrl.camera;
    final vis = cam.visibleBounds;
    if (vis.containsBounds(b)) return;
    final fitsW = (b.east - b.west) < (vis.east - vis.west) * 0.9;
    final fitsH = (b.north - b.south) < (vis.north - vis.south) * 0.9;
    if (fitsW && fitsH) {
      _ctrl.move(b.center, cam.zoom);
    } else {
      _ctrl.fitCamera(CameraFit.bounds(
          bounds: b, padding: const EdgeInsets.all(30), maxZoom: 18));
    }
  }

  // ---- long press + drag selection ---------------------------------------------

  bool _selecting = false;
  double _selA = 0;
  double _selB = 0;

  double _dM(LatLng a, LatLng b) {
    final cosLat = math.cos(a.latitude * math.pi / 180);
    final dy = (a.latitude - b.latitude) * 111320;
    final dx = (a.longitude - b.longitude) * 111320 * cosLat;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// Track time near [ll]: among points within 40 m the one closest in time
  /// to [refT] (the loop is run several times); otherwise the nearest point.
  double? _timeNear(LatLng ll, double refT) {
    final s = widget.series;
    var best = -1, near = -1;
    var bestDt = double.infinity, nearD = double.infinity;
    for (var k = 0; k < _all.length; k++) {
      final d = _dM(ll, _all[k]);
      if (d < nearD) {
        nearD = d;
        near = k;
      }
      if (d <= 40) {
        final dt = (s.t[_idx[k]] - refT).abs();
        if (dt < bestDt) {
          bestDt = dt;
          best = k;
        }
      }
    }
    final k = best >= 0 ? best : near;
    return k < 0 ? null : s.t[_idx[k]];
  }

  void _onLongPress(LatLng ll) {
    if (widget.onSelect == null) return;
    final ref = widget.cursorT ?? (widget.segT0 + widget.segT1) / 2;
    final t = _timeNear(ll, ref);
    if (t == null) return;
    _selecting = true;
    _selA = t;
    _selB = t;
    widget.onSelect!(ViewRange(t, t));
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_selecting || !_ready) return;
    final ll = _ctrl.camera.pointToLatLng(math.Point(e.localPosition.dx, e.localPosition.dy));
    final t = _timeNear(ll, _selB);
    if (t == null) return;
    _selB = t;
    widget.onSelect!(ViewRange(math.min(_selA, _selB), math.max(_selA, _selB)));
  }

  void _onPointerUp() {
    if (!_selecting) return;
    _selecting = false;
    widget.onSelectEnd?.call();
  }

  void _buildAll() {
    _all = [];
    _idx = [];
    final s = widget.series;
    for (var i = 0; i < s.length; i++) {
      final la = s.lat[i], lo = s.lon[i];
      if (la != null && lo != null) {
        _all.add(LatLng(la, lo));
        _idx.add(i);
      }
    }
  }

  List<LatLng> _segment() {
    final s = widget.series;
    final out = <LatLng>[];
    for (var k = 0; k < _all.length; k++) {
      final t = s.t[_idx[k]];
      if (t >= widget.segT0 && t <= widget.segT1) out.add(_all[k]);
    }
    return out;
  }

  void _fitSegment() {
    if (!_ready) return;
    final seg = _segment();
    final pts = seg.length >= 2 ? seg : _all;
    if (pts.length < 2) return;
    _ctrl.fitCamera(CameraFit.bounds(
      bounds: LatLngBounds.fromPoints(pts),
      padding: const EdgeInsets.all(30),
      maxZoom: 18,
    ));
  }

  void _fitAll() {
    if (!_ready || _all.length < 2) return;
    _ctrl.fitCamera(CameraFit.bounds(
      bounds: LatLngBounds.fromPoints(_all),
      padding: const EdgeInsets.all(24),
      maxZoom: 18,
    ));
  }

  /// Tap on the map -> nearest track point; prefer the highlighted segment,
  /// then (laps repeat the same loop) the pass closest in time to the cursor.
  void _pick(LatLng ll) {
    final cb = widget.onPickTime;
    if (cb == null || _all.isEmpty) return;
    final s = widget.series;
    final cosLat = math.cos(ll.latitude * math.pi / 180);
    double dM(LatLng p) {
      final dy = (p.latitude - ll.latitude) * 111320;
      final dx = (p.longitude - ll.longitude) * 111320 * cosLat;
      return math.sqrt(dx * dx + dy * dy);
    }

    var best = -1;
    var bestD = double.infinity;
    for (var k = 0; k < _all.length; k++) {
      final t = s.t[_idx[k]];
      if (t < widget.segT0 || t > widget.segT1) continue;
      final d = dM(_all[k]);
      if (d < bestD) {
        bestD = d;
        best = k;
      }
    }
    if (best < 0 || bestD > 40) {
      final ref = widget.cursorT ?? (widget.segT0 + widget.segT1) / 2;
      var nearD = double.infinity;
      var nearK = -1;
      var bestDt = double.infinity;
      best = -1;
      for (var k = 0; k < _all.length; k++) {
        final d = dM(_all[k]);
        if (d < nearD) {
          nearD = d;
          nearK = k;
        }
        if (d <= 40) {
          final dt = (s.t[_idx[k]] - ref).abs();
          if (dt < bestDt) {
            bestDt = dt;
            best = k;
          }
        }
      }
      if (best < 0) best = nearK;
    }
    if (best >= 0) cb(s.t[_idx[best]]);
  }

  LatLng? _cursor() {
    final ct = widget.cursorT;
    if (ct == null) return null;
    final s = widget.series;
    final i = s.indexNearTime(ct);
    final la = s.lat[i], lo = s.lon[i];
    if (la == null || lo == null) return null;
    return LatLng(la, lo);
  }

  @override
  Widget build(BuildContext context) {
    if (_all.isEmpty) {
      return Container(
        color: Colors.black12,
        alignment: Alignment.center,
        child: Text(tr('Нет GPS в файле', 'No GPS in file'), style: const TextStyle(color: Colors.black54)),
      );
    }
    final seg = _segment();
    final cur = _shown();
    final dark = widget.dark;
    final sat = widget.satellite;

    return Stack(
      children: [
        Listener(
          onPointerMove: _onPointerMove,
          onPointerUp: (_) => _onPointerUp(),
          onPointerCancel: (_) => _onPointerUp(),
          child: FlutterMap(
          mapController: _ctrl,
          options: MapOptions(
            initialCameraFit: CameraFit.bounds(
              bounds: LatLngBounds.fromPoints(seg.length >= 2 ? seg : _all),
              padding: const EdgeInsets.all(30),
              maxZoom: 18,
            ),
            maxZoom: 19,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () => _ready = true,
            onTap: (_, ll) => _pick(ll),
            onLongPress: (_, ll) => _onLongPress(ll),
          ),
          children: [
            sat
                ? TileLayer(
                    urlTemplate:
                        'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
                    userAgentPackageName: 'com.workout.viewer',
                    maxNativeZoom: 18,
                  )
                : TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.workout.viewer',
                    maxNativeZoom: 19,
                    tileBuilder: dark ? darkModeTileBuilder : null,
                  ),
            PolylineLayer(
              polylines: [
                Polyline(
                  points: _all,
                  color: sat ? Colors.white.withOpacity(0.7) : const Color(0x991565C0),
                  strokeWidth: 2.5,
                ),
                if (seg.length >= 2)
                  Polyline(
                    points: seg,
                    color: const Color(0xFFE53935),
                    strokeWidth: 5,
                    borderColor: Colors.white,
                    borderStrokeWidth: 1.5,
                  ),
              ],
            ),
            MarkerLayer(
              markers: [
                if (seg.isNotEmpty)
                  Marker(point: seg.first, width: 14, height: 14, child: _dot(Colors.green)),
                if (seg.length > 1)
                  Marker(point: seg.last, width: 14, height: 14, child: _dot(Colors.black)),
                if (cur != null)
                  Marker(point: cur, width: 46, height: 46, child: _runner()),
              ],
            ),
          ],
        ),
        ),
        Positioned(
          left: 6,
          top: 6,
          child: Row(
            children: [
              if (widget.title != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: dark ? const Color(0xEE1F1F1F) : Colors.white.withOpacity(0.9),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(widget.title!,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: dark ? const Color(0xFFE8E6E3) : Colors.black87)),
                ),
            ],
          ),
        ),
        Positioned(
          right: 4,
          top: 4,
          child: Column(
            children: [
              _btn(Icons.close, widget.onClose),
              _btn(sat ? Icons.map : Icons.satellite_alt, widget.onToggleSatellite),
              _btn(Icons.center_focus_strong, _fitSegment),
              _btn(Icons.zoom_out_map, _fitAll),
            ],
          ),
        ),
        Positioned(
          right: 4,
          bottom: 2,
          child: Text(
            sat ? '© Esri World Imagery' : '© OpenStreetMap',
            style: TextStyle(
                fontSize: 9, color: (sat || widget.dark) ? Colors.white70 : Colors.black54),
          ),
        ),
      ],
    );
  }

  Widget _dot(Color c) => Container(
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
        ),
      );

  Widget _btn(IconData i, VoidCallback? f) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Material(
          color: widget.dark ? const Color(0xEE2A2A2A) : Colors.white.withOpacity(0.92),
          shape: const CircleBorder(),
          elevation: 2,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: f,
            child: Padding(
                padding: const EdgeInsets.all(7),
                child: Icon(i,
                    size: 20, color: widget.dark ? const Color(0xFFE8E6E3) : Colors.black87)),
          ),
        ),
      );
}
