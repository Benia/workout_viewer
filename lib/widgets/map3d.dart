import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart' show MapCamera;
import 'package:latlong2/latlong.dart' show LatLng;

import '../map/ground.dart';
import '../map/tiles.dart';
import '../map/view.dart';
import '../services/settings_store.dart';

/// Our own map under the track of the ordinary one (a layer of flutter_map).
class OwnMapLayer extends StatelessWidget {
  final MapPictures pictures;
  final bool dark;
  final List<(double, double, double)> Function()? ahead;
  const OwnMapLayer({super.key, required this.pictures, required this.dark, this.ahead});

  @override
  Widget build(BuildContext context) {
    final c = MapCamera.of(context);
    final cam = MapCam(MapCam.xOf(c.center.longitude), MapCam.yOf(c.center.latitude), c.zoom,
        Size(c.size.x.toDouble(), c.size.y.toDouble()));
    return CustomPaint(size: Size.infinite, painter: MapPainter(() => cam, pictures, MapInk(dark), ahead: ahead));
  }
}

/// The map with houses: two fingers turn, tilt and zoom it. Ground, houses, track and runner are
/// drawn in one frame.
class Map3D extends StatefulWidget {
  final bool dark;
  final MapPictures pictures;
  final MapTrack? Function() track;

  final List<(double, double, double)> Function()? ahead;

  /// The stretch and the whole track, to fit them into the screen.
  final List<LatLng> stretch, whole;

  /// The place the camera follows.
  final LatLng? aim;

  /// What to do with the new stretch and aim: 1 the aim to the middle, 2 the zoom to fit. Done once
  /// for every new [turn].
  final int go, turn;

  /// What lies over the map (the runner, flags), for the camera of this very frame.
  final List<Widget> Function(MapCam cam) over;
  final ValueNotifier<MapCam?> view;
  final ValueChanged<LatLng> onTap, onHold, onHoldMove;
  final VoidCallback onHoldEnd, onMoved, onFail;

  /// The tilt, degrees: the map opens as it was left.
  static double tilt = 55;

  /// The map was zoomed by hand: tells which places are on the screen.
  final ValueChanged<bool Function(LatLng p)> onSeen;

  const Map3D({
    super.key,
    required this.dark,
    required this.pictures,
    required this.track,
    this.ahead,
    required this.stretch,
    required this.whole,
    required this.aim,
    required this.go,
    required this.turn,
    required this.over,
    required this.view,
    required this.onTap,
    required this.onHold,
    required this.onHoldMove,
    required this.onHoldEnd,
    required this.onMoved,
    required this.onSeen,
    required this.onFail,
  });

  @override
  State<Map3D> createState() => Map3DState();
}

enum _Two { wait, free, tilt }

class Map3DState extends State<Map3D> with SingleTickerProviderStateMixin {
  static const _far = 9.0, _near = 19.5;
  static const _pad = EdgeInsets.fromLTRB(28, 34, 52, 28);

  MapCam? _cam;
  late final Ticker _ticker = createTicker(_step);
  Duration _last = Duration.zero;
  Timer? _wait, _after;

  @override
  void initState() {
    super.initState();
    MapData.it.retry();
    // the server of the map has to answer in this time (what is kept on the phone is an answer too)
    _wait = Timer(const Duration(seconds: 15), () {
      if (mounted && !MapData.it.alive) widget.onFail();
    });
  }

  @override
  void dispose() {
    _wait?.cancel();
    _after?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  static (double, double) _xy(LatLng p) => (MapCam.xOf(p.longitude), MapCam.yOf(p.latitude));

  void _set(MapCam c) {
    _cam = c;
    widget.view.value = c;
  }

  /// A tilted map is lower on the screen than it is deep, but what is near grows: how high one unit
  /// of the near half comes out at the edge.
  static double _squeeze(double pitch) {
    final a = pitch * math.pi / 180;
    return math.min(1, math.cos(a) + math.sin(a) / 3);
  }

  /// The place and zoom that put [pts] on the screen, turned and tilted as the map is now.
  (double, double, double)? _fit(List<LatLng> pts, MapCam c, EdgeInsets pad) {
    if (pts.length < 2) return null;
    final h = c.bearing * math.pi / 180, cb = math.cos(h), sb = math.sin(h);
    var l = 1e9, r = -1e9, t = 1e9, b = -1e9;
    for (final p in pts) {
      final (x, y) = _xy(p);
      final u = x * cb + y * sb, v = -x * sb + y * cb;
      l = math.min(l, u);
      r = math.max(r, u);
      t = math.min(t, v);
      b = math.max(b, v);
    }
    final w = math.max(20.0, c.size.width - pad.horizontal), q = math.max(20.0, c.size.height - pad.vertical);
    final world = math.min(w / math.max(r - l, 1e-9), q / math.max((b - t) * _squeeze(c.pitch), 1e-9));
    final mx = (l + r) / 2, my = (t + b) / 2;
    return (mx * cb - my * sb, mx * sb + my * cb, (math.log(world / 256) / math.ln2).clamp(_far, 19.0));
  }

  // ---- gliding: the same share of the gap every millisecond, as on the ordinary map ----
  (double, double)? _to;
  double? _zoomTo;
  bool _north = false;
  Offset _throw = Offset.zero; // px a second, after the finger has let go

  void _still() {
    _to = null;
    _zoomTo = null;
    _north = false;
    _throw = Offset.zero;
  }

  void _wake() {
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _step(Duration el) {
    final ms = _last == Duration.zero ? 16.0 : ((el - _last).inMicroseconds / 1000).clamp(0.0, 100.0);
    _last = el;
    final c = _cam;
    if (c == null || _fingers > 0 || _to == null && _zoomTo == null && !_north && _throw == Offset.zero) {
      _ticker.stop();
      return;
    }
    if (_throw != Offset.zero) {
      final n = _moved(c, c.size.center(Offset.zero), c.size.center(Offset.zero) + _throw * (ms / 1000));
      _throw *= math.exp(-ms / 260);
      if (_throw.distance < 12) _throw = Offset.zero;
      setState(() => _set(n));
      return;
    }
    final dx = _to == null ? 0.0 : _to!.$1 - c.cx, dy = _to == null ? 0.0 : _to!.$2 - c.cy;
    final dz = _zoomTo == null ? 0.0 : _zoomTo! - c.zoom;
    final turn = _north ? (c.bearing + 540) % 360 - 180 : 0.0;
    if (dx.abs() * c.world < .3 && dy.abs() * c.world < .3 && dz.abs() < .0003 && turn.abs() < .1) {
      final end = c.to(cx: _to?.$1, cy: _to?.$2, zoom: _zoomTo, bearing: _north ? 0 : null);
      _still();
      setState(() => _set(end));
      return;
    }
    final k = 1 - math.exp(-ms / 100), kz = 1 - math.exp(-ms / (dz < 0 ? 90 : 300));
    setState(() => _set(
        c.to(cx: c.cx + dx * k, cy: c.cy + dy * k, zoom: c.zoom + dz * kz, bearing: _north ? turn * (1 - k) : null)));
  }

  @override
  void didUpdateWidget(Map3D old) {
    super.didUpdateWidget(old);
    final c = _cam;
    if (c == null || old.turn == widget.turn || widget.go == 0 || _fingers > 0) return;
    _throw = Offset.zero;
    if (widget.go & 2 != 0) {
      if (_fit(widget.stretch, c, _pad) case final f?) {
        _zoomTo = f.$3;
        if (widget.go & 4 != 0) _to = (f.$1, f.$2);
      }
    }
    if (widget.go & 1 != 0 && widget.aim != null) _to = _xy(widget.aim!);
    _wake();
  }

  /// The whole track ([all]) or the stretch on the screen.
  void fit(bool all) {
    final c = _cam;
    if (c == null) return;
    final f = _fit(all || widget.stretch.length < 2 ? widget.whole : widget.stretch, c, all ? const EdgeInsets.all(24) : _pad);
    if (f == null) return;
    _still();
    _to = (f.$1, f.$2);
    _zoomTo = f.$3;
    _wake();
  }

  void north() {
    _still();
    _north = true;
    _wake();
  }

  // ---- fingers ----
  final _at = <int, Offset>{};
  int get _fingers => _at.length;
  double _zoomDown = 0, _scale = 1, _rot = 0;
  bool _turning = false;
  _Two _two = _Two.wait;
  Map<int, Offset> _down = const {};

  /// The camera after the ground under [a] has been pulled to [b].
  static MapCam _moved(MapCam c, Offset a, Offset b) {
    final (x0, y0) = c.under(a);
    final (x1, y1) = c.under(b);
    return c.to(cx: c.cx + x0 - x1, cy: (c.cy + y0 - y1).clamp(0.0, 1.0));
  }

  void _ptrDown(PointerDownEvent e) {
    if (_at.isEmpty) _zoomDown = _cam?.zoom ?? 0;
    _at[e.pointer] = e.localPosition;
    _still();
    _after?.cancel();
  }

  void _ptrUp(PointerEvent e) {
    _at.remove(e.pointer);
    final c = _cam;
    if (_at.isEmpty && c != null && c.pitch != Map3D.tilt) {
      Map3D.tilt = c.pitch;
      SettingsStore.saveTilt(c.pitch);
    }
    if (_at.isEmpty && c != null && (c.zoom - _zoomDown).abs() >= .05) {
      _after = Timer(const Duration(milliseconds: 300), () {
        if (mounted && _at.isEmpty) _tellSeen();
      });
    }
  }

  void _start(ScaleStartDetails d) {
    _scale = 1;
    _rot = 0;
    _turning = false;
    _two = _Two.wait;
    _down = Map.of(_at);
  }

  void _update(ScaleUpdateDetails d) {
    final c = _cam;
    if (c == null) return;
    final was = d.localFocalPoint - d.focalPointDelta;
    if (d.pointerCount < 2) {
      widget.onMoved();
      setState(() => _set(_moved(c, was, d.localFocalPoint)));
      return;
    }
    if (_two == _Two.wait) {
      final ids = _at.keys.where(_down.containsKey).take(2).toList();
      if (ids.length < 2) {
        _two = _Two.free;
      } else {
        final a = _at[ids[0]]! - _down[ids[0]]!, b = _at[ids[1]]! - _down[ids[1]]!;
        if (math.max(a.distance, b.distance) < 9) return;
        // both fingers go up or down side by side: the tilt
        bool up(Offset o) => o.dy.abs() > o.dx.abs() * 1.3;
        final apart = _down[ids[0]]! - _down[ids[1]]!;
        final tilt = a.dy * b.dy > 0 && up(a) && up(b) && a.distance > 3 && b.distance > 3 && apart.dx.abs() > apart.dy.abs() * .8;
        _two = tilt ? _Two.tilt : _Two.free;
        _scale = d.scale;
      }
      return;
    }
    widget.onMoved();
    if (_two == _Two.tilt) {
      setState(() => _set(c.to(pitch: (c.pitch - d.focalPointDelta.dy * .5).clamp(0.0, 65.0))));
      return;
    }
    // a small turn of the fingers while zooming does not turn the map
    if (!_turning && d.rotation.abs() > .17) {
      _turning = true;
      _rot = d.rotation;
    }
    var n = c.to(
        zoom: (c.zoom + math.log(d.scale / _scale) / math.ln2).clamp(_far, _near),
        bearing: _turning ? c.bearing - (d.rotation - _rot) * 180 / math.pi : null);
    _scale = d.scale;
    if (_turning) _rot = d.rotation;
    final (x0, y0) = c.under(was);
    final (x1, y1) = n.under(d.localFocalPoint);
    n = n.to(cx: n.cx + x0 - x1, cy: (n.cy + y0 - y1).clamp(0.0, 1.0));
    setState(() => _set(n));
    if ((n.zoom - _zoomDown).abs() >= .05) _tellLive();
  }

  void _end(ScaleEndDetails d) {
    final v = d.velocity.pixelsPerSecond;
    if (d.pointerCount == 0 && _two != _Two.tilt && v.distance > 90) {
      _throw = v.distance > 2600 ? v / v.distance * 2600 : v;
      // the pointer is still counted when the gesture ends
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _throw != Offset.zero && _at.isEmpty) _wake();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  bool _telling = false;
  void _tellLive() {
    if (_telling) return;
    _telling = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _telling = false;
      if (mounted && _at.isNotEmpty) _tellSeen();
    });
  }

  void _tellSeen() {
    final c = _cam;
    if (c == null) return;
    final h = c.bearing * math.pi / 180, cb = math.cos(h), sb = math.sin(h);
    final w = c.size.width / 2, q = c.size.height / 2 / _squeeze(c.pitch);
    widget.onSeen((p) {
      final (x, y) = _xy(p);
      final dx = (x - c.cx) * c.world, dy = (y - c.cy) * c.world;
      return (dx * cb + dy * sb).abs() <= w && (-dx * sb + dy * cb).abs() <= q;
    });
  }

  LatLng _place(Offset p) {
    final (x, y) = _cam!.under(p);
    return LatLng(MapCam.latOf(y), MapCam.lonOf(x));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final size = box.biggest;
        var c = _cam;
        if (c == null) {
          // the first look: the runner in the middle, the stretch on the screen
          c = MapCam(.5, .5, 15, size, pitch: Map3D.tilt);
          final pts = widget.stretch.length < 2 ? widget.whole : widget.stretch;
          final f = _fit(pts, c, _pad);
          final a = widget.aim == null ? null : _xy(widget.aim!);
          if (f != null) c = c.to(cx: a?.$1 ?? f.$1, cy: a?.$2 ?? f.$2, zoom: f.$3);
          _cam = c;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.view.value = _cam;
          });
        } else if (c.size != size) {
          _cam = c = c.to(size: size);
        }
        final cam = c;
        return Listener(
          onPointerDown: _ptrDown,
          onPointerMove: (e) => _at[e.pointer] = e.localPosition,
          onPointerUp: _ptrUp,
          onPointerCancel: _ptrUp,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.start,
            onTapUp: (d) => widget.onTap(_place(d.localPosition)),
            onLongPressStart: (d) => widget.onHold(_place(d.localPosition)),
            onLongPressMoveUpdate: (d) => widget.onHoldMove(_place(d.localPosition)),
            onLongPressEnd: (_) => widget.onHoldEnd(),
            onLongPressCancel: () {},
            onScaleStart: _start,
            onScaleUpdate: _update,
            onScaleEnd: _end,
            child: Stack(fit: StackFit.expand, children: [
              CustomPaint(
                  painter: MapPainter(() => cam, widget.pictures, MapInk(widget.dark), d3: true, track: widget.track, ahead: widget.ahead)),
              IgnorePointer(child: Stack(clipBehavior: Clip.hardEdge, children: widget.over(cam))),
            ]),
          ),
        );
      });
}
