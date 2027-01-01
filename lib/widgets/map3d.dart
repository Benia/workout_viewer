import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show Factory, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../flavor.dart';
import '../services/frame_meter.dart';
import 'night_map.dart' show nightMapGround;
import 'workout_chart.dart' show ViewRange;

/// The track for the 3D map: times, places and (coloured track) red, green, blue of each point.
class Map3DTrack {
  final List<double> t, lat, lon;
  final List<int>? rgb;
  const Map3DTrack(this.t, this.lat, this.lon, this.rgb);
}

/// How the lines look: width and colour (null: the track's own colours).
class Map3DLook {
  final (double, Color?) thin, rim, bold;
  const Map3DLook(this.thin, this.rim, this.bold);

  static List<double> _c(Color? c) => c == null ? const [0, 0, 0, -1] : [c.red / 255, c.green / 255, c.blue / 255, 1];
  Map<String, Object> get json => {
        'thinW': thin.$1, 'thin': _c(thin.$2), //
        'rimW': rim.$1, 'rim': _c(rim.$2), 'boldW': bold.$1, 'bold': _c(bold.$2),
      };
}

/// A picture that stands on the map at a moment of the track, its corner [at] px from the point.
typedef Map3DFlag = ({double t, String png, Size size, Offset at});

/// Where the runner is on the screen and how the map is turned and tilted (degrees).
typedef Map3DPose = ({Offset? at, double bearing, double pitch});

/// The map with houses: our page (assets/map3d) in a window of Android. The page draws the ground
/// and the track and moves the camera; the runner, the buttons and the dials lie over it.
class Map3D extends StatefulWidget {
  final bool dark;
  final Map3DTrack track;
  final Map3DLook look;
  final double t0, t1;
  final double? cursorT;
  final List<ViewRange> marks;
  final List<Map3DFlag> flags;

  /// What to do with the new stretch and cursor: 1 the runner to the middle, 2 the zoom to fit.
  final int go;
  final ValueNotifier<Map3DPose?> pose;
  final ValueChanged<LatLng> onTap, onHold, onHoldMove;
  final VoidCallback onHoldEnd;

  /// The map was moved by hand.
  final VoidCallback onMoved;

  /// The map was zoomed by hand: the passes of the route on the screen.
  final ValueChanged<List<(double, double)>> onSeen;
  final VoidCallback onFail;

  const Map3D({
    super.key,
    required this.dark,
    required this.track,
    required this.look,
    required this.t0,
    required this.t1,
    required this.cursorT,
    required this.marks,
    required this.flags,
    required this.go,
    required this.pose,
    required this.onTap,
    required this.onHold,
    required this.onHoldMove,
    required this.onHoldEnd,
    required this.onMoved,
    required this.onSeen,
    required this.onFail,
  });

  /// "Share" takes a picture of the screen, the window of Android is not in it: the map gives its
  /// own picture, it lies over the window until [thaw].
  static Future<void> freeze() async => _live?._freeze();
  static void thaw() => _live?._thaw();
  static Map3DState? _live;

  @override
  State<Map3D> createState() => Map3DState();
}

class Map3DState extends State<Map3D> {
  MethodChannel? _ch;
  bool _started = false, _ready = false;
  int _window = 0; // another number: a new window
  DateTime _opened = DateTime.now();
  Timer? _wait;
  Completer<Uint8List>? _snap;
  ui.Image? _still;

  @override
  void initState() {
    super.initState();
    Map3D._live = this;
    _expect();
  }

  @override
  void dispose() {
    if (Map3D._live == this) Map3D._live = null;
    _wait?.cancel();
    _ch?.setMethodCallHandler(null);
    _still?.dispose();
    super.dispose();
  }

  /// The server of the map has to answer in this time.
  void _expect() {
    _opened = DateTime.now();
    _wait?.cancel();
    _wait = Timer(const Duration(seconds: 15), _fail);
  }

  void _fail() {
    _wait?.cancel();
    if (mounted) widget.onFail();
  }

  void _run(String js) => _ch?.invokeMethod('run', js);

  Map<String, Object?> get _trackJson => {
        't': widget.track.t, 'lo': widget.track.lon, 'la': widget.track.lat, 'c': widget.track.rgb, //
      };
  Map<String, Object?> get _lookJson => {...widget.look.json, 'dark': widget.dark, 'meter': isLab};
  Map<String, Object?> get _atJson => {
        't0': widget.t0, 't1': widget.t1, 'ct': widget.cursorT, //
        'marks': [for (final m in widget.marks) [m.t0, m.t1]],
      };
  List<Object> get _flagJson => [
        for (final f in widget.flags)
          {
            't': f.t, 'src': 'data:image/png;base64,${f.png}', //
            'w': f.size.width, 'h': f.size.height, 'dx': f.at.dx, 'dy': f.at.dy,
          },
      ];

  String get _startJs => 'R.start(${jsonEncode({
            'look': _lookJson, 'track': _trackJson, 'at': _atJson, 'flags': _flagJson, 'pitch': 55, //
            // a little under the screen's own: half the work for the phone
            'ratio': math.min(MediaQuery.devicePixelRatioOf(context), 2.0),
          })})';

  void _created(int id) {
    _ch = MethodChannel('runkee/map3d/$id')
      ..setMethodCallHandler((c) async {
        if (mounted && c.method == 'say') _heard(jsonDecode(c.arguments as String) as Map<String, dynamic>);
      });
  }

  /// A new window in place of this one.
  void _restart() {
    _ch?.setMethodCallHandler(null);
    _ch = null;
    _started = _ready = false;
    _window++;
    _expect();
  }

  void _heard(Map<String, dynamic> m) {
    double n(String k) => (m[k] as num).toDouble();
    LatLng at() => LatLng(n('la'), n('lo'));
    switch (m['e']) {
      case 'page':
        _started = true;
        _run(_startJs);
      case 'ready':
        _ready = true;
        _wait?.cancel();
      case 'run':
        widget.pose.value =
            (at: m['x'] == null ? null : Offset(n('x'), n('y')), bearing: n('b'), pitch: n('p'));
      case 'tap':
        widget.onTap(at());
      case 'sel0':
        widget.onHold(at());
      case 'sel':
        widget.onHoldMove(at());
      case 'sel1':
        widget.onHoldEnd();
      case 'hand':
        widget.onMoved();
      case 'seen':
        widget.onSeen([
          for (final r in m['r'] as List) ((r[0] as num).toDouble(), (r[1] as num).toDouble()),
        ]);
      case 'ms':
        FrameMeter.page([for (final v in m['l'] as List) (v as num).toDouble()]);
      case 'snap':
        _snap?.complete(base64Decode(m['d'] as String));
        _snap = null;
      case 'lost':
        // the phone took the drawing away (the app was in the background): once more from the start
        if (DateTime.now().difference(_opened).inSeconds < 10) {
          _fail();
        } else {
          setState(_restart);
        }
      case 'fail':
        _fail();
    }
  }

  @override
  void didUpdateWidget(Map3D old) {
    super.didUpdateWidget(old);
    if (old.dark != widget.dark) _restart();
    if (!_started) return;
    if (!identical(old.track, widget.track)) _run('R.track(${jsonEncode({..._trackJson, 'look': _lookJson})})');
    if (old.t0 != widget.t0 ||
        old.t1 != widget.t1 ||
        old.cursorT != widget.cursorT ||
        !listEquals(old.marks, widget.marks) ||
        !identical(old.track, widget.track)) {
      _run('R.set(${jsonEncode(_atJson)},${widget.go})');
    }
    if (!identical(old.flags, widget.flags)) _run('R.flags(${jsonEncode(_flagJson)})');
  }

  /// The whole track ([all]) or the stretch on the screen.
  void fit(bool all) => _started ? _run('R.fit($all)') : null;
  void north() => _run('R.north()');

  Future<void> _freeze() async {
    if (!_ready) return;
    try {
      final c = _snap = Completer<Uint8List>();
      _run('R.snap()');
      final codec = await ui.instantiateImageCodec(await c.future.timeout(const Duration(seconds: 3)));
      final img = (await codec.getNextFrame()).image;
      if (!mounted) return img.dispose();
      setState(() {
        _still?.dispose();
        _still = img;
      });
    } on TimeoutException {
      _snap = null;
    }
  }

  void _thaw() {
    final img = _still;
    if (img == null) return;
    setState(() => _still = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => img.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final ground = widget.dark ? nightMapGround : const Color(0xFFF2EFE9);
    return ColoredBox(
      color: ground,
      child: Stack(fit: StackFit.expand, children: [
        AndroidView(
          key: ValueKey(_window),
          viewType: 'runkee/map3d',
          creationParams: {'ground': ground.value},
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: _created,
          gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
        ),
        if (_still case final img?) RawImage(image: img, fit: BoxFit.fill),
      ]),
    );
  }
}
