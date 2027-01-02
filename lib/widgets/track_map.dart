import 'dart:ui' as ui;
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../flavor.dart';
import '../l10n.dart';
import 'lap_flag.dart';
import '../map/tiles.dart';
import '../map/view.dart';
import 'map3d.dart';
import '../models/hr_zones.dart';
import '../services/rival.dart';
import '../services/series_processor.dart';
import 'night_map.dart';
import 'track_layer.dart';
import 'vol.dart';
import 'wind.dart';
import 'workout_chart.dart' show ViewRange, fmtPace, paceUnit, speedMax;

/// Map of the track: whole route thin, the selected segment bold,
/// a marker at the cursor. [fitToken] change => re-fit to the segment.
class TrackMap extends StatefulWidget {
  final ProcessedSeries series;
  final double segT0;
  final double segT1;
  /// Picked laps apart from each other: only these stretches are marked.
  final List<ViewRange> marks;

  /// Loops are compared: only the stretches are in colour, the rest of the way is a thin grey line.
  final bool loops;
  final double? cursorT;
  final int fitToken;
  final bool satellite;
  final bool bare; // for a picture: without the buttons and the dials
  final VoidCallback? onToggleSatellite;

  /// The map with houses, turned and tilted with two fingers (Premium).
  final bool map3d;
  final VoidCallback? onToggle3d;
  final VoidCallback? on3dFail;

  /// Lab: our own drawing of the ordinary map instead of the pictures of OpenStreetMap.
  final bool ownMap;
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
  final Widget? loopChip; // the number of the loop the runner is in: in his plate

  /// An older workout on a stretch of this one: a second runner, [rivalDay] over it.
  final Rival? rival;
  final String rivalDay;
  /// Map keeps the runner in the middle.
  final bool followRunner;

  /// Chart and map scale follow each other: a chart zoom fits the visible stretch into the map,
  /// a map zoom reports the part of the route on screen through [onMapRange].
  final bool syncZoom;

  /// In the loops: the part of a loop on the stretched chart; null: the whole of it is there.
  final ViewRange? focus;
  final void Function(double t0, double t1)? onMapRange;

  /// Runner figure, bubble and playback marker (a Premium feature in the Play build).
  final bool showRunner;

  /// A woman runs: braid on the figure.
  final bool female;

  /// A ride: the figure is a cyclist.
  final bool bike;
  final bool run; // a run: the track is coloured by the pace zones
  final ValueChanged<bool>? onFollowRunner;
  final ValueChanged<bool>? onSyncZoom;

  /// Lap flags on the map (off by default; toggled from the data line).
  final bool lapFlags;

  /// Bumped when the phone is shaken during playback: the runner flips.
  final int flipToken;

  /// Start of the workout (for day / night).
  final DateTime? start;

  /// Playback speed (1 when not playing): the runner's legs speed up with it.
  final double playRate;

  const TrackMap({
    super.key,
    required this.series,
    required this.segT0,
    required this.segT1,
    this.marks = const [],
    this.loops = false,
    this.cursorT,
    this.fitToken = 0,
    this.satellite = true,
    this.bare = false,
    this.onToggleSatellite,
    this.map3d = false,
    this.onToggle3d,
    this.on3dFail,
    this.ownMap = false,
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
    this.loopChip,
    this.rival,
    this.rivalDay = '',
    this.followRunner = false,
    this.syncZoom = false,
    this.focus,
    this.onMapRange,
    this.showRunner = true,
    this.female = false,
    this.run = false,
    this.bike = false,
    this.onFollowRunner,
    this.onSyncZoom,
    this.lapFlags = false,
    this.flipToken = 0,
    this.start,
    this.playRate = 1,
  });

  @override
  State<TrackMap> createState() => _TrackMapState();
}

class _TrackMapState extends State<TrackMap> with TickerProviderStateMixin {
  // smooth camera: the map glides towards a target instead of jumping
  late final Ticker _camTicker = createTicker(_camStep);
  LatLng? _camTarget;

  double? _camZoom; // zoom the camera glides to (null: keep the zoom it has)
  Duration _camLast = Duration.zero;

  /// Glide the camera to [p] (and to [zoom], if given) instead of jumping: the map moves
  /// smoothly even when the target changes several times a second.
  void _glideTo(LatLng p, {double? zoom}) {
    _camTarget = p;
    if (zoom != null) _camZoom = zoom;
    if (!_camTicker.isActive) {
      _camLast = Duration.zero;
      _camTicker.start();
    }
  }

  void _stopGlide() {
    _camTarget = null;
    _camZoom = null;
    if (_camTicker.isActive) _camTicker.stop();
  }

  void _camStep(Duration el) {
    final tgt = _camTarget;
    if (!mounted || !_ready || tgt == null) {
      _camTicker.stop();
      return;
    }
    final dtMs = _camLast == Duration.zero ? 16.0 : (el - _camLast).inMicroseconds / 1000.0;
    _camLast = el;
    // the same share of the gap every millisecond, whatever the frame rate (~0.3 s to settle)
    final k = 1 - math.exp(-dtMs.clamp(0.0, 100.0) / 100.0);
    final cam = _ctrl.camera;
    final c = cam.center;
    final zt = _camZoom ?? cam.zoom;
    final dLat = tgt.latitude - c.latitude, dLon = tgt.longitude - c.longitude;
    final dZ = zt - cam.zoom;
    // zooming out (the stretch would leave the screen) goes briskly; zooming in eases in
    // slowly, so bends of the route do not make the map breathe
    final kz = 1 - math.exp(-dtMs.clamp(0.0, 100.0) / (dZ < 0 ? 90.0 : 300.0));
    // close enough (well under a pixel, at the edge of the map too): snap and stop. A coarser
    // step of the zoom showed as a twitch every half a second while the chart went slowly
    final degPerPx = 360 / (256 * math.pow(2, cam.zoom));
    if (dLat.abs() < degPerPx * 0.3 && dLon.abs() < degPerPx * 0.3 && dZ.abs() < 0.0003) {
      _ctrl.move(tgt, zt);
      _stopGlide();
      return;
    }
    _ctrl.move(LatLng(c.latitude + dLat * k, c.longitude + dLon * k), cam.zoom + dZ * kz);
  }

  // runner marker: follows the cursor every frame, closing ~1-e^(-dt/60ms) of the gap
  // (no restarted tweens, so no jerks; the lag stays near 60 ms); legs move while it slides
  late final Ticker _runTicker = createTicker(_runStep);
  LatLng? _pos, _to;
  Duration _lastTick = Duration.zero;
  static const _tauMs = 70.0;
  DateTime _lastMoved = DateTime.fromMillisecondsSinceEpoch(0);

  /// Legs run while the cursor has moved lately (a short hold, so a frame without a step does
  /// not make the figure stop and start again).
  bool get _runnerMoving => DateTime.now().difference(_lastMoved).inMilliseconds < 350;

  @override
  void dispose() {
    _camTicker.dispose();
    _runTicker.dispose();
    _syncTimer?.cancel();
    _confetti.dispose();
    _pose.dispose();
    _pictures?.dispose();
    super.dispose();
  }

  LatLng? _shown() => _pos ?? _to;

  void _runStep(Duration el) {
    final dtMs = _lastTick == Duration.zero ? 16.0 : (el - _lastTick).inMicroseconds / 1000.0;
    _lastTick = el;
    final p = _pos, t = _to;
    if (p == null || t == null) {
      _runTicker.stop();
      return;
    }
    final k = 1 - math.exp(-dtMs.clamp(0.0, 100.0) / _tauMs);
    _pos = LatLng(p.latitude + (t.latitude - p.latitude) * k, p.longitude + (t.longitude - p.longitude) * k);
    // idle for a while and arrived: rest the ticker
    if (!_runnerMoving && _dM(_pos!, t) < 0.05) {
      _pos = t;
      _runTicker.stop();
    }
    if (mounted) setState(() {});
  }

  void _moveRunner() {
    final next = _cursor();
    if (next == null) {
      _to = null;
      _pos = null;
      if (_runTicker.isActive) _runTicker.stop();
      return;
    }
    final prev = _to;
    _to = next;
    final cur = _pos;
    if (cur == null || _dM(cur, next) >= 600) {
      _pos = next; // a jump (new workout, tap far away): no slide
      if (_runTicker.isActive) _runTicker.stop();
      return;
    }
    if (prev == null || _dM(prev, next) > 0.005) _lastMoved = DateTime.now();
    if (!_runTicker.isActive) {
      _lastTick = Duration.zero;
      _runTicker.start();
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
  Widget _runner([MapCam? tilted]) {
    final s = widget.series;
    final ct = widget.cursorT ?? s.tMin;
    final i = s.indexNearTime(ct);
    final deg = _bearing();

    // what the runner is doing
    var mode = RunnerMode.run;
    if (ct <= s.tMin + 1) {
      // standing at the start: the warm-up loop (the runner sets off once the cursor moves)
      mode = RunnerMode.warmup;
    } else if (ct >= s.tMax - 3) {
      mode = RunnerMode.cooldown;
    } else {
      for (final r in s.recoveries) {
        if (ct >= r.start && ct <= r.end) {
          // short stop: hands on hips; 2 min or longer: half-lying
          mode = r.end - r.start >= 120 ? RunnerMode.lounge : RunnerMode.rest;
          break;
        }
      }
      if (mode == RunnerMode.run) {
        final pace = s.paceMin[i];
        if (pace.isFinite && pace > 10) mode = RunnerMode.walk; // slower than 10:00 /km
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
      // spread the user's 3..7 zones over the five ramp colours
      final n = widget.zones.count;
      zone = (widget.zones.zoneOf(hr) * (_ramp.length - 1) / math.max(1, n - 1)).round();
    }

    // after dusk / before dawn: a head torch
    final la = s.lat[i], lo = s.lon[i];
    final st = widget.start;
    final night = st != null &&
        la != null &&
        lo != null &&
        _sunAltitude(st.toUtc().add(Duration(milliseconds: (ct * 1000).round())), la, lo) < -4;
    // marathon finish: confetti once when the runner gets there
    final km = s.dist.isEmpty ? 0.0 : s.dist.last;
    if (km >= 42195) {
      if (ct >= s.tMax - 2 && !_confettiShown) {
        _confettiShown = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _confetti.forward(from: 0);
        });
      } else if (ct < s.tMax - 60) {
        _confettiShown = false;
      }
    }
    return RunnerMarker(
      mode: mode,
      bearing: tilted?.course(deg) ?? deg,
      lean: lean,
      color: _ramp[zone.clamp(0, _ramp.length - 1)],
      cadence: s.cad[i].isNaN ? 160 : s.cad[i],
      moving: _runnerMoving,
      lamp: night,
      female: widget.female,
      bike: widget.bike,
      flipToken: widget.flipToken,
      rate: widget.playRate,
    );
  }

  /// Speedometer under the clock, on the clock's own backing. The dial is split into the
  /// pace zones in fixed colours, proportional to their speed range; the red needle glides.
  static const _zoneTones = [
    Color(0xFF29B6F6),
    Color(0xFF43A047),
    Color(0xFFC0CA33),
    Color(0xFFFFA000),
    Color(0xFFE53935),
  ];

  /// Dial bands as (from, to, colour), 0 = left end of the dial, 1 = right end.
  List<(double, double, Color)> _dialBands() {
    if (widget.bike) {
      // a ride: no pace zones, five even bands over 0–80 km/h
      return [for (var k = 0; k < 5; k++) (k / 5, (k + 1) / 5, _zoneTones[k])];
    }
    double f(double kmh) => ((kmh.clamp(5.0, 20.0) - 5) / 15).toDouble();
    final z = widget.zones;
    final bounds = z.paceBoundsSec; // slowest first, s/km
    final n = z.paceCount;
    final out = <(double, double, Color)>[];
    var lo = 0.0;
    for (var k = 0; k < n; k++) {
      final hi = k < bounds.length && bounds[k] > 0 ? f(3600 / bounds[k]) : 1.0;
      if (hi > lo) out.add((lo, hi, zoneColorOf(_zoneTones, k, n)));
      lo = math.max(lo, hi);
    }
    if (lo < 1) out.add((lo, 1.0, zoneColorOf(_zoneTones, n - 1, n)));
    return out;
  }

  /// Wide enough for the widest figure with its unit in the phone's font size
  /// ("88,8 км/ч" was cut), and the same for every figure, so the box does not twitch.
  double _speedoW() {
    final tp = TextPainter(
      text: TextSpan(
          text: '${widget.bike ? '88.8' : '88:88'} ${paceUnit()}',
          style: DefaultTextStyle.of(context)
              .style
              .merge(const TextStyle(fontSize: 10, fontWeight: FontWeight.w800))),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return math.max(59.0, tp.width.ceilToDouble() + 10);
  }

  Widget _speedo() {
    final s = widget.series;
    final ct = widget.cursorT ?? s.tMin;
    final pace = s.paceMin[s.indexNearTime(ct)];
    final ok = pace.isFinite && pace > 0;
    final kmh = ok ? 60 / pace : 0.0;
    final double frac = widget.bike
        ? (kmh / speedMax).clamp(0.0, 1.0).toDouble()
        : ((kmh.clamp(5.0, 20.0) - 5) / 15).toDouble();
    final bands = _dialBands();
    return Tooltip(
      message: widget.bike ? tr('Скорость', 'Speed') : tr('Зоны темпа', 'Pace zones'),
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 2),
      child: Container(
      width: _speedoW(),
      padding: const EdgeInsets.fromLTRB(3, 3, 3, 2),
      decoration: VolDeco.key(widget.dark).r(6).a(0.82),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TweenAnimationBuilder<double>(
          tween: Tween(end: frac),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          builder: (_, f, __) => SizedBox(
            width: 53,
            height: 28,
            child: CustomPaint(painter: _SpeedoPainter(f, bands, _ink)),
          ),
        ),
        Text(ok ? '${fmtPace(pace)} ${paceUnit()}' : '–',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: _ink)),
      ]),
    ));
  }

  /// The runner of the older workout: where it was after as many seconds on the stretch.
  (LatLng, Widget)? _ghost([MapCam? cam]) {
    final r = widget.rival, t = widget.cursorT;
    if (r == null || widget.loops || !r.at(t)) return null;
    final (p, to, pace) = r.ghost(t!);
    final course = _course(p, to), moving = pace.isFinite && pace < 30, walk = pace > 10;
    return (
      p,
      RunnerMarker(
          mode: !moving ? RunnerMode.rest : (walk && !widget.bike ? RunnerMode.walk : RunnerMode.run),
          bearing: cam?.course(course) ?? course,
          lean: 0,
          color: const Color(0xFF8E7CC3),
          cadence: walk ? 110 : 160,
          moving: moving,
          bike: widget.bike)
    );
  }

  Widget _ghostDay() => Align(
        alignment: Alignment.topCenter,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: VolDeco.key(widget.dark).r(8).a(.82),
          child: Text(widget.rivalDay,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: widget.dark ? const Color(0xFFC9BCF0) : const Color(0xFF5E4B99))),
        ),
      );

  Widget _bubble() {
    final s = widget.series;
    final i = s.indexNearTime(widget.cursorT ?? s.tMin);
    final hr = s.hr[i], pace = s.paceMin[i];
    final dark = widget.dark;
    return Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: VolDeco.key(widget.dark).r(8).a(0.82),
        child: Text.rich(TextSpan(children: [
          if (widget.loopChip case final c?)
            WidgetSpan(alignment: PlaceholderAlignment.middle, child: Padding(padding: const EdgeInsets.only(right: 6), child: c)),
          TextSpan(
              text: fmtPace(pace),
              style: TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w800)),
          const TextSpan(text: '  '),
          TextSpan(
              text: hr.isNaN ? '–' : '♥${hr.round()}',
              style: TextStyle(
                  color: _hrInk,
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
  List<Marker>? _flagsCache;
  Object? _flagsSeries;
  bool? _flagsLaps;

  List<Marker> _flags() {
    final hit = _flagsCache;
    if (hit != null && identical(_flagsSeries, widget.series) && _flagsLaps == widget.lapFlags) return hit;
    _flagsSeries = widget.series;
    _flagsLaps = widget.lapFlags;
    return _flagsCache = _buildFlags();
  }

  List<Marker> _buildFlags() {
    final s = widget.series;
    final out = <Marker>[];
    LatLng? at(double t) {
      final i = s.indexNearTime(t);
      final la = s.lat[i], lo = s.lon[i];
      return (la == null || lo == null) ? null : LatLng(la, lo);
    }

    for (final l in widget.lapFlags ? s.laps.skip(1) : const <LapStats>[]) {
      final p = at(l.startSec);
      if (p == null) continue;
      out.add(Marker(
        point: p,
        width: 30,
        height: 30,
        alignment: const Alignment(0.6, -0.6),
        child: LapFlag(l.index),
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
      // half marathon / marathon: a medal at the finish
      final km = s.dist.isEmpty ? 0.0 : s.dist.last;
      if (km >= 21097.5) {
        out.add(Marker(
          point: fin,
          width: 30,
          height: 30,
          alignment: const Alignment(-0.9, -0.2),
          child: const ShadeIcon(Icons.military_tech,
              size: 26, color: Color(0xFFFFB300), shade: Colors.black54, blur: 2),
        ));
      }
    }
    return out;
  }

  var _ctrl = MapController();

  // ---- the 3D map: it has its own camera, here is only what to show ------------
  final _k3 = GlobalKey<Map3DState>();
  final _pose = ValueNotifier<MapCam?>(null);
  int _go = 0, _turn = 0;
  MapPictures? _pictures;
  bool _pictures3 = false;

  /// The ready pictures of the ground: fewer and sharper for the ordinary map, more for 3D.
  MapPictures _ground(bool d3) {
    if (_pictures != null && _pictures3 == d3) return _pictures!;
    final old = _pictures;
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    _pictures3 = d3;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return _pictures = d3 ? MapPictures(math.min(dpr, 2), 64) : MapPictures(dpr * 1.19, 40);
  }

  /// Where the map goes when the chart is moved: places of the track on both sides of the runner and
  /// the zoom that will fit the stretch round each of them ([zoom]: this one, in 3D).
  List<(double, double, double)> _ahead([double? zoom]) {
    final s = widget.series, room = widget.segT1 - widget.segT0, mid = widget.cursorT ?? (widget.segT0 + widget.segT1) / 2;
    if (zoom == null && !_ready || !widget.syncZoom || widget.loops || room <= 0 || s.t.isEmpty) return const [];
    final key = (s, mid, room, zoom ?? _ctrl.camera.size);
    if (key == _aheadKey) return _aheadWas;
    final out = <(double, double, double)>[];
    for (var k = 1; k <= 15; k++) {
      for (final t in [mid + room * k / 3, mid - room * k / 3]) {
        if (t < s.t.first || t > s.t.last) continue;
        final at = _pointAt(t);
        if (at == null) continue;
        if (zoom != null) {
          out.add((MapCam.xOf(at.longitude), MapCam.yOf(at.latitude), zoom));
          continue;
        }
        final part = [for (var i = -8; i <= 8; i++) _pointAt(t + room * i / 16)].whereType<LatLng>().toList();
        final cam = CameraFit.bounds(bounds: LatLngBounds.fromPoints(part), padding: _fitPad, maxZoom: 19).fit(_ctrl.camera);
        out.add((MapCam.xOf(at.longitude), MapCam.yOf(at.latitude), cam.zoom));
      }
    }
    _aheadKey = key;
    return _aheadWas = out;
  }

  Object? _aheadKey;
  List<(double, double, double)> _aheadWas = const [];

  /// The same widths and colours as on the ordinary map.
  /// All the loops are off: nothing is chosen on the map.
  bool get _noLoop => widget.loops && widget.marks.isEmpty;

  /// Colour and width of the thin line of the whole way; null: the whole way is in its own colours.
  (Color, double)? _thin(bool sat) => widget.loops
      ? (sat ? Colors.white.withOpacity(.5) : (widget.dark ? Colors.white : Colors.black).withOpacity(.28), 1.6)
      : widget.colorMode != 'none'
          ? null
          : (
              sat
                  ? Colors.white.withOpacity(0.7)
                  : widget.dark
                      ? const Color(0xFF64B5F6) // as the pace on the chart
                      : const Color(0xFF1565C0),
              2.5
            );

  MapTrack _track3() {
    final plain = widget.colorMode == 'none', dark = widget.dark, seg = _segment();
    final shape = plain ? _redShape() : _colorShape();
    return MapTrack(
        shape,
        MapCam.xOf(_all.first.longitude),
        MapCam.yOf(_all.first.latitude),
        _thin(false),
        _stretches(seg),
        plain ? 5 : 4.5,
        plain ? 6.5 : 4.5 + 2 * 1.5,
        plain || dark ? Colors.white : const Color(0xFF616161));
  }

  Widget _map3d() => Map3D(
        key: _k3,
        dark: widget.dark,
        pictures: _ground(true),
        track: _track3,
        ahead: () => _ahead(_pose.value?.zoom),
        stretch: _goal(),
        whole: _all,
        aim: widget.loops && !widget.followRunner ? null : _cursor(),
        go: _go,
        turn: _turn,
        view: _pose,
        over: _over3,
        onTap: _pick,
        onHold: _onLongPress,
        onHoldMove: _selectTo,
        onHoldEnd: _onPointerUp,
        onMoved: () => _userMoved = true,
        onSeen: (on) {
          if (widget.syncZoom && !_selecting) _emitSeen(on);
        },
        onFail: () => widget.on3dFail?.call(),
      );

  /// Flags, ends of the stretch and the runner, where they are on the tilted map.
  List<Widget> _over3(MapCam cam) {
    Widget? put(LatLng p, double w, double h, Alignment a, Widget child) {
      final q = cam.point(MapCam.xOf(p.longitude), MapCam.yOf(p.latitude))?.$1;
      if (q == null || !(Offset.zero & cam.size).inflate(60).contains(q)) return null;
      // as flutter_map places its markers
      return Positioned(
          left: q.dx - w + .5 * w * (a.x + 1), top: q.dy - h + .5 * h * (a.y + 1), width: w, height: h, child: child);
    }

    final seg = _segment(), cur = _shown(), ghost = _ghost(cam);
    Widget end(LatLng p, double course) =>
        put(p, 18, 18, Alignment.center,
            Transform.rotate(angle: cam.course(course) * math.pi / 180, child: const CustomPaint(painter: _EndMark()))) ??
        const SizedBox.shrink();
    return [
      for (final m in _flags())
        if (put(m.point, m.width, m.height, m.alignment ?? Alignment.center, m.child) case final w?) w,
      if (seg.length > 1 && !_noLoop) end(seg.first, _course(seg.first, seg[math.min(4, seg.length - 1)])),
      if (seg.length > 1 && !_noLoop) end(seg.last, _course(seg[math.max(0, seg.length - 5)], seg.last)),
      if (ghost != null) ...[
        if (put(ghost.$1, 50, 50, Alignment.center, ghost.$2) case final w?) w,
        if (put(ghost.$1, 120, 52, Alignment.topCenter, _ghostDay()) case final w?) w,
      ],
      if (cur != null && widget.showRunner) ...[
        if (put(cur, 50, 50, Alignment.center, _runner(cam)) case final w?) w,
        if (widget.bubble)
          if (put(cur, 170, 52, Alignment.topCenter, _bubble()) case final w?) w,
      ],
    ];
  }

  /// The compass: seen while the map is turned, a tap turns it north again.
  Widget _compass() => ValueListenableBuilder<MapCam?>(
        valueListenable: _pose,
        builder: (_, v, __) {
          final b = ((v?.bearing ?? 0) + 540) % 360 - 180;
          if (b.abs() < 1) return const SizedBox.shrink();
          return _round(
            () => _k3.currentState?.north(),
            Transform.rotate(
                angle: -b * math.pi / 180,
                child: CustomPaint(size: const Size.square(34), painter: _Needle(widget.dark))),
          );
        },
      );

  bool _ready = false;
  bool _userMoved = false; // the person moved the map by hand: no more automatic fitting on start
  DateTime _openedAt = DateTime.now();
  Size? _lastSize;

  /// Room the buttons and labels take at the map's edges: the stretch is fitted inside the rest.
  static const _fitPad = EdgeInsets.fromLTRB(28, 34, 52, 28);
  late final AnimationController _confetti =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))
        ..addListener(() => setState(() {}));
  bool _confettiShown = false;

  /// Sun height above the horizon, degrees (NOAA-style approximation).
  static double _sunAltitude(DateTime utc, double lat, double lon) {
    final d = utc.millisecondsSinceEpoch / 86400000.0 + 2440587.5 - 2451545.0;
    double rad(double x) => x * math.pi / 180;
    final g = rad((357.529 + 0.98560028 * d) % 360);
    final q = (280.459 + 0.98564736 * d) % 360;
    final l = rad(q + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g));
    final e = rad(23.439 - 0.00000036 * d);
    final ra = math.atan2(math.cos(e) * math.sin(l), math.cos(l));
    final dec = math.asin(math.sin(e) * math.sin(l));
    final gmst = (18.697374558 + 24.06570982441908 * d) % 24;
    final ha = rad(gmst * 15 + lon) - ra;
    final alt = math.asin(math.sin(rad(lat)) * math.sin(dec) +
        math.cos(rad(lat)) * math.cos(dec) * math.cos(ha));
    return alt * 180 / math.pi;
  }
  late List<LatLng> _all;
  late List<int> _idx; // series index of each _all point

  @override
  void initState() {
    super.initState();
    _buildAll();
    _to = _cursor();
    _pos = _to;
  }

  @override
  void didUpdateWidget(covariant TrackMap old) {
    super.didUpdateWidget(old);
    if (old.series != widget.series) {
      _buildAll();
      _userMoved = false; // a new workout: fit it again
      _openedAt = DateTime.now();
      if (widget.map3d) _fitSegment();
    }
    if (old.map3d != widget.map3d) {
      // the other map starts anew, on the stretch
      _stopGlide();
      _ready = false;
      _ctrl = MapController();
      _userMoved = false;
      _openedAt = DateTime.now();
      _wholeShown = false;
      _pose.value = null;
    }
    if (old.cursorT != widget.cursorT) {
      _moveRunner();
      if (widget.followRunner && widget.showRunner) _scheduleCenterRunner();
    }
    // the button pressed: centre at once
    final pinned = widget.followRunner && !old.followRunner;
    if (pinned) _scheduleCenterRunner();
    // free (no runner figure): keep the moving stretch in the middle
    if (widget.followRunner &&
        !widget.showRunner &&
        (old.segT0 != widget.segT0 || old.segT1 != widget.segT1)) {
      _scheduleCenterRunner();
    }
    final was = old.focus, now = widget.focus;
    final segMoved = old.segT0 != widget.segT0 ||
        old.segT1 != widget.segT1 ||
        // the loops: another part of them on the chart, or the chain has just been put on
        old.loops &&
            widget.loops &&
            widget.syncZoom &&
            (!old.syncZoom || was?.t0 != now?.t0 || was?.t1 != now?.t1);
    if (widget.map3d) {
      final zoom = segMoved && widget.syncZoom && !_selecting && DateTime.now().isAfter(_suppressFitUntil);
      _go = (zoom || pinned || old.cursorT != widget.cursorT && widget.followRunner ? 1 : 0) +
          (zoom ? 2 : 0) +
          (zoom && widget.loops && !widget.followRunner ? 4 : 0);
      if (_go != 0) _turn++;
    }
    if (old.fitToken != widget.fitToken) {
      _fitSegment();
    } else if (segMoved && !_selecting && DateTime.now().isBefore(_suppressFitUntil)) {
      // the chart moved because the map asked it to: leave the map as the user set it
    } else if (segMoved && !_selecting && widget.syncZoom) {
      _scheduleSync(); // zoom to the visible stretch (also while the map follows the runner)
    } else if (widget.follow && !widget.followRunner && !_selecting && segMoved) {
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
      if (!mounted || !_ready) return;
      LatLng? p = widget.showRunner ? _cursor() : null;
      if (p == null) {
        final seg = _segment();
        if (seg.length >= 2) p = LatLngBounds.fromPoints(seg).center;
      }
      if (p != null) _glideTo(p);
    });
  }

  DateTime _suppressFitUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _syncTimer;

  /// Chart -> map: a few times a second the zoom that fits the visible stretch is worked out;
  /// the map follows it when it differs by more than ~0.12 of a zoom level (so panning the chart
  /// does not make the map breathe, and a slow pinch is not missed); otherwise it only pans.
  // bounds of the stretch, kept while the stretch list is the same instance
  LatLngBounds? _segBounds;
  Object? _segBoundsOf;
  bool _syncQueued = false;

  void _scheduleSync() {
    // once per screen frame: the target moves as smoothly as the chart does
    if (_syncQueued) return;
    _syncQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncQueued = false;
      if (!mounted || !_ready) return;
      final seg = _goal();
      if (seg.length < 2) return;
      if (!identical(_segBoundsOf, seg) || _segBounds == null) {
        _segBounds = LatLngBounds.fromPoints(seg);
        _segBoundsOf = seg;
      }
      final b = _segBounds!;
      final cam = CameraFit.bounds(bounds: b, padding: _fitPad, maxZoom: 19).fit(_ctrl.camera);
      final zNow = _camZoom ?? _ctrl.camera.zoom;
      // the stretch always fits the screen: the zoom follows the fitting zoom continuously
      // (no 0.05 steps, they showed as small jumps); see _camStep for how fast it goes
      final double? z = (cam.zoom - zNow).abs() > 0.0002 ? cam.zoom : null;
      if (widget.followRunner) {
        final c = (widget.showRunner ? _cursor() : null) ?? b.center;
        _glideTo(c, zoom: z);
      } else if (z != null) {
        _glideTo(cam.center, zoom: z);
      } else if (widget.loops) {
        _glideTo(cam.center);
      } else {
        _follow();
      }
    });
  }

  // map -> chart: after the user has zoomed the map, the chart shows the part of the route on screen
  int _pointers = 0;
  bool _gesture = false;
  double _zoomAtDown = 0;

  void _ptrDown() {
    _stopGlide();
    if (_pointers == 0) {
      _gesture = false;
      if (_ready) _zoomAtDown = _ctrl.camera.zoom;
    }
    _pointers++;
  }

  void _ptrUp() {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers > 0 || !_ready || !_gesture) return;
    if (!widget.syncZoom || widget.onMapRange == null || _selecting) return;
    if ((_ctrl.camera.zoom - _zoomAtDown).abs() < 0.05) return;
    // let the pinch / fling settle first
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted && _pointers == 0) _emitMapRange();
    });
  }

  bool _liveQueued = false;

  void _scheduleLiveRange() {
    if (_liveQueued || !widget.syncZoom || widget.onMapRange == null || _selecting) return;
    if ((_ctrl.camera.zoom - _zoomAtDown).abs() < 0.05) return; // panning only: the chart stays
    _liveQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _liveQueued = false;
      if (mounted && _pointers > 0) _emitMapRange();
    });
  }

  /// The stretch of the route inside the map view (the pass that holds the cursor, else the one
  /// nearest to the chart window); short excursions out of view are bridged.
  void _emitMapRange() {
    final cb = widget.onMapRange;
    if (cb == null || !_ready || _all.length < 2) return;
    _emitSeen(_ctrl.camera.visibleBounds.contains);
  }

  void _emitSeen(bool Function(LatLng p) on) {
    final s = widget.series;
    final runs = <(double, double)>[];
    int? start;
    var last = -1;
    for (var k = 0; k < _all.length; k++) {
      if (on(_all[k])) {
        start ??= k;
        last = k;
      } else if (start != null && k - last > 15) {
        runs.add((s.t[_idx[start]], s.t[_idx[last]]));
        start = null;
      }
    }
    if (start != null) runs.add((s.t[_idx[start]], s.t[_idx[last]]));
    _emitPass(runs);
  }

  void _emitPass(List<(double, double)> runs) {
    final cb = widget.onMapRange;
    if (cb == null) return;
    runs.removeWhere((r) => r.$2 - r.$1 < 20);
    if (runs.isEmpty) return;
    final ct = widget.cursorT;
    (double, double)? pick;
    if (ct != null) {
      for (final r in runs) {
        if (ct >= r.$1 && ct <= r.$2) pick = r;
      }
    }
    if (pick == null) {
      final mid = (widget.segT0 + widget.segT1) / 2;
      var best = double.infinity;
      for (final r in runs) {
        final d = mid < r.$1 ? r.$1 - mid : (mid > r.$2 ? mid - r.$2 : 0.0);
        if (d < best) {
          best = d;
          pick = r;
        }
      }
    }
    if (pick == null) return;
    _suppressFitUntil = DateTime.now().add(const Duration(milliseconds: 1500));
    cb(pick.$1, pick.$2);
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
    if (!_userMoved && DateTime.now().difference(_openedAt).inMilliseconds < 2500) {
      // the chart is still settling after opening: keep the whole stretch in view
      _fitSegment();
      return;
    }
    final cam = _ctrl.camera;
    final vis = cam.visibleBounds;
    if (vis.containsBounds(b)) return;
    final fitsW = (b.east - b.west) < (vis.east - vis.west) * 0.9;
    final fitsH = (b.north - b.south) < (vis.north - vis.south) * 0.9;
    if (fitsW && fitsH) {
      _glideTo(b.center);
    } else {
      _ctrl.fitCamera(CameraFit.bounds(bounds: b, padding: _fitPad, maxZoom: 19));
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
    _selectTo(_ctrl.camera.pointToLatLng(math.Point(e.localPosition.dx, e.localPosition.dy)));
  }

  void _selectTo(LatLng ll) {
    if (!_selecting) return;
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

  // The same list instance until the stretch changes: the polyline layers can reuse their work
  // (a new list every frame made the map redraw the whole track 60 times a second).
  List<LatLng>? _segCache;
  Object? _segSeries;
  double _segC0 = double.nan, _segC1 = double.nan;

  List<LatLng> _segment() {
    final s = widget.series;
    final hit = _segCache;
    if (hit != null && identical(_segSeries, s) && _segC0 == widget.segT0 && _segC1 == widget.segT1) {
      return hit;
    }
    // points run in time order: find the ends by halving instead of scanning the whole
    // track on every frame of playback
    int first(double t) {
      var lo = 0, hi = _all.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (s.t[_idx[mid]] < t) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    final a = first(widget.segT0);
    var e = first(widget.segT1);
    while (e < _all.length && s.t[_idx[e]] <= widget.segT1) {
      e++;
    }
    // the ends at the exact moments, between two GPS points (as the runner): the stretch
    // and its end ticks glide instead of jumping from point to point
    final p0 = _pointAt(widget.segT0), p1 = _pointAt(widget.segT1);
    final out = <LatLng>[
      if (p0 != null) p0,
      if (a < e) ..._all.sublist(a, e),
      if (p1 != null) p1,
    ];
    if (out.length < 2) out.clear();
    _segSeries = s;
    _segC0 = widget.segT0;
    _segC1 = widget.segT1;
    return _segCache = out;
  }

  /// What the map is to show: the stretch; while the chain is on and the loops are stretched on the
  /// chart, the part of a loop that is there.
  List<LatLng> _goal() {
    final f = widget.focus, s = widget.series;
    if (f == null || !widget.loops || !widget.syncZoom) return _segment();
    final key = (s, f.t0, f.t1);
    if (key != _goalKey) {
      _goalKey = key;
      _goalWas = [for (var i = 0; i <= 40; i++) _pointAt(f.t0 + (f.t1 - f.t0) * i / 40)].whereType<LatLng>().toList();
    }
    return _goalWas.length < 2 ? _segment() : _goalWas;
  }

  Object? _goalKey;
  List<LatLng> _goalWas = const [];

  void _fitSegment() {
    if (widget.map3d) {
      // after the new stretch has gone to the map
      WidgetsBinding.instance.addPostFrameCallback((_) => _k3.currentState?.fit(false));
      return;
    }
    if (!_ready) return;
    final seg = _goal();
    final pts = seg.length >= 2 ? seg : _all;
    if (pts.length < 2) return;
    _ctrl.fitCamera(CameraFit.bounds(
      bounds: LatLngBounds.fromPoints(pts),
      padding: _fitPad,
      maxZoom: 19,
    ));
  }

  void _fitAll() {
    if (widget.map3d) {
      _k3.currentState?.fit(true);
      return;
    }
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
    return _pointAt(ct);
  }

  /// Position at time [ct]: on the line between the two recorded points around it.
  LatLng? _pointAt(double ct) {
    final s = widget.series;
    if (s.t.isEmpty) return null;
    // between two recorded points: a point on the line between them by time (snapping to the
    // nearest point made the figure stand still and then jump once a second)
    final j = s.lowerBound(ct);
    if (j > 0 && j < s.t.length) {
      final t0 = s.t[j - 1], t1 = s.t[j];
      final a0 = s.lat[j - 1], o0 = s.lon[j - 1], a1 = s.lat[j], o1 = s.lon[j];
      if (a0 != null && o0 != null && a1 != null && o1 != null && t1 > t0 && t1 - t0 <= 15) {
        final f = ((ct - t0) / (t1 - t0)).clamp(0.0, 1.0);
        return LatLng(a0 + (a1 - a0) * f, o0 + (o1 - o0) * f);
      }
    }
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
    final cur = _shown(), ghost = widget.map3d ? null : _ghost();
    final dark = widget.dark;
    final d3 = widget.map3d;
    final sat = widget.satellite && !d3;

    return LayoutBuilder(builder: (context, box) {
    // the map changes size (it opens, the panels below settle, the screen turns): fit the stretch again
    final size = box.biggest;
    _room(size.height);
    if (_lastSize != size) {
      final first = _lastSize == null;
      _lastSize = size;
      if (!first && !_userMoved) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_userMoved && !(d3 && _selecting)) _fitSegment();
        });
      }
    }
    return Stack(
      children: [
        if (d3)
          Positioned.fill(child: _map3d())
        else
        Listener(
          onPointerDown: (_) => _ptrDown(),
          onPointerMove: _onPointerMove,
          onPointerUp: (_) {
            _ptrUp();
            _onPointerUp();
          },
          onPointerCancel: (_) {
            _ptrUp();
            _onPointerUp();
          },
          child: FlutterMap(
          mapController: _ctrl,
          options: MapOptions(
            backgroundColor: dark && !sat ? nightMapGround : const Color(0xFFE0E0E0),
            initialCameraFit: CameraFit.bounds(
              bounds: LatLngBounds.fromPoints(seg.length >= 2 ? seg : _all),
              padding: _fitPad,
              maxZoom: 18,
            ),
            maxZoom: 19,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () {
              _ready = true;
              // the map may still be changing size when it is created: fit again once it has settled
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_userMoved) _fitSegment();
              });
              Future.delayed(const Duration(milliseconds: 450), () {
                if (mounted && !_userMoved) _fitSegment();
              });
            },
            onTap: (_, ll) => _pick(ll),
            // the user moves the map: stop gliding
            onPositionChanged: (_, hasGesture) {
              if (hasGesture) {
                _userMoved = true;
                _gesture = true;
              }
              if (hasGesture && _camTicker.isActive) {
                _stopGlide();
                _camTarget = null;
              }
              // pinching the map: the chart follows while the fingers move, not only after
              if (hasGesture && _pointers > 0) _scheduleLiveRange();
            },
            onLongPress: (_, ll) => _onLongPress(ll),
          ),
          children: [
            if (_esri && sat) ...[
              // satellite: World Imagery tiles + place labels on top
              TileLayer(
                key: const ValueKey('esri-imagery'),
                urlTemplate:
                    'https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}?token=$_arcgisKey',
                userAgentPackageName: 'app.runkee',
                maxNativeZoom: 19,
                panBuffer: 1,
                tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
              ),
              TileLayer(
                key: const ValueKey('esri-imagery-labels'),
                urlTemplate: '$_esriBase/arcgis/imagery/labels/static/tile/{z}/{y}/{x}?token=$_arcgisKey',
                userAgentPackageName: 'app.runkee',
                tileSize: 512,
                zoomOffset: -1,
                maxNativeZoom: 19,
                panBuffer: 1,
                tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
              ),
            ] else if (_esri)
              // Esri static basemap tiles (licensed, Play build): 512 px tiles. By night the same
              // detailed map as by day, in other colours
              TileLayer(
                key: const ValueKey('esri-outdoor'),
                urlTemplate: '$_esriBase/arcgis/outdoor/static/tile/{z}/{y}/{x}?token=$_arcgisKey',
                userAgentPackageName: 'app.runkee',
                tileSize: 512,
                zoomOffset: -1,
                maxNativeZoom: 19,
                panBuffer: 1,
                tileBuilder: dark ? nightTile : null,
                tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
              )
            else if (sat)
              TileLayer(
                urlTemplate:
                    'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
                userAgentPackageName: 'com.workout.viewer',
                maxNativeZoom: 18,
                panBuffer: 1,
                tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
              )
            else if (widget.ownMap)
              OwnMapLayer(pictures: _ground(false), dark: dark, ahead: _ahead)
            else
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.workout.viewer',
                maxNativeZoom: 19,
                panBuffer: 1,
                tileBuilder: dark ? nightTile : null,
                tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 250)),
              ),
            if (widget.colorMode == 'none') ...[
              TrackLayer(
                  shape: _redShape(),
                  // the whole track, thin
                  thin: _thin(sat),
                  stretches: _stretches(seg),
                  width: 5,
                  contour: 6.5,
                  contourColor: Colors.white),
            ] else ...[
              // the selected stretch over the other passes of the same road, with a thin contour
              // like the rim of the red stretch (white at night and on the satellite, grey by day)
              TrackLayer(
                  shape: _colorShape(),
                  base: !widget.loops,
                  thin: _thin(sat),
                  stretches: _stretches(seg),
                  width: 4.5,
                  contour: 4.5 + 2 * 1.5,
                  contourColor: dark || sat ? Colors.white : const Color(0xFF616161)),
            ],
            MarkerLayer(markers: _flags()),
            MarkerLayer(
              markers: [
                if (seg.length > 1 && !_noLoop)
                  Marker(
                      point: seg.first,
                      width: 18,
                      height: 18,
                      child: Transform.rotate(
                          angle: _course(seg.first, seg[math.min(4, seg.length - 1)]) * math.pi / 180,
                          child: const CustomPaint(painter: _EndMark()))),
                if (seg.length > 1 && !_noLoop)
                  Marker(
                      point: seg.last,
                      width: 18,
                      height: 18,
                      child: Transform.rotate(
                          angle: _course(seg[math.max(0, seg.length - 5)], seg.last) * math.pi / 180,
                          child: const CustomPaint(painter: _EndMark()))),
                if (ghost != null) ...[
                  Marker(point: ghost.$1, width: 50, height: 50, child: ghost.$2),
                  Marker(point: ghost.$1, width: 120, height: 52, alignment: Alignment.topCenter, child: _ghostDay()),
                ],
                if (cur != null && widget.showRunner)
                  Marker(point: cur, width: 50, height: 50, child: _runner()),
                if (cur != null && widget.showRunner && widget.bubble)
                  Marker(
                      point: cur,
                      width: 170,
                      height: 52,
                      alignment: Alignment.topCenter,
                      child: _bubble()),
              ],
            ),
          ],
        ),
        ),
        if (!widget.bare)
        Positioned(
          left: 6,
          top: 6,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(
            children: [
              if (widget.title != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: VolDeco.key(widget.dark).r(6).a(0.82),
                  child: Text(widget.title!,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _ink)),
                ),
            ],
          ),
          if (widget.showRunner) ...[const SizedBox(height: 4), _speedo()],
        ]),
        ),
        if (!widget.bare)
        Positioned(
          right: 4,
          top: 4,
          child: _buttons(sat),
        ),
        // beside the "3D" button
        if (d3 && !widget.bare) Positioned(right: 4 + 34 + 6, top: 4 + (34 + _gap) * 5, child: _compass()),
        Positioned(
            left: 6,
            bottom: 16,
            child: d3
                ? ValueListenableBuilder<MapCam?>(
                    valueListenable: _pose, builder: (_, v, __) => _wind(v?.bearing ?? 0))
                : _wind()),
        if (_confetti.isAnimating)
          Positioned.fill(
              child: IgnorePointer(child: CustomPaint(painter: _ConfettiPainter(_confetti.value)))),
        if (_esri && !d3)
          _esriCredit(sat)
        else
        Positioned(
          right: _low ? 42 : 4,
          bottom: 2,
          child: Text(
            d3 || widget.ownMap && !sat
                ? 'OpenFreeMap © OpenMapTiles, OpenStreetMap'
                : sat
                    ? '© Esri World Imagery'
                    : '© OpenStreetMap',
            style: TextStyle(
                fontSize: 9, color: (sat || widget.dark) ? Colors.white70 : Colors.black54),
          ),
        ),
      ],
    );
    });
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
    if (widget.colorMode == 'pace' && widget.run) {
      // the person's own pace zones: a colour means the same pace on every map
      final b = widget.zones.paceBoundsSec;
      return (i) => s.paceMin[i].isFinite ? paceRamp(b, s.paceMin[i] * 60) : null;
    }
    if (widget.colorMode == 'pace') {
      // a ride or a walk: from the slowest to the fastest of this workout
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
    final up = widget.zones.uppers;
    final mids = [
      up.first - 8.0,
      for (var k = 1; k < up.length; k++) (up[k - 1] + up[k]) / 2,
      up.last + 8.0,
    ];
    final hr = fillShortGaps(s.hr, s.t);
    return (i) {
      final v = hr[i];
      if (v.isNaN) return null;
      if (v <= mids.first) return 0;
      final m = mids.length - 1;
      for (var k = 0; k < m; k++) {
        if (v <= mids[k + 1]) return (k + (v - mids[k]) / (mids[k + 1] - mids[k])) / m;
      }
      return 1;
    };
  }

  TrackShape? _red;
  Object? _redOf;

  /// The track in one piece of colour: the thin line and the red stretch over it.
  TrackShape _redShape() {
    if (_red != null && identical(_redOf, _all)) return _red!;
    _redOf = _all;
    return _red = TrackShape(_all.first)
      ..add(_all, [for (final i in _idx) widget.series.t[i]], const Color(0xFFE53935));
  }

  List<Stretch>? _stretchCache;
  Object? _stretchSeg, _stretchMarks;

  /// The stretches to show: the picked laps when there are several (in time order, a later one
  /// lies over an earlier one), else the segment.
  List<Stretch> _stretches(List<LatLng> seg) {
    final hit = _stretchCache;
    final marks = widget.marks;
    if (hit != null && identical(_stretchSeg, seg) && identical(_stretchMarks, marks)) return hit;
    _stretchSeg = seg;
    _stretchMarks = marks;
    Stretch of(double t0, double t1) => (t0: t0, t1: t1, p0: _pointAt(t0), p1: _pointAt(t1));
    if (_noLoop) return _stretchCache = const []; // all of them are off
    return _stretchCache = marks.isEmpty
        ? [if (seg.length >= 2) of(widget.segT0, widget.segT1)]
        : [for (final m in [...marks]..sort((a, b) => a.t0.compareTo(b.t0))) of(m.t0, m.t1)];
  }

  TrackShape? _colored;
  Object? _coloredKey;

  /// Coloured track, made only when the workout, mode or zones change.
  TrackShape _colorShape() {
    final key = Object.hash(
        widget.series, widget.colorMode, widget.run, widget.zones.uppers.join(','), widget.zones.paceBoundsSec.join(','));
    if (key == _coloredKey && _colored != null) return _colored!;
    _coloredKey = key;
    _buildRuns();
    final out = TrackShape(_all.first);
    for (final r in _runs) {
      out.add([for (var n = r.a; n <= r.b; n++) _all[_keep[n]]],
          [for (var n = r.a; n <= r.b; n++) widget.series.t[_idx[_keep[n]]]], r.c);
    }
    return _colored = out;
  }

  List<int> _keep = const []; // points of the thinned track, in _all
  List<({int a, int b, Color c})> _runs = const []; // stretches of one colour, in _keep

  /// Few long polylines instead of hundreds of short ones: colours are
  /// rounded to 10 steps and neighbours of the same colour are merged, and
  /// the points are thinned to ~1 per 4 m. Much lighter to draw each frame.
  void _buildRuns() {
    _keep = const [];
    _runs = const [];
    if (widget.colorMode == 'none' || _all.length < 2) return;
    final f = _scale();
    // thin: keep a point every ~4 m of track
    final keep = <int>[0];
    for (var k = 1; k < _all.length - 1; k++) {
      if (_dM(_all[keep.last], _all[k]) >= 4) keep.add(k);
    }
    keep.add(_all.length - 1);
    // colour level (0..9) of a point
    int? level(int k) {
      final u = f(_idx[k]);
      return u == null ? null : (u * 9).round();
    }

    Color colOf(int? l) => l == null ? Colors.grey : _rampAt(l / 9);
    final runs = <({int a, int b, Color c})>[];
    var a = 0;
    int? cur = level(keep.first);
    for (var n = 1; n < keep.length; n++) {
      final l = level(keep[n]);
      if (l != cur && n - a >= 5) {
        runs.add((a: a, b: n, c: colOf(cur)));
        a = n;
        cur = l;
      }
    }
    if (keep.length - 1 > a) runs.add((a: a, b: keep.length - 1, c: colOf(cur)));
    _keep = keep;
    _runs = runs;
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

  Widget _wind([double turned = 0]) {
    final from = widget.windFrom, sp = widget.windSpeed;
    if (from == null || sp == null) return const SizedBox.shrink();
    final txt = _ink;
    final st = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: txt);
    // "Wind 3.2 m/s" over "NW ↑" (the arrow shows where it blows to)
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 3, 8, 3),
      decoration: VolDeco.key(widget.dark).r(10).a(0.82),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        // "Wind ↑" (where it blows to) over "NW 3.2 m/s"
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text('${tr('Ветер', 'Wind')} ', style: st),
          Transform.rotate(
            angle: (from + 180 - turned) * math.pi / 180,
            child: const SizedBox(width: 15, height: 15, child: CustomPaint(painter: WindArrow())),
          ),
        ]),
        Text('${compass(from)} ${sp.toStringAsFixed(sp < 10 ? 1 : 0).replaceAll('.', Lang.point ? '.' : ',')} ${tr('м/с', 'm/s')}',
            style: st),
      ]),
    );
  }

  static const _arcgisKey = String.fromEnvironment('ARCGIS_KEY');
  static const _esriBase =
      'https://static-map-tiles-api.arcgis.com/arcgis/rest/services/static-basemap-tiles-service/v1';

  /// Licensed Esri maps in the Play build (needs the key); Lab keeps OSM.
  static const bool _esri = !isLab && _arcgisKey != '';

  /// Attribution the Esri licence asks for.
  Widget _esriCredit(bool sat) => Positioned(
        right: _low ? 42 : 4,
        bottom: 2,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          child: Text(
            sat
                ? 'Powered by Esri · Esri, Maxar, Earthstar Geographics'
                : 'Powered by Esri · Esri, TomTom, Garmin, © OpenStreetMap',
            style: TextStyle(fontSize: 9, color: (sat || widget.dark) ? Colors.white70 : Colors.black54),
          ),
        ),
      );

  /// Compass course from [a] to [b], degrees from north.
  static double _course(LatLng a, LatLng b) {
    final dy = b.latitude - a.latitude;
    final dx = (b.longitude - a.longitude) * math.cos(a.latitude * math.pi / 180);
    return (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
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

  /// See-through light-blue backing for everything drawn over the map.
  /// Backing for everything drawn over the map: dark by night, white by day,
  /// 65 % dense, with a barely visible rim.
  Color get _ink => widget.dark ? const Color(0xFF90CAF9) : const Color(0xFF1565C0);
  Color get _hrInk => widget.dark ? const Color(0xFFFF6B6B) : const Color(0xFFC62828);

  /// Between the round buttons. A low map (landscape with a chosen stretch): closer, so that the
  /// last one is not cut; then the credit of the map stands to the left of them.
  double _gap = 4;
  bool _low = false;

  void _room(double height) {
    final n = [widget.onColorMode, widget.onSyncZoom, widget.onToggle3d].where((f) => f != null).length + 3;
    _gap = ((height - 8 - 34 * n) / (n - 1)).clamp(0.0, 4.0);
    _low = 4 + (34 + _gap) * n > height - 16;
  }

  Object? _buttonsKey;
  Widget? _buttonsCache;

  /// The round buttons on the right: the same widget while nothing about them changes, so they
  /// are not built anew in every frame the runner moves.
  Widget _buttons(bool sat) {
    final key = (
      sat, _gap, widget.map3d, widget.onToggle3d == null, _wholeShown, widget.colorMode, widget.syncZoom, widget.dark, Lang.code.value, //
      widget.onClose == null, widget.onToggleSatellite == null, widget.onColorMode == null, widget.onSyncZoom == null,
    );
    if (key == _buttonsKey) return _buttonsCache!;
    _buttonsKey = key;
    return _buttonsCache = Column(
      children: [
        _btn(Icons.close, widget.onClose == null ? null : () => widget.onClose?.call(), const Color(0xFFE53935)),
        _btn(sat ? Icons.map : Icons.satellite_alt,
            widget.onToggleSatellite == null ? null : () => widget.onToggleSatellite?.call(),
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
        // scale of the map and of the chart follow each other (under the colour button)
        if (widget.onSyncZoom != null)
          Tooltip(
            message: widget.syncZoom
                ? tr('Масштаб карты и графика связан', 'Map and chart scale linked')
                : tr('Масштаб карты и графика не связан', 'Map and chart scale not linked'),
            triggerMode: TooltipTriggerMode.longPress,
            child: _btn(widget.syncZoom ? Icons.link : Icons.link_off,
                () => widget.onSyncZoom!(!widget.syncZoom),
                widget.syncZoom ? const Color(0xFF8E24AA) : const Color(0xFF9E9E9E)),
          ),
        if (widget.onToggle3d != null)
          _round(
              widget.onToggle3d,
              Center(
                  child: Text('3D',
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: widget.map3d
                              ? VolDeco.onInk(widget.dark)
                              : Color.lerp(const Color(0xFF1E88E5), Colors.white, 0.25)))),
              on: widget.map3d),
      ],
    );
  }

  Widget _btn(IconData i, VoidCallback? f, Color c) =>
      _round(f, Icon(i, size: 20, color: Color.lerp(c, Colors.white, 0.25)));

  Widget _round(VoidCallback? f, Widget child, {bool on = false}) => Padding(
        padding: EdgeInsets.only(bottom: _gap),
        child: DecoratedBox(
          decoration: on ? VolDeco.keyOn(widget.dark).r(17) : VolDeco.key(widget.dark).r(17).a(0.88),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: f,
              child: SizedBox.square(dimension: 34, child: child),
            ),
          ),
        ),
      );
}

/// Needle of the compass: red to the north.
class _Needle extends CustomPainter {
  final bool dark;
  const _Needle(this.dark);

  @override
  void paint(Canvas c, Size sz) {
    final o = sz.center(Offset.zero);
    void half(double y, Color col) => c.drawPath(
        ui.Path()
          ..moveTo(o.dx, o.dy + y)
          ..lineTo(o.dx + 4.5, o.dy)
          ..lineTo(o.dx - 4.5, o.dy)
          ..close(),
        Paint()..color = col);
    half(-11, const Color(0xFFE53935));
    half(11, dark ? const Color(0xFFB0BEC5) : const Color(0xFF90A4AE));
  }

  @override
  bool shouldRepaint(covariant _Needle old) => old.dark != dark;
}

enum RunnerMode { run, walk, warmup, cooldown, rest, lounge }

/// End of the selected stretch: a short tick across the track (the box is
/// turned to the track's course, so the tick lies east-west before turning).
class _EndMark extends CustomPainter {
  const _EndMark();

  @override
  void paint(Canvas c, Size sz) {
    final ctr = sz.center(Offset.zero);
    final a = ctr.translate(-4, 0), b = ctr.translate(4, 0);
    c.drawLine(a, b, Paint()
      ..color = Colors.white
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round);
    c.drawLine(a, b, Paint()
      ..color = const Color(0xFFE53935)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(covariant _EndMark old) => false;
}

/// Straight red lap flag on a pole; the lap number sits on the cloth.
class _LapFlag extends CustomPainter {
  const _LapFlag();

  @override
  void paint(Canvas c, Size sz) {
    final pole = Paint()
      ..color = const Color(0xFF37474F)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    c.drawLine(const Offset(5, 2), Offset(5, sz.height - 1), pole);
    c.drawRect(const Rect.fromLTWH(6, 2, 14, 10), Paint()..color = const Color(0xFFE53935));
  }

  @override
  bool shouldRepaint(covariant _LapFlag old) => false;
}

/// The runner badge: pose by what is going on, legs in step with the cadence
/// while moving, lean on slopes, circle in the heart-rate zone colour.
class RunnerMarker extends StatefulWidget {
  final RunnerMode mode;
  final double bearing; // degrees from north
  final double lean; // radians, + forward
  final Color color;
  final double cadence; // steps per minute
  final bool moving;
  final bool lamp; // head torch at night
  final bool female; // braid
  final bool bike; // cyclist instead of runner
  final int flipToken; // changes -> somersault
  final double rate; // playback speed (1 when not playing)

  const RunnerMarker({
    super.key,
    required this.mode,
    required this.bearing,
    required this.lean,
    required this.color,
    required this.cadence,
    required this.moving,
    this.lamp = false,
    this.female = false,
    this.bike = false,
    this.flipToken = 0,
    this.rate = 1,
  });

  @override
  State<RunnerMarker> createState() => _RunnerMarkerState();
}

class _RunnerMarkerState extends State<RunnerMarker> with TickerProviderStateMixin {
  Timer? _timer;
  int _frame = 0;

  // smooth stride: phase advances with the cadence (real cadence up to 200 spm; sped-up playback up to 180)
  double _phase = 0;
  Duration _lastTick = Duration.zero;
  late final Ticker _stride = createTicker((el) {
    final dt = (el - _lastTick).inMicroseconds / 1e6;
    _lastTick = el;
    final cad = math.max(60.0, widget.cadence);
    final spm = widget.rate <= 1 ? math.min(200.0, cad) : math.min(180.0, cad * widget.rate);
    setState(() => _phase += dt * math.pi * spm / 60);
  });

  void _syncStride() {
    final want = widget.moving &&
        (widget.mode == RunnerMode.run ||
            widget.mode == RunnerMode.walk ||
            (widget.bike &&
                widget.mode != RunnerMode.rest &&
                widget.mode != RunnerMode.lounge &&
                widget.mode != RunnerMode.warmup &&
                widget.mode != RunnerMode.cooldown));
    if (want && !_stride.isActive) {
      _lastTick = Duration.zero;
      _stride.start();
    } else if (!want && _stride.isActive) {
      _stride.stop();
    }
  }
  // ---- warm-up at the start: 7 exercises, 3 s each, in a loop, smooth hand-over ----
  double _wT = 0; // seconds into the present exercise
  int _wK = 0; // present exercise
  Map<String, double> _wFrom = _Warm.zero, _wPose = _Warm.zero;
  // braid of the warm-up figure: a pendulum hanging from the back of the head
  double _bA = 0, _bV = 0;
  Offset? _bPrev;
  Offset _bVel = Offset.zero;
  Duration _wLast = Duration.zero;
  late final Ticker _warm = createTicker((el) {
    final dt = ((el - _wLast).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _wLast = el;
    _wT += dt;
    if (_wT >= 3) {
      _wFrom = _wPose;
      _wK = (_wK + 1) % _Warm.all.length;
      _wT = 0;
    }
    final ex = _Warm.all[_wK];
    final cur = _Warm.full(ex.$1(_wT / ex.$2));
    final m = (_wT / 0.8).clamp(0.0, 1.0), e = m * m * (3 - 2 * m);
    _wPose = {for (final k in _Warm.keys) k: _wFrom[k]! + (cur[k]! - _wFrom[k]!) * e};
    if (widget.female && dt > 0) {
      final an = _Warm.anchor(_wPose);
      final prev = _bPrev;
      if (prev != null) {
        final v = (an - prev) / dt;
        final acc = (v - _bVel) / dt;
        _bVel = v;
        const g = 300.0, len = 9.0, maxA = 0.8;
        final aa = (-(g + acc.dy * 0.3) * math.sin(_bA) - acc.dx * 2.5 * math.cos(_bA)) / len;
        _bV = (_bV + aa * dt) * math.pow(0.985, dt / 0.016).toDouble();
        _bA += _bV * dt;
        if (_bA > maxA) {
          _bA = maxA;
          _bV *= -0.5;
        } else if (_bA < -maxA) {
          _bA = -maxA;
          _bV *= -0.5;
        }
      }
      _bPrev = an;
    }
    setState(() {});
  });

  // finish: a gold badge with a cup, glowing
  late final AnimationController _glow =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
        ..addListener(() => setState(() {}));

  void _syncWarm() {
    final warm = widget.mode == RunnerMode.warmup && !widget.bike;
    if (warm && !_warm.isActive) {
      _wLast = Duration.zero;
      _warm.start();
    } else if (!warm && _warm.isActive) {
      _warm.stop();
      _wT = 0;
      _wK = 0;
      _wFrom = _wPose = _Warm.zero;
      _bPrev = null;
      _bA = _bV = 0;
    }
    final fin = widget.mode == RunnerMode.cooldown;
    if (fin && !_glow.isAnimating) {
      _glow.repeat();
    } else if (!fin && _glow.isAnimating) {
      _glow.stop();
      _glow.value = 0;
    }
  }

  late final AnimationController _flip =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 550))
        ..addListener(() => setState(() {}));

  // long press: turns round and waves
  Timer? _waveTimer;
  int _wave = 0; // ticks left

  void _startWave() {
    _waveTimer?.cancel();
    setState(() => _wave = 8);
    _waveTimer = Timer.periodic(const Duration(milliseconds: 220), (t) {
      if (!mounted) return t.cancel();
      setState(() => _wave--);
      if (_wave <= 0) t.cancel();
    });
  }

  static const _frames = {
    RunnerMode.run: [Icons.directions_run, Icons.directions_walk],
    RunnerMode.walk: [Icons.directions_walk, Icons.man],
    // warm-up: squats (standing / squashed down), see _pose
    RunnerMode.warmup: [Icons.accessibility_new, Icons.accessibility_new],
    // cool-down: side stretches (bend left / bend right), see _pose
    RunnerMode.cooldown: [Icons.accessibility, Icons.accessibility],
    // drawn by _FigurePainter
    RunnerMode.rest: [Icons.circle],
    RunnerMode.lounge: [Icons.circle],
  };

  Duration? get _period {
    switch (widget.mode) {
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
    _syncStride();
    _syncWarm();
  }

  @override
  void didUpdateWidget(covariant RunnerMarker old) {
    super.didUpdateWidget(old);
    if (old.flipToken != widget.flipToken) _flip.forward(from: 0);
    _syncStride();
    _syncWarm();
    if (old.mode != widget.mode || old.moving != widget.moving ||
        (old.cadence - widget.cadence).abs() > 8) {
      _restart();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _waveTimer?.cancel();
    _flip.dispose();
    _stride.dispose();
    _warm.dispose();
    _glow.dispose();
    super.dispose();
  }

  /// Squat = squash the figure down; stretch = bend to one side and back.
  /// A front-facing icon figure; a woman gets a braid over the shoulder.
  Widget _iconFig(IconData i) {
    final ic = Icon(i, size: 19, color: Colors.black87);
    if (!widget.female) return ic;
    return SizedBox(
      width: 19,
      height: 19,
      child: Stack(children: [
        ic,
        const Positioned.fill(child: CustomPaint(painter: _FrontBraidPainter())),
      ]),
    );
  }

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
    final directional = widget.mode == RunnerMode.run ||
        widget.mode == RunnerMode.walk ||
        (widget.bike && widget.mode != RunnerMode.lounge);
    final west = widget.bearing > 180;
    if (_wave > 0) {
      // facing us, waving
      return GestureDetector(
        onLongPress: _startWave,
        child: Stack(alignment: Alignment.center, children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
            ),
            child: Transform.rotate(
              angle: _wave.isOdd ? 0.18 : -0.18,
              child: _iconFig(Icons.emoji_people),
            ),
          ),
        ]),
      );
    }
    return GestureDetector(
      onLongPress: _startWave,
      child: Transform.rotate(
        angle: _flip.isAnimating ? _flip.value * 2 * math.pi : 0,
        child: _body(icon, directional, west),
      ),
    );
  }

  Widget _body(IconData icon, bool directional, bool west) {
    final finish = widget.mode == RunnerMode.cooldown;
    if (finish) directional = false;
    const gold = Color(0xFFEF9F27);
    final glow = 0.5 - 0.5 * math.cos(2 * math.pi * _glow.value);
    final badge = finish ? Color.lerp(widget.color, gold, glow)! : widget.color;
    return Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
      if (finish)
        // a gold ring spreading out from the badge
        IgnorePointer(
          child: Opacity(
            opacity: (0.9 * (1 - _glow.value)).clamp(0.0, 1.0),
            child: Transform.scale(
              scale: 1 + _glow.value,
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: gold, width: 2),
                ),
              ),
            ),
          ),
        ),
      if (widget.lamp && directional)
        // head torch: a soft beam ahead (does not change the badge size)
        Positioned(
          left: -10,
          top: -10,
          right: -10,
          bottom: -10,
          child: Transform.rotate(
            angle: widget.bearing * math.pi / 180,
            child: const CustomPaint(painter: _BeamPainter()),
          ),
        ),
      Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: badge,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black45)],
        ),
        child: finish
            ? const Center(child: Icon(Icons.emoji_events, size: 18, color: Colors.black87))
            : Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(directional && west ? -1 : 1, 1, 1),
          child: widget.bike
              ? Center(
                  child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CustomPaint(
                          painter: _BikePainter(
                              _phase,
                              switch (widget.mode) {
                                RunnerMode.lounge => 2, // off the bike, standing next to it
                                // short stop and at the start: on the saddle, still
                                RunnerMode.rest || RunnerMode.warmup => 1,
                                _ => 0,
                              },
                              widget.female,
                              widget.color))))
              : switch (widget.mode) {
            // same height as the running icon
            // Center: without it the 30 px badge stretched the drawing to its
            // full size, so the figure came out much bigger than the icon
            RunnerMode.rest => Center(
                child: SizedBox(width: 18, height: 18, child: CustomPaint(painter: _FigurePainter(_Fig.hips, widget.female)))),
            RunnerMode.lounge => Center(
                child: SizedBox(width: 18, height: 18, child: CustomPaint(painter: _FigurePainter(_Fig.lounge, widget.female)))),
            RunnerMode.warmup => Center(
                child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CustomPaint(painter: _WarmPainter(_wPose, widget.female, _bA, _bV * 0.06)))),
            RunnerMode.run || RunnerMode.walk => _pose(
                Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CustomPaint(painter: _StridePainter(_phase, widget.mode == RunnerMode.walk, widget.female))),
                ),
                directional),
            _ => _pose(_iconFig(icon), directional),
          },
        ),
      ),
      if (directional)
        Transform.rotate(
          angle: widget.bearing * math.pi / 180,
          child: const Align(
            alignment: Alignment.topCenter,
            child: ShadeIcon(Icons.navigation, size: 13, color: Colors.white, shade: Colors.black87, blur: 2),
          ),
        ),
    ]);
  }
}


enum _Fig { hips, lounge, sprintA, sprintB }

/// Stick figures for the runner badge, drawn in a 56×56 box centred on 0,0
/// (same drawings as the icon options Andrew picked).
class _FigurePainter extends CustomPainter {
  final _Fig fig;
  final bool female;
  const _FigurePainter(this.fig, [this.female = false]);

  static const _lines = <_Fig, List<List<double>>>{
    _Fig.hips: [
      [0, 4, -6, 24], [0, 4, 6, 24], [0, 4, 0, -10],
      [0, -8, -9, -2, -3, 3], [0, -8, 9, -2, 3, 3],
    ],
    _Fig.lounge: [
      [-4, 16, 18, 16], [-4, 16, 5, 6, 11, 16], [-4, 16, -11, -1], [-11, 1, -19, 16],
    ],
    _Fig.sprintA: [
      [8, -11, -3, 4], [-3, 4, 12, 6, 12, 18], [-3, 4, -12, 14, -22, 16],
      [7, -8, 15, -3, 20, -10], [7, -8, -3, -6, -8, -13],
    ],
    _Fig.sprintB: [
      [8, -11, -3, 4], [-3, 4, 5, 12, 2, 22], [-3, 4, -6, 13, -16, 8],
      [7, -8, 1, -2, -4, -8], [7, -8, 14, -10, 19, -4],
    ],
  };
  static const _heads = {
    _Fig.hips: [0.0, -17.0],
    _Fig.lounge: [-13.0, -8.0],
    _Fig.sprintA: [12.0, -16.0],
    _Fig.sprintB: [12.0, -16.0],
  };

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.width / 56;
    c.save();
    c.translate(sz.width / 2, sz.height / 2);
    c.scale(k);
    final p = Paint()
      ..color = Colors.black87
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final l in _lines[fig]!) {
      final path = ui.Path()..moveTo(l[0], l[1]);
      for (var j = 2; j < l.length; j += 2) {
        path.lineTo(l[j], l[j + 1]);
      }
      c.drawPath(path, p);
    }
    final h = _heads[fig]!;
    c.drawCircle(Offset(h[0], h[1]), 6, Paint()..color = Colors.black87);
    if (female) {
      // braid hanging from the back of the head
      final bp = Paint()
        ..color = Colors.black87
        ..strokeWidth = 4.6
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      final dir = (fig == _Fig.lounge) ? 1.0 : -1.0;
      c.drawPath(
          ui.Path()
            ..moveTo(h[0] + dir * 4, h[1] + 1)
            ..quadraticBezierTo(h[0] + dir * 10, h[1] + 4, h[0] + dir * 9, h[1] + 11),
          bp);
    }
    final thin = Paint()
      ..color = Colors.black54
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    if (fig == _Fig.lounge) c.drawLine(const Offset(-24, 20), const Offset(24, 20), thin);
    if (fig == _Fig.sprintA || fig == _Fig.sprintB) {
      // speed lines behind
      c.drawLine(const Offset(-28, -10), const Offset(-19, -10), thin);
      c.drawLine(const Offset(-30, -3), const Offset(-21, -3), thin);
      c.drawLine(const Offset(-28, 4), const Offset(-20, 4), thin);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _FigurePainter old) => old.fig != fig || old.female != female;
}



/// Head-torch beam, pointing up (the box is turned to the course).
class _BeamPainter extends CustomPainter {
  const _BeamPainter();

  @override
  void paint(Canvas c, Size sz) {
    final ctr = sz.center(Offset.zero);
    final path = ui.Path()
      ..moveTo(ctr.dx - 3, ctr.dy - 13)
      ..lineTo(ctr.dx - 11, ctr.dy - 25)
      ..lineTo(ctr.dx + 11, ctr.dy - 25)
      ..lineTo(ctr.dx + 3, ctr.dy - 13)
      ..close();
    c.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(Offset(ctr.dx, ctr.dy - 13), Offset(ctr.dx, ctr.dy - 25),
              [const Color(0xCCFFF59D), const Color(0x00FFF59D)]));
    c.drawCircle(Offset(ctr.dx, ctr.dy - 12), 2.2, Paint()..color = const Color(0xFFFFEB3B));
  }

  @override
  bool shouldRepaint(covariant _BeamPainter old) => false;
}

/// Marathon finish: confetti falling for a couple of seconds.
class _ConfettiPainter extends CustomPainter {
  final double t; // 0..1
  const _ConfettiPainter(this.t);

  static const _cols = [
    Color(0xFFE53935), Color(0xFFFFB300), Color(0xFF43A047),
    Color(0xFF1E88E5), Color(0xFF8E24AA), Color(0xFFFF7043),
  ];

  @override
  void paint(Canvas c, Size sz) {
    final r = math.Random(7);
    final fade = t < 0.8 ? 1.0 : (1 - t) / 0.2;
    for (var k = 0; k < 90; k++) {
      final x0 = r.nextDouble() * sz.width;
      final speed = 0.6 + r.nextDouble() * 0.8;
      final sway = r.nextDouble() * 2 * math.pi;
      final y = -20 + (sz.height + 40) * (t * speed + r.nextDouble() * 0.15);
      final x = x0 + math.sin(t * 10 + sway) * 14;
      c.save();
      c.translate(x, y);
      c.rotate(t * 12 + sway);
      c.drawRect(const Rect.fromLTWH(-3, -1.5, 6, 3),
          Paint()..color = _cols[k % _cols.length].withOpacity(fade.clamp(0.0, 1.0)));
      c.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter old) => old.t != t;
}

/// Running / walking figure with a smooth stride: hips, knees and arms swing
/// with [phase] (π per step); facing right, leaning forward when running.
class _StridePainter extends CustomPainter {
  final double phase;
  final bool walk;
  final bool female;
  const _StridePainter(this.phase, this.walk, [this.female = false]);

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.height / 44;
    c.save();
    c.translate(sz.width / 2, sz.height / 2 + 1.5 * k);
    c.scale(k);
    final lean = walk ? 0.06 : 0.2, amp = walk ? 0.42 : 0.65, bob = walk ? 0.6 : 1.4;
    c.translate(0, -bob * math.sin(phase).abs());
    final p = Paint()
      ..color = Colors.black87
      ..strokeWidth = 4.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    const hip = Offset(0, 2);
    final sh = Offset(math.sin(lean) * 12, 2 - math.cos(lean) * 12);
    (Offset, Offset) limb(Offset o, double a1, double l1, double a2, double l2) {
      final kn = o + Offset(math.sin(a1) * l1, math.cos(a1) * l1);
      return (kn, kn + Offset(math.sin(a2) * l2, math.cos(a2) * l2));
    }

    for (final s in [0.0, math.pi]) {
      final q = phase + s, th = amp * math.sin(q), sw = math.max(0.0, math.cos(q));
      final knee = walk ? 0.1 + 0.45 * sw : 0.25 + 1.5 * math.pow(sw, 1.3);
      final (kn, ft) = limb(hip, th, 9, th - knee, 9);
      c.drawLine(hip, kn, p);
      c.drawLine(kn, ft, p);
      final ua = walk ? -0.26 - 0.26 * math.sin(q) : -0.48 - 0.32 * math.sin(q);
      final el = walk ? 0.5 : 1.75;
      final (eb, hd) = limb(sh, ua, 6.5, ua + el, 5);
      c.drawLine(sh, eb, p);
      c.drawLine(eb, hd, p);
    }
    c.drawLine(hip, sh, p);
    final head = Offset(sh.dx + math.sin(lean) * 5.8, sh.dy - 5.8);
    c.drawCircle(head, 4.3, Paint()..color = Colors.black87);
    if (female) {
      // thin braid hanging from the back of the head, ~9 deg back, swinging +-25 deg with the stride
      const rest = -0.15, amp = 0.43, half = 4.5;
      final a = rest + amp * math.sin(phase - 0.6), mid = rest + amp * math.sin(phase - 0.3);
      final an = head + const Offset(-3.4, 0);
      final p1 = an + Offset(math.sin(mid), math.cos(mid)) * half;
      final tip = p1 + Offset(math.sin(a), math.cos(a)) * half;
      c.drawPath(
          ui.Path()
            ..moveTo(an.dx, an.dy)
            ..quadraticBezierTo(p1.dx, p1.dy, tip.dx, tip.dy),
          Paint()
            ..color = Colors.black87
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke);
    }
    // head over the braid's root
    c.drawCircle(head, 4.3, Paint()..color = Colors.black87);
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _StridePainter old) => old.phase != phase || old.walk != walk || old.female != female;
}


/// Half-circle dial: fixed zone bands and a red needle at [frac] (0 = slow, 1 = fast).
class _SpeedoPainter extends CustomPainter {
  final double frac;
  final List<(double, double, Color)> bands;
  final Color ink;
  const _SpeedoPainter(this.frac, this.bands, this.ink);

  @override
  void paint(Canvas c, Size sz) {
    final ctr = Offset(sz.width / 2, sz.height - 3);
    final rad = sz.width / 2 - 4;
    final rect = Rect.fromCircle(center: ctr, radius: rad);
    for (final (lo, hi, col) in bands) {
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.butt
        ..color = col;
      c.drawArc(rect, math.pi + math.pi * lo, math.pi * (hi - lo), false, arc);
    }
    final tick = Paint()
      ..color = ink.withOpacity(0.55)
      ..strokeWidth = 1;
    for (var k = 0; k <= 5; k++) {
      final a = math.pi + math.pi * k / 5;
      c.drawLine(ctr + Offset(math.cos(a), math.sin(a)) * (rad - 6),
          ctr + Offset(math.cos(a), math.sin(a)) * (rad - 2), tick);
    }
    final a = math.pi + math.pi * frac.clamp(0.0, 1.0);
    final needle = Paint()
      ..color = const Color(0xFFD32F2F)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    c.drawLine(ctr, ctr + Offset(math.cos(a), math.sin(a)) * (rad - 3), needle);
    c.drawCircle(ctr, 3, Paint()..color = const Color(0xFFD32F2F));
  }

  @override
  bool shouldRepaint(covariant _SpeedoPainter old) =>
      old.frac != frac || old.ink != ink || !listEquals(old.bands, bands);
}



/// Cyclist turning the pedals ([pose] 0), sitting still (1) or standing next to the bike
/// after a long stop (2). Facing right, drawn in a 44-unit box like the runner. Pictogram style:
/// a saddle, bars on a stem, and a 1 px gap of the badge colour [bg] where the rider crosses the bike.
class _BikePainter extends CustomPainter {
  final double phase;
  final int pose;
  final bool female;
  final Color bg;
  const _BikePainter(this.phase, this.pose, [this.female = false, this.bg = Colors.transparent]);

  static const _ink = Colors.black87;
  static const _gap = 2.2; // 1 px at 22 px for 44 units

  void _bike(Canvas c, double dx, double crank, double extra, Color col) {
    Paint pen(double w) => Paint()
      ..color = col
      ..strokeWidth = w + extra
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final rear = Offset(-11 + dx, 11), front = Offset(11 + dx, 11), bb = Offset(-1 + dx, 11);
    final seat = Offset(-4 + dx, -1), head = Offset(7 + dx, -1);
    c.drawCircle(rear, 8, pen(2.6));
    c.drawCircle(front, 8, pen(2.6));
    c.drawPath(
        ui.Path()
          ..moveTo(rear.dx, rear.dy)
          ..lineTo(bb.dx, bb.dy)
          ..lineTo(seat.dx, seat.dy)
          ..lineTo(rear.dx, rear.dy)
          ..moveTo(bb.dx, bb.dy)
          ..lineTo(head.dx, head.dy)
          ..moveTo(seat.dx + 0.5, seat.dy + 1)
          ..lineTo(head.dx, head.dy)
          ..moveTo(head.dx, head.dy)
          ..lineTo(front.dx, front.dy),
        pen(2.6));
    // saddle
    c.drawLine(seat + const Offset(-3.5, -1.6), seat + const Offset(2, -1.6), pen(3.2));
    // stem and bars
    c.drawPath(
        ui.Path()
          ..moveTo(head.dx, head.dy)
          ..lineTo(head.dx - 0.5, head.dy - 3.5)
          ..lineTo(head.dx + 3.5, head.dy - 2.5),
        pen(2.6));
    final r = Offset(math.cos(crank), math.sin(crank)) * 4.5;
    c.drawLine(bb + r, bb - r, pen(2.6));
  }

  void _braid(Canvas c, Offset head, double ang) {
    final an = head + const Offset(-3.4, 0);
    final p = an + Offset(math.sin(ang), math.cos(ang)) * 4.5;
    final tip = p + Offset(math.sin(ang), math.cos(ang)) * 4.5;
    c.drawPath(
        ui.Path()
          ..moveTo(an.dx, an.dy)
          ..quadraticBezierTo(p.dx, p.dy, tip.dx, tip.dy),
        Paint()
          ..color = _ink
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke);
  }

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.height / 44;
    c.save();
    c.translate(sz.width / 2, sz.height / 2);
    c.scale(k);
    final body = Paint()
      ..color = _ink
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    if (pose == 2) {
      // standing on the left of the bike, a hand on the saddle
      const dx = 6.0;
      _bike(c, dx, 0.6, 0, _ink);
      const hip = Offset(-15, 3), sh = Offset(-15, -9);
      c.drawLine(hip, const Offset(-18, 19), body);
      c.drawLine(hip, const Offset(-12, 19), body);
      c.drawLine(hip, sh, body);
      c.drawLine(sh, const Offset(-10, -3), body);
      c.drawLine(const Offset(-10, -3), const Offset(-4 + dx - 1, -2.6), body);
      c.drawLine(sh, const Offset(-19, 1), body);
      const head = Offset(-15, -14.5);
      if (female) _braid(c, head, 0);
      c.drawCircle(head, 4.3, Paint()..color = _ink);
      c.restore();
      return;
    }

    final crank = pose == 0 ? phase : 0.6;
    final r = Offset(math.cos(crank), math.sin(crank)) * 4.5;
    const bb = Offset(-1, 11), seat = Offset(-4, -1), headTube = Offset(7, -1);
    final p1 = bb + r, p2 = bb - r;
    final hip = seat + const Offset(-0.5, -3.6);
    const lean = 0.55; // upright
    final sh = hip + Offset(math.sin(lean) * 11, -math.cos(lean) * 11);
    final grip = headTube + const Offset(3.5, -2.5);
    final elbow = sh + const Offset(3, 4.5);
    final head = sh + const Offset(2, -5.2);
    Offset knee(Offset ft) {
      final v = ft - hip;
      final d = v.distance.clamp(1.0, 17.5);
      final mid = (hip + ft) / 2;
      final h = math.sqrt(math.max(0.0, 9 * 9 - (d / 2) * (d / 2)));
      var n = Offset(-v.dy, v.dx) / v.distance;
      if (n.dx < 0) n = -n; // knee forward
      return mid + n * h;
    }

    // far leg under the bike
    _bike(c, 0, crank, 0, _ink);
    final k2 = knee(p2);
    c.drawLine(hip, k2, body);
    c.drawLine(k2, p2, body);
    // the rider in front: first a gap of the badge colour, then the bike again, then the rider
    void rider(double extra, Color col) {
      final pen = Paint()
        ..color = col
        ..strokeWidth = 4 + extra
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final k1 = knee(p1);
      c.drawLine(hip, k1, pen);
      c.drawLine(k1, p1, pen);
      c.drawLine(hip, sh, pen);
      c.drawLine(sh, elbow, pen);
      c.drawLine(elbow, grip, pen);
      c.drawCircle(head, 4.3 + extra / 2, Paint()..color = col);
    }

    rider(2 * _gap, bg);
    _bike(c, 0, crank, 0, _ink);
    rider(0, _ink);
    if (female) {
      _braid(c, head, pose == 0 ? -0.15 + 0.43 * math.sin(phase) : -0.15);
      c.drawCircle(head, 4.3, Paint()..color = _ink);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _BikePainter old) =>
      old.phase != phase || old.pose != pose || old.female != female || old.bg != bg;
}

/// Warm-up at the start: the exercises as joint angles (degrees), and the figure drawn with the
/// runner's proportions (44-unit box, lines 4.8, head 4.3).
class _Warm {
  static const keys = ['dy', 'up', 'aL', 'aR', 'tL', 'tR', 'sL', 'sR'];
  static const zero = {'dy': 0.0, 'up': 0.0, 'aL': 0.0, 'aR': 0.0, 'tL': 0.0, 'tR': 0.0, 'sL': 0.0, 'sR': 0.0};
  static Map<String, double> full(Map<String, double> o) => {for (final k in keys) k: o[k] ?? 0};
  static double _w(double x) => (1 - math.cos(2 * math.pi * x)) / 2;

  /// (pose at a share of its period, period in seconds)
  static final all = <(Map<String, double> Function(double), double)>[
    // squats
    ((p) {
      final w = _w(p);
      return {'dy': 5.5 * w, 'up': 20 * w, 'aL': -90 * w, 'aR': -90 * w, 'tL': -70 * w, 'tR': -70 * w, 'sL': 95 * w, 'sR': 95 * w};
    }, 1.0),
    // jumping jacks
    ((p) {
      final w = _w(p);
      return {'dy': -3.7 * w, 'aL': 150 * w, 'aR': -150 * w, 'tL': 22 * w, 'tR': -22 * w};
    }, 0.75),
    // high knees
    ((p) {
      final l = _w(p), r = _w(p + 0.5);
      return {'dy': -1.8 * _w(2 * p), 'tL': -90 * l, 'sL': 95 * l, 'tR': -90 * r, 'sR': 95 * r, 'aL': 35 - 80 * r, 'aR': 35 - 80 * l};
    }, 0.6),
    // touching the toes
    ((p) {
      final w = _w(p);
      return {'up': 100 * w, 'aL': -100 * w, 'aR': -100 * w};
    }, 1.5),
    // lunge
    ((p) {
      final w = _w(p);
      return {'dy': 4.6 * w, 'tL': -65 * w, 'sL': 65 * w, 'tR': 40 * w, 'sR': 55 * w};
    }, 1.5),
    // side bends
    ((p) {
      final s = math.sin(2 * math.pi * p), l = math.max(0.0, s), r = math.max(0.0, -s);
      return {'up': -25 * l + 25 * r, 'aR': -170 * l, 'aL': 170 * r};
    }, 3.0),
    // leg swings
    ((p) => {
          'aL': -80.0,
          'aR': -80.0,
          'tR': 30 * math.sin(2 * math.pi * p) - 17.5 * (1 - math.cos(2 * math.pi * p)),
        }, 1.0),
  ];

  static const hip = Offset(22, 25.5);
  static Offset rot(Offset p, Offset c, double deg) {
    final a = deg * math.pi / 180, s = math.sin(a), co = math.cos(a);
    final d = p - c;
    return c + Offset(d.dx * co - d.dy * s, d.dx * s + d.dy * co);
  }

  /// Where the braid hangs from (back of the head), in box units.
  static Offset anchor(Map<String, double> o) => rot(const Offset(18.6, 7.7), hip, o['up']!) + Offset(0, o['dy']!);
}

class _WarmPainter extends CustomPainter {
  final Map<String, double> o;
  final bool female;
  final double braid, lag;
  const _WarmPainter(this.o, this.female, this.braid, this.lag);

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.height / 44;
    c.save();
    c.scale(k);
    c.translate(0, o['dy']!);
    final p = Paint()
      ..color = Colors.black87
      ..strokeWidth = 4.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    const hip = _Warm.hip;
    for (final sd in ['L', 'R']) {
      final kn = _Warm.rot(const Offset(22, 34.5), hip, o['t$sd']!);
      final ft = _Warm.rot(_Warm.rot(const Offset(22, 43.5), hip, o['t$sd']!), kn, o['s$sd']!);
      c.drawLine(hip, kn, p);
      c.drawLine(kn, ft, p);
    }
    Offset up(Offset q) => _Warm.rot(q, hip, o['up']!);
    final sh = up(const Offset(22, 13.5));
    c.drawLine(hip, sh, p);
    for (final sd in ['L', 'R']) {
      c.drawLine(sh, _Warm.rot(up(const Offset(22, 25)), sh, o['a$sd']!), p);
    }
    final head = up(const Offset(22, 7.7));
    if (female) {
      final an = up(const Offset(18.6, 7.7));
      const half = 4.5;
      final mid = braid - lag;
      final p1 = an + Offset(math.sin(mid), math.cos(mid)) * half;
      final tip = p1 + Offset(math.sin(braid), math.cos(braid)) * half;
      c.drawPath(
          ui.Path()
            ..moveTo(an.dx, an.dy)
            ..quadraticBezierTo(p1.dx, p1.dy, tip.dx, tip.dy),
          Paint()
            ..color = Colors.black87
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke);
    }
    c.drawCircle(head, 4.3, Paint()..color = Colors.black87);
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _WarmPainter old) => true;
}

/// Braid for the front-facing icon figures (24-unit icon grid, head at 12,4).
class _FrontBraidPainter extends CustomPainter {
  const _FrontBraidPainter();

  @override
  void paint(Canvas c, Size sz) {
    final k = sz.width / 24;
    c.save();
    c.scale(k);
    final bp = Paint()
      ..color = Colors.black87
      ..strokeWidth = 3.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    c.drawPath(
        ui.Path()
          ..moveTo(13.6, 3.2)
          ..quadraticBezierTo(16.2, 4.4, 15.8, 8.6),
        bp);
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _FrontBraidPainter old) => false;
}

/// Place of a pace (s/km) on the colour ramp, 0 slow .. 1 fast: the middles of the pace zones
/// ([bounds], slowest first) sit on its colours, smooth in between.
double paceRamp(List<int> bounds, double sec) {
  if (bounds.isEmpty) return 0.5;
  final n = bounds.length;
  final edge = n < 2 ? 20.0 : 0.0;
  final mids = [
    bounds.first + (n < 2 ? edge : (bounds[0] - bounds[1]) / 2),
    for (var k = 1; k < n; k++) (bounds[k - 1] + bounds[k]) / 2,
    bounds.last - (n < 2 ? edge : (bounds[n - 2] - bounds[n - 1]) / 2),
  ];
  if (sec >= mids.first) return 0;
  for (var k = 0; k < n; k++) {
    if (sec >= mids[k + 1]) return (k + (mids[k] - sec) / (mids[k] - mids[k + 1])) / n;
  }
  return 1;
}

/// Heart rate for the track colour: a gap of up to [maxS] seconds takes the nearer neighbour,
/// a longer one stays empty (grey on the map).
List<double> fillShortGaps(List<double> v, List<double> t, {double maxS = 10}) {
  final out = List<double>.of(v);
  var last = -1;
  for (var i = 0; i < v.length; i++) {
    if (v[i].isNaN) continue;
    if (last >= 0 && i - last > 1 && t[i] - t[last] <= maxS) {
      for (var k = last + 1; k < i; k++) {
        out[k] = t[k] - t[last] <= t[i] - t[k] ? v[last] : v[i];
      }
    }
    last = i;
  }
  return out;
}
