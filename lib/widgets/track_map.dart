import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/series_processor.dart';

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
  });

  @override
  State<TrackMap> createState() => _TrackMapState();
}

class _TrackMapState extends State<TrackMap> {
  final _ctrl = MapController();
  bool _ready = false;
  late List<LatLng> _all;
  late List<int> _idx; // series index of each _all point

  @override
  void initState() {
    super.initState();
    _buildAll();
  }

  @override
  void didUpdateWidget(covariant TrackMap old) {
    super.didUpdateWidget(old);
    if (old.series != widget.series) _buildAll();
    if (old.fitToken != widget.fitToken) _fitSegment();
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
        child: const Text('Нет GPS в файле', style: TextStyle(color: Colors.black54)),
      );
    }
    final seg = _segment();
    final cur = _cursor();
    final sat = widget.satellite;

    return Stack(
      children: [
        FlutterMap(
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
                  Marker(point: cur, width: 24, height: 24, child: _dot(const Color(0xFFFFC107))),
              ],
            ),
          ],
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
                    color: Colors.white.withOpacity(0.9),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(widget.title!,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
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
                fontSize: 9, color: sat ? Colors.white70 : Colors.black54),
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
          color: Colors.white.withOpacity(0.92),
          shape: const CircleBorder(),
          elevation: 2,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: f,
            child: Padding(padding: const EdgeInsets.all(7), child: Icon(i, size: 20)),
          ),
        ),
      );
}
