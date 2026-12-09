import 'dart:ui' as ui;
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../services/series_processor.dart';
import 'workout_chart.dart' show ViewRange, fmtPace;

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
  /// Track colouring: 'none', 'hr' or 'pace'.
  final String colorMode;
  final HrZones zones;
  final ValueChanged<String>? onColorMode;
  /// Wind at the start: where it comes from (degrees) and speed (m/s).
  final double? windFrom;
  final double? windSpeed;
  /// Fading trail behind the runner.
  final bool trail;
  /// Bubble with current HR and pace next to the runner.
  final bool bubble;
  /// Map keeps the runner in the middle.
  final bool followRunner;
  final ValueChanged<bool>? onFollowRunner;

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
    this.colorMode = 'none',
    this.zones = const HrZones(),
    this.onColorMode,
    this.windFrom,
    this.windSpeed,
    this.trail = true,
    this.bubble = false,
    this.followRunner = false,
    this.onFollowRunner,
  });

  @override
  State<TrackMap> createState() => _TrackMapState();
}

class _TrackMapState extends State<TrackMap> with TickerProviderStateMixin {
  // smooth camera: the map glides towards a target instead of jumping
  late final Ticker _camTicker = createTicker(_camStep);
  LatLng? _camTarget;

  void _glideTo(LatLng p) {
    _camTarget = p;
    if (!_camTicker.isActive) _camTicker.start();
  }

  void _camStep(Duration _) {
    final tgt = _camTarget;
    if (!mounted || !_ready || tgt == null) {
      _camTicker.stop();
      return;
    }
    final cam = _ctrl.camera;
    final c = cam.center;
    final dLat = tgt.latitude - c.latitude, dLon = tgt.longitude - c.longitude;
    // close enough (well under a pixel at this zoom): snap and stop
    final degPerPx = 360 / (256 * math.pow(2, cam.zoom));
    if (dLat.abs() < degPerPx * 0.3 && dLon.abs() < degPerPx * 0.3) {
      _ctrl.move(tgt, cam.zoom);
      _camTicker.stop();
      return;
    }
    const k = 0.16; // share of the remaining distance per frame
    _ctrl.move(LatLng(c.latitude + dLat * k, c.longitude + dLon * k), cam.zoom);
  }

  // runner marker: slides to the new cursor position, legs move while sliding
  late final AnimationController _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 110))
    ..addListener(() => setState(() {}));
  LatLng? _from, _to;

  @override
  void dispose() {
    _camTicker.dispose();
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
  double _lastBearing = 90;

  /// Direction from the track ~12 m behind to ~12 m ahead of the cursor; when
  /// standing still (GPS jitter) the last direction is kept.
  double _bearing() {
    final ct = widget.cursorT;
    if (ct == null) return _lastBearing;
    final s = widget.series;
    final i = s.indexNearTime(ct);
    final d0 = s.dist[i];
    int? a, b;
    for (var k = i; k >= 0 && k >= i - 120; k--) {
      if (s.lat[k] == null || s.lon[k] == null) continue;
      a = k;
      if (d0 - s.dist[k] >= 12) break;
    }
    for (var k = i; k < s.length && k <= i + 120; k++) {
      if (s.lat[k] == null || s.lon[k] == null) continue;
      b = k;
      if (s.dist[k] - d0 >= 12) break;
    }
    if (a == null || b == null || a == b) return _lastBearing;
    if ((s.dist[b] - s.dist[a]).abs() < 6) return _lastBearing;
    final dy = s.lat[b]! - s.lat[a]!;
    final dx = (s.lon[b]! - s.lon[a]!) * math.cos(s.lat[a]! * math.pi / 180);
    if (dx == 0 && dy == 0) return _lastBearing;
    return _lastBearing = (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
  }

  /// Everything the runner badge needs at the cursor.
  Widget _runner() {
    final s = widget.series;
    final ct = widget.cursorT ?? s.tMin;
    final i = s.indexNearTime(ct);
    final deg = _bearing();

    // what the runner is doing
    var mode = RunnerMode.run;
    if (ct <= s.tMin + 3) {
      mode = RunnerMode.warmup;
    } else if (ct >= s.tMax - 3) {
      mode = RunnerMode.cooldown;
    } else {
      for (final r in s.recoveries) {
        if (ct >= r.start && ct <= r.end) {
          mode = r.paused ? RunnerMode.sit : RunnerMode.drink;
          break;
        }
      }
      if (mode == RunnerMode.run) {
        final pace = s.paceMin[i], cad = s.cad[i];
        if ((pace.isFinite && pace > 9.5) || (!cad.isNaN && cad < 130)) mode = RunnerMode.walk;
      }
    }

    // lean: forward uphill, back downhill (grade over ±5 s)
    final ia = s.indexNearTime(ct - 5), ib = s.indexNearTime(ct + 5);
    final dd = s.dist[ib] - s.dist[ia];
    final grade = dd > 3 ? (s.ele[ib] - s.ele[ia]) / dd : 0.0;
    final lean = (grade * 3).clamp(-0.35, 0.35).toDouble();

    // circle colour: heart-rate zone
    final hr = s.hr[i];
    var zone = 0;
    if (!hr.isNaN) {
      final b = widget.zones.bands;
      for (var k = 0; k < b.length; k++) {
        if (hr >= b[k].low) zone = k;
      }
    }

    return RunnerMarker(
      mode: mode,
      bearing: deg,
      lean: lean,
      color: _ramp[zone.clamp(0, _ramp.length - 1)],
      cadence: s.cad[i].isNaN ? 160 : s.cad[i],
      moving: _anim.isAnimating,
    );
  }

  Widget _bubble() {
    final s = widget.series;
    final i = s.indexNearTime(widget.cursorT ?? s.tMin);
    final hr = s.hr[i], pace = s.paceMin[i];
    final dark = widget.dark;
    return Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: dark ? const Color(0xEE1F1F1F) : Colors.white.withOpacity(0.92),
          borderRadius: BorderRadius.circular(8),
          boxShadow: const [BoxShadow(blurRadius: 2, color: Colors.black26)],
        ),
        child: Text.rich(TextSpan(children: [
          TextSpan(
              text: fmtPace(pace),
              style: TextStyle(
                  color: dark ? const Color(0xFF64B5F6) : const Color(0xFF1565C0),
                  fontWeight: FontWeight.w800)),
          const TextSpan(text: '  '),
          TextSpan(
              text: hr.isNaN ? '–' : '♥${hr.round()}',
              style: TextStyle(
                  color: dark ? const Color(0xFFFF6B6B) : const Color(0xFFC62828),
                  fontWeight: FontWeight.w800)),
        ]), style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  /// Last ~25 s of the path, fading out behind the runner.
  List<Polyline> _trail() {
    final ct = widget.cursorT;
    if (!widget.trail || ct == null) return const [];
    final s = widget.series;
    final pts = <LatLng>[];
    for (var k = 0; k < _all.length; k++) {
      final t = s.t[_idx[k]];
      if (t >= ct - 25 && t <= ct) pts.add(_all[k]);
    }
    if (pts.length < 3) return const [];
    const parts = 5;
    final out = <Polyline>[];
    final base = widget.dark || widget.satellite ? Colors.white : const Color(0xFF263238);
    for (var k = 0; k < parts; k++) {
      final a = (pts.length * k / parts).floor();
      final b = math.min(pts.length, (pts.length * (k + 1) / parts).floor() + 1);
      if (b - a < 2) continue;
      out.add(Polyline(
        points: pts.sublist(a, b),
        color: base.withOpacity(0.15 + 0.75 * (k + 1) / parts),
        strokeWidth: 2 + 4.0 * (k + 1) / parts,
      ));
    }
    return out;
  }

  /// Small flags where laps begin, chequered flag at the finish.
  List<Marker> _flags() {
    final s = widget.series;
    final out = <Marker>[];
    LatLng? at(double t) {
      final i = s.indexNearTime(t);
      final la = s.lat[i], lo = s.lon[i];
      return (la == null || lo == null) ? null : LatLng(la, lo);
    }

    for (final l in s.laps.skip(1)) {
      final p = at(l.startSec);
      if (p == null) continue;
      out.add(Marker(
        point: p,
        width: 30,
        height: 30,
        alignment: const Alignment(0.6, -0.6),
        child: Stack(children: [
          const Icon(Icons.flag, size: 22, color: Color(0xFF455A64)),
          Positioned(
            left: 11,
            top: 2,
            child: Text('${l.index}',
                style: const TextStyle(fontSize: 8, color: Colors.white, fontWeight: FontWeight.w800)),
          ),
        ]),
      ));
    }
    final fin = at(s.tMax);
    if (fin != null) {
      out.add(Marker(
        point: fin,
        width: 30,
        height: 30,
        alignment: const Alignment(0.6, -0.6),
        child: const Icon(Icons.sports_score, size: 24, color: Colors.black87),
      ));
    }
    return out;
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
    if (old.cursorT != widget.cursorT) {
      _moveRunner();
      if (widget.followRunner) _scheduleCenterRunner();
    }
    if (old.fitToken != widget.fitToken) {
      _fitSegment();
    } else if (widget.follow &&
        !widget.followRunner &&
        !_selecting &&
        (old.segT0 != widget.segT0 || old.segT1 != widget.segT1)) {
      _scheduleFollow();
    }
  }

  // ---- follow the chart ------------------------------------------------------

  bool _followQueued = false;
  bool _centerQueued = false;

  void _scheduleCenterRunner() {
    if (_centerQueued) return;
    _centerQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _centerQueued = false;
      final p = _cursor();
      if (mounted && _ready && p != null) _glideTo(p);
    });
  }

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
      _glideTo(b.center);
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
            // the user moves the map: stop gliding
            onPositionChanged: (_, hasGesture) {
              if (hasGesture && _camTicker.isActive) {
                _camTicker.stop();
                _camTarget = null;
              }
            },
            onLongPress: (_, ll) => _onLongPress(ll),
          ),
          children: [
            sat
                ? TileLayer(
                    urlTemplate:
                        'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
                    userAgentPackageName: 'com.workout.viewer',
                    maxNativeZoom: 18,
                    panBuffer: 1,
                    tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
                  )
                : TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.workout.viewer',
                    maxNativeZoom: 19,
                    panBuffer: 1,
                    tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
                    tileBuilder: dark ? darkModeTileBuilder : null,
                  ),
            if (widget.colorMode == 'none')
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
              )
            else ...[
              // the selected stretch: wide halo under the coloured track
              if (seg.length >= 2)
                PolylineLayer(polylines: [
                  Polyline(
                    points: seg,
                    color: (dark || sat ? Colors.white : Colors.black).withOpacity(0.55),
                    strokeWidth: 11,
                  ),
                ]),
              // same list instance every frame: the layer can reuse its work
              PolylineLayer(polylines: _colored()),
            ],
            MarkerLayer(markers: _flags()),
            MarkerLayer(
              markers: [
                if (seg.isNotEmpty)
                  Marker(point: seg.first, width: 14, height: 14, child: _dot(Colors.black)),
                if (seg.length > 1)
                  Marker(point: seg.last, width: 14, height: 14, child: _dot(Colors.black)),
                if (cur != null)
                  Marker(point: cur, width: 50, height: 50, child: _runner()),
                if (cur != null && widget.bubble)
                  Marker(
                      point: cur,
                      width: 120,
                      height: 52,
                      alignment: Alignment.topCenter,
                      child: _bubble()),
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
              _btn(Icons.close, widget.onClose, const Color(0xFFE53935)),
              _btn(sat ? Icons.map : Icons.satellite_alt, widget.onToggleSatellite,
                  const Color(0xFF43A047)),
              _btn(_wholeShown ? Icons.zoom_in_map : Icons.zoom_out_map, () {
                if (_wholeShown) {
                  _fitSegment();
                } else {
                  _fitAll();
                }
                setState(() => _wholeShown = !_wholeShown);
              }, const Color(0xFF00897B)),
              if (widget.onColorMode != null)
                _btn(_modeIcon, () => widget.onColorMode!(_nextMode), switch (widget.colorMode) {
                  'hr' => const Color(0xFFE53935),
                  'pace' => const Color(0xFF1E88E5),
                  _ => const Color(0xFF8D6E63),
                }),
              if (widget.onFollowRunner != null)
                _btn(widget.followRunner ? Icons.gps_fixed : Icons.gps_not_fixed,
                    () => widget.onFollowRunner!(!widget.followRunner),
                    widget.followRunner ? const Color(0xFF1E88E5) : const Color(0xFF9E9E9E)),
            ],
          ),
        ),
        Positioned(left: 6, bottom: 16, child: _wind()),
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

  // ---- coloured track ---------------------------------------------------------

  static const _ramp = [
    Color(0xFF42A5F5), // Z1 / slow
    Color(0xFF66BB6A),
    Color(0xFFFFEE58),
    Color(0xFFFFA726),
    Color(0xFFEF5350), // Z5 / fast
  ];

  static Color _rampAt(double u) {
    final x = u.clamp(0.0, 1.0) * (_ramp.length - 1);
    final i = x.floor().clamp(0, _ramp.length - 2);
    return Color.lerp(_ramp[i], _ramp[i + 1], x - i)!;
  }

  /// 0..1 position on the colour ramp for series index [i].
  double? Function(int) _scale() {
    final s = widget.series;
    if (widget.colorMode == 'pace') {
      final fin = s.paceMin.where((v) => v.isFinite && v < 15).toList()..sort();
      if (fin.length < 10) return (_) => null;
      final fast = fin[(fin.length * 0.05).floor()], slow = fin[(fin.length * 0.95).floor()];
      return (i) {
        final v = s.paceMin[i];
        if (!v.isFinite) return null;
        return slow == fast ? 0.5 : 1 - (v - fast) / (slow - fast);
      };
    }
    // HR: zone middles sit on the five ramp colours, smooth in between
    final z = widget.zones;
    final mids = [
      z.z1Max - 8.0,
      (z.z1Max + z.z2Max) / 2,
      (z.z2Max + z.z3Max) / 2,
      (z.z3Max + z.z4Max) / 2,
      z.z4Max + 8.0,
    ];
    return (i) {
      final v = s.hr[i];
      if (v.isNaN) return null;
      if (v <= mids.first) return 0;
      for (var k = 0; k < 4; k++) {
        if (v <= mids[k + 1]) return (k + (v - mids[k]) / (mids[k + 1] - mids[k])) / 4;
      }
      return 1;
    };
  }

  List<Polyline>? _coloredCache;
  Object? _coloredKey;

  /// Coloured track, rebuilt only when the workout, mode or zones change
  /// (not on every runner step: that made the chart lag).
  List<Polyline> _colored() {
    final key = Object.hash(widget.series, widget.colorMode, widget.zones.bands.map((b) => b.low).join(','));
    if (key == _coloredKey && _coloredCache != null) return _coloredCache!;
    _coloredKey = key;
    return _coloredCache = _buildColored();
  }

  /// Few long polylines instead of hundreds of short ones: colours are
  /// rounded to 10 steps and neighbours of the same colour are merged, and
  /// the points are thinned to ~1 per 4 m. Much lighter to draw each frame.
  List<Polyline> _buildColored() {
    if (widget.colorMode == 'none' || _all.length < 2) return const [];
    final f = _scale();
    // thin: keep a point every ~4 m of track
    final keep = <int>[0];
    for (var k = 1; k < _all.length - 1; k++) {
      if (_dM(_all[keep.last], _all[k]) >= 4) keep.add(k);
    }
    keep.add(_all.length - 1);
    // colour level (0..9) of a point
    int? level(int k) {
      final i = _idx[k];
      final u = f(i);
      return u == null ? null : (u * 9).round();
    }

    final out = <Polyline>[];
    var pts = <LatLng>[_all[keep.first]];
    int? cur = level(keep.first);
    Color colOf(int? l) => l == null ? Colors.grey : _rampAt(l / 9);
    for (var n = 1; n < keep.length; n++) {
      final k = keep[n];
      final l = level(k);
      pts.add(_all[k]);
      if (l != cur && pts.length >= 6) {
        out.add(Polyline(points: pts, color: colOf(cur), strokeWidth: 4.5));
        pts = <LatLng>[_all[k]];
        cur = l;
      }
    }
    if (pts.length >= 2) out.add(Polyline(points: pts, color: colOf(cur), strokeWidth: 4.5));
    return out;
  }

  String get _nextMode => switch (widget.colorMode) {
        'none' => 'hr',
        'hr' => 'pace',
        _ => 'none',
      };

  IconData get _modeIcon => switch (widget.colorMode) {
        'hr' => Icons.favorite,
        'pace' => Icons.timer_outlined,
        _ => Icons.timeline,
      };

  Widget _wind() {
    final from = widget.windFrom, sp = widget.windSpeed;
    if (from == null || sp == null) return const SizedBox.shrink();
    final dark = widget.dark;
    final blue = dark ? const Color(0xFF81D4FA) : const Color(0xFF0277BD);
    final txt = dark ? const Color(0xFFE8E6E3) : Colors.black87;
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
      decoration: BoxDecoration(
        color: dark ? const Color(0xEE1F1F1F) : Colors.white.withOpacity(0.9),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.air, size: 18, color: blue),
        const SizedBox(width: 4),
        // "wind from NW, 3.2 m/s" with an arrow showing where it blows to
        Text('${tr('Ветер', 'Wind')} ${_compass(from)} ',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: txt)),
        Transform.rotate(
          angle: (from + 180) * math.pi / 180,
          child: Icon(Icons.arrow_upward, size: 16, color: blue),
        ),
        Text(' ${sp.toStringAsFixed(sp < 10 ? 1 : 0).replaceAll('.', Lang.code.value == 'en' ? '.' : ',')} ${tr('м/с', 'm/s')}',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: txt)),
      ]),
    );
  }

  /// Where the wind comes from: С, СВ, … (N, NE, … in other languages).
  static String _compass(double deg) {
    const names = {
      'ru': ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'],
      'en': ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'],
      'de': ['N', 'NO', 'O', 'SO', 'S', 'SW', 'W', 'NW'],
      'ro': ['N', 'NE', 'E', 'SE', 'S', 'SV', 'V', 'NV'],
    };
    final n = names[Lang.code.value] ?? names['en']!;
    return n[(((deg % 360) + 22.5) ~/ 45) % 8];
  }

  Widget _dot(Color c) => Container(
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
        ),
      );

  bool _wholeShown = false;

  Widget _btn(IconData i, VoidCallback? f, Color c) => Padding(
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
                child: Icon(i, size: 20, color: c)),
          ),
        ),
      );
}

enum RunnerMode { run, walk, warmup, cooldown, drink, sit }

/// The runner badge: pose by what is going on, legs in step with the cadence
/// while moving, lean on slopes, circle in the heart-rate zone colour.
class RunnerMarker extends StatefulWidget {
  final RunnerMode mode;
  final double bearing; // degrees from north
  final double lean; // radians, + forward
  final Color color;
  final double cadence; // steps per minute
  final bool moving;

  const RunnerMarker({
    super.key,
    required this.mode,
    required this.bearing,
    required this.lean,
    required this.color,
    required this.cadence,
    required this.moving,
  });

  @override
  State<RunnerMarker> createState() => _RunnerMarkerState();
}

class _RunnerMarkerState extends State<RunnerMarker> {
  Timer? _timer;
  int _frame = 0;

  static const _frames = {
    RunnerMode.run: [Icons.directions_run, Icons.directions_walk],
    RunnerMode.walk: [Icons.directions_walk, Icons.man],
    // warm-up: squats (standing / squashed down), see _pose
    RunnerMode.warmup: [Icons.accessibility_new, Icons.accessibility_new],
    // cool-down: side stretches (bend left / bend right), see _pose
    RunnerMode.cooldown: [Icons.accessibility, Icons.accessibility],
    RunnerMode.drink: [Icons.circle], // drawn by _LyingPainter
    RunnerMode.sit: [Icons.airline_seat_recline_normal],
  };

  Duration? get _period {
    switch (widget.mode) {
      case RunnerMode.warmup:
        return const Duration(milliseconds: 550);
      case RunnerMode.cooldown:
        return const Duration(milliseconds: 1100);
      case RunnerMode.run:
      case RunnerMode.walk:
        if (!widget.moving) return null;
        // one frame per step
        final spm = widget.cadence.clamp(60, 220);
        return Duration(milliseconds: (60000 / spm).round());
      default:
        return null;
    }
  }

  void _restart() {
    _timer?.cancel();
    _timer = null;
    final p = _period;
    if (p != null) {
      _timer = Timer.periodic(p, (_) {
        if (mounted) setState(() => _frame++);
      });
    } else {
      _frame = 0;
    }
  }

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(covariant RunnerMarker old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode || old.moving != widget.moving ||
        (old.cadence - widget.cadence).abs() > 8) {
      _restart();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Squat = squash the figure down; stretch = bend to one side and back.
  Widget _pose(Widget icon, bool directional) {
    final odd = _frame.isOdd;
    switch (widget.mode) {
      case RunnerMode.warmup:
        return Transform(
          alignment: Alignment.bottomCenter,
          transform: Matrix4.diagonal3Values(odd ? 1.15 : 1, odd ? 0.62 : 1, 1),
          child: icon,
        );
      case RunnerMode.cooldown:
        return Transform.rotate(
          alignment: Alignment.bottomCenter,
          angle: odd ? 0.35 : -0.35,
          child: icon,
        );
      default:
        return Transform.rotate(angle: directional ? widget.lean : 0, child: icon);
    }
  }

  @override
  Widget build(BuildContext context) {
    final frames = _frames[widget.mode]!;
    final icon = frames[_frame % frames.length];
    final directional = widget.mode == RunnerMode.run || widget.mode == RunnerMode.walk;
    final west = widget.bearing > 180;
    return Stack(alignment: Alignment.center, children: [
      Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
        ),
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(directional && west ? -1 : 1, 1, 1),
          child: widget.mode == RunnerMode.drink
              ? const CustomPaint(size: Size(22, 22), painter: _LyingPainter())
              : _pose(Icon(icon, size: 19, color: Colors.black87), directional),
        ),
      ),
      if (directional)
        Transform.rotate(
          angle: widget.bearing * math.pi / 180,
          child: const Align(
            alignment: Alignment.topCenter,
            child: Icon(Icons.navigation, size: 13, color: Colors.white,
                shadows: [Shadow(blurRadius: 2, color: Colors.black87)]),
          ),
        ),
    ]);
  }
}


/// A man lying on his back, hands behind the head, one leg crossed over the
/// raised knee of the other.
class _LyingPainter extends CustomPainter {
  const _LyingPainter();

  @override
  void paint(Canvas c, Size sz) {
    final w = sz.width, h = sz.height;
    final p = Paint()
      ..color = Colors.black87
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final y = h * 0.66; // ground line of the body
    final head = Offset(w * 0.16, y - h * 0.08);
    c.drawCircle(head, h * 0.11, Paint()..color = Colors.black87);
    final hip = Offset(w * 0.58, y);
    // body
    c.drawLine(Offset(w * 0.27, y), hip, p);
    // arm folded behind the head
    c.drawPath(
        ui.Path()
          ..moveTo(w * 0.34, y)
          ..lineTo(w * 0.24, y - h * 0.24)
          ..lineTo(w * 0.10, y - h * 0.20),
        p);
    // bent leg: knee up, foot on the ground
    final knee = Offset(w * 0.74, y - h * 0.30);
    c.drawPath(
        ui.Path()
          ..moveTo(hip.dx, hip.dy)
          ..lineTo(knee.dx, knee.dy)
          ..lineTo(w * 0.86, y),
        p);
    // crossed leg resting over the knee
    c.drawPath(
        ui.Path()
          ..moveTo(hip.dx, hip.dy)
          ..lineTo(knee.dx + w * 0.02, knee.dy - h * 0.02)
          ..lineTo(w * 0.95, knee.dy - h * 0.12),
        p);
  }

  @override
  bool shouldRepaint(covariant _LyingPainter old) => false;
}
