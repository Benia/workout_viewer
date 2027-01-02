import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback;

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/rival.dart';
import '../services/series_processor.dart';
import '../services/settings_store.dart';
import 'grain.dart';
import 'vol.dart';

typedef TimeCallback = void Function(double elapsedSec);

/// Hold time before a long press starts a selection.
const longPressHold = Duration(milliseconds: 1100);

/// Strength of the slope colour, 0..1: level up to 1 %, full from 6 %. The same for every workout.
double slopeShare(double pct) => ((pct.abs() - 1) / 5).clamp(0.0, 1.0).toDouble();

/// Visible time window of the chart (seconds from start).
class ViewRange {
  final double t0;
  final double t1;

  /// Window in chart units (time or distance axis), not clamped to the
  /// workout: lets the pinned runner reach the very start and finish.
  final double? d0, d1;
  const ViewRange(this.t0, this.t1, {this.d0, this.d1});
}

/// Chart layout constants.
/// Height of the band under the chart: a 2 px gap, then the 30 high axis button / two rows.
const double chartBottomBand = 32;

class _L {
  static const gap = 3.0; // same gap outside and inside the scale labels
  static const font = 10.0;
  static final double left = _w('190') + 2 * gap;
  static final double right = _w('10:00') + 2 * gap;
  static const collapsed = 7.0; // width of a folded scale
  static const bottom = chartBottomBand;
  static const axisBtn = 34.0; // the time / km buttons at the left of the two axis rows

  static double _w(String s) {
    final tp = TextPainter(
      text: TextSpan(
          text: s, style: const TextStyle(fontSize: font, fontWeight: FontWeight.w900)),
      textDirection: TextDirection.ltr,
    )..layout();
    return tp.width.ceilToDouble();
  }
}

/// One-window scrolling chart: horizontal pan (with fling), pinch zoom,
/// tap = put cursor + report time.
class WorkoutChart extends StatefulWidget {
  final ProcessedSeries series;
  final HrZones zones;
  final bool showCadence;
  /// The sliding selection around a time (with [selectionSlide]).
  final ViewRange Function(double mid)? slideAt;
  final double? cursorT;
  final TimeCallback? onTapTime;
  final TimeCallback? onDoubleTapTime;
  final ValueNotifier<ViewRange>? viewport;
  final Palette palette;
  final ViewRange? selection;
  /// Picked laps apart from each other: each stretch outlined, the rest faded.
  final List<ViewRange> marks;
  final ValueChanged<ViewRange?>? onSelect;
  final Set<int> excluded;
  /// Selection slides with the chart, centred on the middle line.
  final bool selectionSlide;

  /// Pin (false) / slide (true) buttons drawn on top of the selection.
  final ValueChanged<bool>? onSetSlide;
  final VoidCallback? onCloseSelection;

  /// The user touched the chart (stops playback).
  final VoidCallback? onUserGesture;
  final bool leftOff;
  final bool rightOff;
  final bool leftAuto; // heart-rate scale fitted to the workout
  final bool rightAuto; // speed / pace scale fitted to the workout
  final ValueChanged<bool>? onToggleScale; // true = left scale
  final ValueChanged<bool>? onAutoScale; // long press on a scale, true = left
  /// Allow scrolling half a screen past both ends (runner pinned in the middle
  /// can then reach the start and the finish).
  final bool overscroll;
  final bool bare; // for a picture: without the buttons

  /// Another view in place of the chart; the strip above stays and marks [overRange] of the
  /// workout, a finger on it goes to [onOverSeek].
  final Widget? over;
  final ViewRange? overRange;
  final List<ViewRange> overOthers; // may be gone to with a finger on the strip: pale frames
  final ValueChanged<double>? onOverSeek;
  final bool showHr, showPace; // their lines, tags and scales
  final bool showEle; // the relief with its figures
  final bool showEff; // efficiency line (metres per heartbeat)
  final bool showPower; // running power line (watts)
  final int curve; // line smoothness 0..4 (drawing only, data untouched)
  final bool overviewPace; // overview strip shows pace instead of HR
  final VoidCallback? onToggleOverview;

  /// Lap flags and lap lines on the chart and in the overview strip.
  final bool lapFlags;

  /// An older workout on a stretch of this one: pale lines and a plate on the cursor; [rivalDay] is
  /// its name, the cross on the plate calls [onCloseRival].
  final Rival? rival;
  final String rivalDay;
  final VoidCallback? onCloseRival;

  const WorkoutChart({
    super.key,
    required this.series,
    required this.zones,
    this.showCadence = true,
    this.slideAt,
    this.cursorT,
    this.onTapTime,
    this.onDoubleTapTime,
    this.viewport,
    this.palette = Palette.light,
    this.selection,
    this.marks = const [],
    this.onSelect,
    this.excluded = const {},
    this.selectionSlide = false,
    this.onSetSlide,
    this.onCloseSelection,
    this.onUserGesture,
    this.leftOff = false,
    this.rightOff = false,
    this.leftAuto = false,
    this.rightAuto = false,
    this.onToggleScale,
    this.onAutoScale,
    this.overscroll = false,
    this.bare = false,
    this.over,
    this.overRange,
    this.overOthers = const [],
    this.onOverSeek,
    this.showHr = true,
    this.showPace = true,
    this.showEle = true,
    this.showEff = false,
    this.showPower = false,
    this.curve = 1,
    this.overviewPace = false,
    this.onToggleOverview,
    this.lapFlags = false,
    this.rival,
    this.rivalDay = '',
    this.onCloseRival,
  });

  @override
  State<WorkoutChart> createState() => WorkoutChartState();
}

class WorkoutChartState extends State<WorkoutChart>
    with TickerProviderStateMixin {
  /// Where the plate of the older workout lies now (for tests).
  @visibleForTesting
  static Rect? get rivalBox => _ChartPainter.rivalPlate;

  static const defaultPps = 2.0; // px per second -> 10 s = 20 px
  static const maxPps = 24.0;

  double _pps = defaultPps;
  double _tLeft = 0;
  double _plotW = 300;
  bool _laidOut = false;

  // gesture state
  double _startPps = defaultPps;
  double _focalT = 0;
  double _midAtStart = 0;
  int _pointers = 0;
  late final AnimationController _fling;

  ProcessedSeries get s => widget.series;
  double get _lw => widget.leftOff ? _L.collapsed : _L.left;
  double get _rw => widget.rightOff ? _L.collapsed : _L.right;
  double _boxW = 300;

  // scales fitted to the workout, worked out once per workout
  ProcessedSeries? _rangeOf;
  (double, double) _hrFit = (hrScaleLo, hrScaleHi);
  double _speedFit = speedMax;
  (double, double) _paceFit = paceScale;

  void _fitScales() {
    if (identical(_rangeOf, s)) return;
    _rangeOf = s;
    _hrFit = fitHrScale(s.hr);
    _speedFit = fitSpeedScale(s.paceMin);
    _paceFit = fitPaceScale(s.paceMin);
  }

  // a few words on the chart for two seconds: how a scale is fitted now, or how to change it
  String? _note;
  bool _noteOn = false;
  Timer? _noteTimer;

  void _say(String? text) {
    _noteTimer?.cancel();
    if (!mounted) return;
    setState(() {
      if (text != null) _note = text;
      _noteOn = text != null;
    });
    if (text == null) return;
    _noteTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _noteOn = false);
    });
  }

  /// A tap folds or unfolds a scale; the first times the long press is mentioned.
  Future<void> _foldScale(bool left) async {
    final opens = left ? widget.leftOff : widget.rightOff;
    widget.onToggleScale?.call(left);
    _say(null);
    if (opens && await SettingsStore.takeScaleHint()) {
      _say(tr('Долгое нажатие — автошкала', 'Hold for the auto scale'));
    }
  }

  /// A long press fits a scale to the workout or makes it constant again; said also when the
  /// scale is folded, where it could not be seen otherwise.
  void _autoScale(bool left) {
    if (!(left ? widget.showHr : widget.showPace)) return; // the scale is another line's now
    HapticFeedback.selectionClick();
    final auto = !(left ? widget.leftAuto : widget.rightAuto);
    widget.onAutoScale?.call(left);
    final (name, fixed) = left
        ? (tr('Пульс', 'HR'), '${hrScaleLo.round()}–${hrScaleHi.round()}')
        : speedMode
            ? (tr('Скорость', 'Speed'), '0–${speedMax.round()}')
            : (tr('Темп', 'Pace'), '${_fmtPace(paceScale.$1)}–${_fmtPace(paceScale.$2)}');
    _say('$name: ${auto ? tr('автошкала', 'auto scale') : fixed}');
  }

  double get _span => _plotW / _pps;
  double get _minPps => _plotW / math.max(1.0, s.dMax - s.dMin);

  /// Left edge of what is drawn. With the pinned runner ([overscroll]) the
  /// scroll position [_tLeft] may run up to half a screen past the workout;
  /// the picture then stays put at the edge and only the runner's line moves
  /// on to the start / finish — no empty space on the chart.
  double get _vl {
    if (!widget.overscroll) return _tLeft;
    final total = s.dMax - s.dMin;
    if (_span >= total) return s.dMin - (_span - total) / 2;
    return _tLeft.clamp(s.dMin, s.dMax - _span).toDouble();
  }

  /// Time in the middle of the window; at (or past) the very start / end the runner stands at the
  /// start / finish, even when the distance does not change there (warm-up, cool-down).
  static double midTime(ProcessedSeries s, double midD) => midD <= s.dMin + 0.5
      ? s.tMin
      : midD >= s.dMax - 0.5
          ? s.tMax
          : s.fromD(midD).clamp(s.tMin, s.tMax).toDouble();

  /// The pinned cursor and the selection that slides with it are placed here, in the very frame
  /// the chart moves: the screen around hears of the move only after it, and by its figures the
  /// cursor trailed a frame behind and shook.
  double? get _cursor =>
      widget.overscroll && widget.cursorT != null ? midTime(s, _tLeft + _span / 2) : widget.cursorT;

  ViewRange? get _selection {
    final sel = widget.selection, c = _cursor;
    final moving = widget.overscroll && widget.selectionSlide && _drag == 0 && c != null && c != widget.cursorT;
    return sel != null && moving ? widget.slideAt?.call(c) ?? sel : sel;
  }

  @override
  void initState() {
    super.initState();
    if (GrainFade.now == null) {
      GrainFade.prepare(WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio).then((_) {
        if (mounted) setState(() {});
      }, onError: (_) {});
    }
    _fling = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        _tLeft = _fling.value;
        _clamp();
        setState(() {});
      });
    _tLeft = widget.overscroll ? s.dMin - _span / 2 : s.dMin;
  }

  @override
  void didUpdateWidget(covariant WorkoutChart old) {
    super.didUpdateWidget(old);
    final sameWorkout = old.series.length == widget.series.length &&
        old.series.tMax == widget.series.tMax;
    if (old.series != widget.series && sameWorkout) {
      _clamp(); // re-smoothed: keep the place and the zoom
    } else if (old.series != widget.series) {
      _pps = defaultPps;
      // pinned runner starts at the very beginning of the workout
      _tLeft = widget.overscroll ? s.dMin - _span / 2 : s.dMin;
      _clamp();
    } else if (old.overscroll != widget.overscroll) {
      _clamp();
    }
  }

  @override
  void dispose() {
    _noteTimer?.cancel();
    _restTimer?.cancel();
    _glide.dispose();
    _fling.dispose();
    super.dispose();
  }

  // While the chart moves it stands between the pixels too: in whole pixels a slow move went in
  // steps, one in every eight frames or so. At rest it comes to a whole pixel, where thin lines
  // and figures are sharp.
  bool _gliding = false;
  Timer? _restTimer;
  double? _wasAt;

  void _watchMoves() {
    final at = _vl * _pps;
    if (_wasAt != null && (at - _wasAt!).abs() > 1e-3) {
      _gliding = true;
      _restTimer?.cancel();
      _restTimer = Timer(const Duration(milliseconds: 160), () {
        if (mounted) setState(() => _gliding = false);
      });
    }
    _wasAt = at;
  }

  // ---- public API --------------------------------------------------------

  /// Fit [t0, t1] into the screen (with a small margin).
  void showRange(double t0, double t1, {bool glide = false, double? share}) {
    _fling.stop();
    final a = s.toD(t0), b = s.toD(t1);
    // [share]: the range takes this part of the plot width, centred
    final span = share != null ? math.max(5.0, (b - a) / share) : math.max(20.0, (b - a) * 1.06);
    final pps = (_plotW / span).clamp(_minPps, maxPps).toDouble();
    if (glide) {
      // the map asked: slide and zoom there smoothly instead of jumping
      _gPps = pps;
      _gMid = (a + b) / 2;
      if (!_glide.isActive) {
        _gLast = Duration.zero;
        _glide.start();
      }
      return;
    }
    _glideStop();
    _pps = pps;
    _tLeft = (a + b) / 2 - _span / 2;
    _clamp();
    setState(() {});
  }

  /// Slide so that [t0, t1] stands in the middle; the zoom stays, unless the stretch does not fit.
  void goTo(double t0, double t1) {
    final a = s.toD(t0), b = s.toD(t1);
    if (b - a > _span * .94) return showRange(t0, t1, glide: true);
    _fling.stop();
    _gPps = _pps;
    _gMid = (a + b) / 2;
    // from afar: the last screen of the way is enough to see where from
    final away = _gMid - (_tLeft + _span / 2);
    if (away.abs() > _span) _tLeft = _gMid - away.sign * _span - _span / 2;
    if (!_glide.isActive) {
      _gLast = Duration.zero;
      _glide.start();
    }
  }

  // smooth move to a range asked by the map: zoom (on a log scale) and middle close
  // the same share of the gap every millisecond (~0.3 s to settle)
  late final Ticker _glide = createTicker(_glideStep);
  double _gPps = defaultPps, _gMid = 0;
  Duration _gLast = Duration.zero;

  void _glideStop() {
    if (_glide.isActive) _glide.stop();
  }

  void _glideStep(Duration el) {
    final dtMs = _gLast == Duration.zero ? 16.0 : (el - _gLast).inMicroseconds / 1000.0;
    _gLast = el;
    final k = 1 - math.exp(-dtMs.clamp(0.0, 100.0) / 100.0);
    final mid = _tLeft + _span / 2;
    final lp = math.log(_pps), lt = math.log(_gPps);
    final done = (lt - lp).abs() < 0.002 && (_gMid - mid).abs() < 0.3 / _pps;
    _pps = done ? _gPps : math.exp(lp + (lt - lp) * k);
    final m = done ? _gMid : mid + (_gMid - mid) * k;
    _tLeft = m - _span / 2;
    _clamp();
    setState(() {});
    if (done) _glide.stop();
  }

  void centerOn(double t) {
    _fling.stop();
    _glideStop();
    _tLeft = s.toD(t) - _span / 2;
    _clamp();
    setState(() {});
  }

  /// Whole workout. With the pinned runner the runner stays where he is
  /// (otherwise zooming out jumped him to the middle of the workout).
  void fitAll() {
    if (!widget.overscroll) return showRange(s.tMin, s.tMax);
    _fling.stop();
    _glideStop();
    final mid = _tLeft + _span / 2;
    _pps = _minPps;
    _tLeft = mid - _span / 2;
    _clamp();
    setState(() {});
  }

  void resetZoom() {
    final mid = _tLeft + _span / 2;
    _pps = defaultPps.clamp(_minPps, maxPps).toDouble();
    _tLeft = mid - _span / 2;
    _clamp();
    setState(() {});
  }

  void zoomBy(double f) {
    final mid = _tLeft + _span / 2;
    _pps = (_pps * f).clamp(_minPps, maxPps).toDouble();
    _tLeft = mid - _span / 2;
    _clamp();
    setState(() {});
  }

  // ---- internals ----------------------------------------------------------

  void _clamp() {
    final total = s.dMax - s.dMin;
    if (widget.overscroll) {
      _tLeft = _tLeft.clamp(s.dMin - _span / 2, s.dMax - _span / 2).toDouble();
    } else if (_span >= total) {
      _tLeft = s.dMin - (_span - total) / 2;
    } else {
      _tLeft = _tLeft.clamp(s.dMin, s.dMax - _span).toDouble();
    }
    final vp = widget.viewport;
    if (vp != null) {
      final r = ViewRange(s.fromD(_vl), s.fromD(_vl + _span), d0: _tLeft, d1: _tLeft + _span);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) vp.value = r;
      });
    }
  }

  // ---- dragging the selection: 1 = left edge, 2 = right edge, 3 = whole --------
  int _drag = 0;
  double _dragX0 = 0;
  ViewRange? _drag0;
  double _chartH = 300;

  double _xOf(double t) => _lw + (s.toD(t) - _vl) * _pps;

  int _hitSelection(Offset p) {
    final sel = widget.selection;
    if (sel == null) return 0;
    final xa = _xOf(sel.t0), xb = _xOf(sel.t1);
    final gy = _chartH - _L.bottom - _gripDy; // grips sit low in the chart
    if ((p.dy - gy).abs() > 26) return 0; // only the grips, not the whole edge
    // nearest grip wins (on a narrow selection the zones overlap); the ears
    // stick out of the selection, so their centres are shifted outwards
    final cand = <int, double>{
      1: (p.dx - (xa - 6)).abs(),
      2: (p.dx - (xb + 6)).abs(),
      if (!widget.selectionSlide && xb - xa > 40) 3: (p.dx - (xa + xb) / 2).abs(),
    };
    var best = 0;
    var bd = 26.0;
    cand.forEach((k, d) {
      if (d < bd) {
        bd = d;
        best = k;
      }
    });
    return best;
  }

  void _dragSelection(double x) {
    final st = _drag0!;
    if (_drag == 3) {
      final dd = (x - _dragX0) / _pps;
      var a = s.toD(st.t0) + dd, b = s.toD(st.t1) + dd;
      if (a < s.dMin) {
        b += s.dMin - a;
        a = s.dMin;
      }
      if (b > s.dMax) {
        a -= b - s.dMax;
        b = s.dMax;
      }
      widget.onSelect?.call(ViewRange(s.fromD(a), s.fromD(b)));
      return;
    }
    final t = s.fromD(_vl + (x - _lw) / _pps).clamp(s.tMin, s.tMax).toDouble();
    if (widget.selectionSlide) {
      // sliding window: both edges move together around the middle line, symmetric on the
      // axis shown (seconds or metres), so the edge stays under the finger on both axes
      final dm = _tLeft + _span / 2;
      final dx = _vl + (x - _lw) / _pps;
      final minHalf = s.byDistance ? 5 / ProcessedSeries.metresPerUnit : 1.5;
      final half = math.max(minHalf, (dx - dm).abs());
      widget.onSelect?.call(ViewRange(s.fromD(dm - half).clamp(s.tMin, s.tMax).toDouble(),
          s.fromD(dm + half).clamp(s.tMin, s.tMax).toDouble()));
      return;
    }
    var a = _drag == 1 ? t : st.t0;
    var b = _drag == 2 ? t : st.t1;
    if (b - a < 3) {
      if (_drag == 1) {
        a = b - 3;
      } else {
        b = a + 3;
      }
    }
    widget.onSelect?.call(ViewRange(a, b));
  }

  void _onScaleStart(ScaleStartDetails d) {
    _fling.stop();
    _glideStop();
    widget.onUserGesture?.call();
    _drag = d.pointerCount == 1 ? _hitSelection(d.localFocalPoint) : 0;
    if (_drag != 0) {
      _dragX0 = d.localFocalPoint.dx;
      _drag0 = widget.selection;
      return;
    }
    _pointers = d.pointerCount;
    _startPps = _pps;
    _focalT = _vl + (d.localFocalPoint.dx - _lw) / _pps;
    _midAtStart = _tLeft + _span / 2;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_drag != 0) {
      if (d.pointerCount == 1) _dragSelection(d.localFocalPoint.dx);
      return;
    }
    _pointers = d.pointerCount;
    if (d.pointerCount >= 2) {
      final sc = d.horizontalScale > 0 ? d.horizontalScale : d.scale;
      _pps = (_startPps * sc).clamp(_minPps, maxPps).toDouble();
      if (widget.overscroll) {
        // pinned runner: zoom around him, so he never jumps
        _tLeft = _midAtStart - _span / 2;
      } else {
        _tLeft = _focalT - (d.localFocalPoint.dx - _lw) / _pps;
      }
    } else {
      _tLeft -= d.focalPointDelta.dx / _pps;
    }
    _clamp();
    setState(() {});
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_drag != 0) {
      _drag = 0;
      return;
    }
    if (_pointers >= 2) return;
    final vx = d.velocity.pixelsPerSecond.dx;
    if (vx.abs() < 80) return;
    final sim = FrictionSimulation(0.12, _tLeft, -vx / _pps);
    _fling.animateWith(sim);
  }

  double? _timeAtX(double dx) {
    final x = dx - _lw;
    if (x < 0 || x > _plotW) return null;
    return s.fromD(_vl + x / _pps).clamp(s.tMin, s.tMax).toDouble();
  }

  // Long press + drag = select a segment.
  double? _selA;

  void _onLongStart(LongPressStartDetails d) {
    _fling.stop();
    _glideStop();
    final t = _timeAtX(d.localPosition.dx);
    if (t == null) return;
    _selA = t;
    widget.onSelect?.call(ViewRange(t, t));
  }

  void _onLongMove(LongPressMoveUpdateDetails d) {
    final a = _selA;
    if (a == null) return;
    final x = (d.localPosition.dx - _lw).clamp(0.0, _plotW);
    final t = s.fromD(_vl + x / _pps).clamp(s.tMin, s.tMax).toDouble();
    widget.onSelect?.call(ViewRange(math.min(a, t), math.max(a, t)));
  }

  void _onLongEnd(LongPressEndDetails d) {
    final sel = widget.selection;
    if (sel != null && sel.t1 - sel.t0 < 3) widget.onSelect?.call(null);
    _selA = null;
  }

  // Double tap detected by hand: a GestureDetector double-tap recognizer
  // would delay single taps and compete with panning.
  DateTime? _lastTap;
  Offset? _lastTapPos;

  void _onTap(TapUpDetails d) {
    // tap on a scale folds / unfolds it
    final dx = d.localPosition.dx;
    if (dx < math.max(_lw, 14.0)) {
      _foldScale(true);
      return;
    }
    if (dx > _boxW - math.max(_rw, 14.0)) {
      _foldScale(false);
      return;
    }
    if (widget.rival != null && !widget.bare && (_ChartPainter.rivalPlate?.contains(d.localPosition) ?? false)) {
      // the cross takes the right part of the plate
      if (dx > _ChartPainter.rivalPlate!.right - 40) widget.onCloseRival?.call();
      return;
    }
    final t = _timeAtX(dx);
    if (t == null) return;
    final now = DateTime.now();
    final prev = _lastTap;
    final prevPos = _lastTapPos;
    if (prev != null &&
        prevPos != null &&
        now.difference(prev).inMilliseconds < 350 &&
        (d.localPosition - prevPos).distance < 40) {
      _lastTap = null;
      widget.onDoubleTapTime?.call(t);
    } else {
      _lastTap = now;
      _lastTapPos = d.localPosition;
      widget.onTapTime?.call(t);
    }
  }

  @override
  Widget build(BuildContext context) {
    _fitScales();
    return LayoutBuilder(builder: (ctx, box) {
      _boxW = box.maxWidth;
      final land = MediaQuery.of(ctx).orientation == Orientation.landscape;
      _chartH = box.maxHeight - _Overview.heightFor(land); // minus the overview strip
      final w = box.maxWidth - _lw - _rw;
      if (!_laidOut || (w - _plotW).abs() > 0.5) {
        final newW = math.max(50.0, w);
        if (_laidOut) {
          // screen rotated / resized: keep the same time window, rescale
          final span = _span;
          final t0 = _tLeft;
          _plotW = newW;
          _pps = (newW / span).clamp(_minPps, maxPps).toDouble();
          _tLeft = t0 + (span - _span) / 2;
        } else {
          _plotW = newW;
          _pps = _pps.clamp(_minPps, maxPps).toDouble();
          if (widget.overscroll && _tLeft < s.dMin) _tLeft = s.dMin - _span / 2;
        }
        _laidOut = true;
        _clamp();
      }
      _watchMoves();
      return Column(
        children: [
          _Overview(
            land: land,
            series: s,
            t0: widget.over == null ? s.fromD(_vl) : widget.overRange!.t0,
            t1: widget.over == null ? s.fromD(_vl + _span) : widget.overRange!.t1,
            cursorT: widget.over == null ? _cursor : widget.cursorT,
            others: widget.over == null ? const [] : widget.overOthers,
            onSeek: widget.over == null ? centerOn : widget.onOverSeek!,
            pal: widget.palette,
            left: _lw,
            right: _rw,
            pace: widget.overviewPace,
            onToggle: widget.onToggleOverview,
            laps: widget.lapFlags,
          ),
          if (widget.over case final over?)
            // the strip's lower gap is the chart's own margin
            Expanded(child: Padding(padding: EdgeInsets.only(top: _Overview.padFor(land)), child: over))
          else
          Expanded(
            child: Stack(children: [
              Positioned.fill(
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                ScaleGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(
                  () => ScaleGestureRecognizer(),
                  (r) => r
                    ..onStart = _onScaleStart
                    ..onUpdate = _onScaleUpdate
                    ..onEnd = _onScaleEnd,
                ),
                TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(),
                  (r) => r.onTapUp = _onTap,
                ),
                // selection needs a longer hold than the default 0.5 s
                LongPressGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                  () => LongPressGestureRecognizer(duration: longPressHold),
                  (r) => r
                    ..onLongPressStart = _onLongStart
                    ..onLongPressMoveUpdate = _onLongMove
                    ..onLongPressEnd = _onLongEnd,
                ),
              },
              child: CustomPaint(
                size: Size.infinite,
                painter: _ChartPainter(
                  gliding: _gliding,
                  plotTop: _Overview.padFor(land),
                  hrLo: widget.leftAuto ? _hrFit.$1 : hrScaleLo,
                  hrHi: widget.leftAuto ? _hrFit.$2 : hrScaleHi,
                  speedTop: widget.rightAuto ? _speedFit : speedMax,
                  pace: widget.rightAuto ? _paceFit : paceScale,
                  series: s,
                  zones: widget.zones,
                  showCadence: widget.showCadence,
                  d0: _vl,
                  pps: _pps,
                  cursorT: _cursor,
                  pal: widget.palette,
                  selection: _selection,
                  marks: widget.marks,
                  excluded: widget.excluded,
                  slide: widget.selectionSlide,
                  left: _lw,
                  right: _rw,
                  lang: Lang.code.value,
                  showHr: widget.showHr,
                  showPace: widget.showPace,
                  showEle: widget.showEle,
                  showEff: widget.showEff,
                  showPower: widget.showPower,
                  curve: widget.curve,
                  lapFlags: widget.lapFlags,
                  rival: widget.rival,
                  rivalDay: widget.rivalDay,
                  bare: widget.bare,
                ),
              ),
            ),
              ),
              for (final left in [true, false])
                Positioned(
                  left: left ? 0 : null,
                  right: left ? null : 0,
                  top: _Overview.padFor(land),
                  bottom: _L.bottom,
                  width: math.max(left ? _lw : _rw, 14.0),
                  child: RawGestureDetector(
                    behavior: HitTestBehavior.translucent, // taps and drags go on to the chart
                    gestures: {
                      LongPressGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                        () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 500)),
                        (r) => r.onLongPress = () => _autoScale(left),
                      ),
                    },
                  ),
                ),
              if (_selButtons() case final x? when !widget.bare)
                Positioned(left: x, top: _chartH - _L.bottom - _gripDy - 54, child: _modeButtons()),
              if (_closeX() case final x? when !widget.bare) Positioned(left: x, top: 5, child: _closeButton()),
              if (_note != null)
                Positioned(
                  left: _lw,
                  right: _rw,
                  top: _Overview.padFor(land) + 10,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _noteOn ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: widget.palette.tagBg.withOpacity(0.94),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: widget.palette.muted.withOpacity(0.5), width: 0.8),
                          ),
                          child: Text(_note!,
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w700, color: widget.palette.text)),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ],
      );
    });
  }

  static const _btnW = 57.0;

  /// Left x of the pin / slide buttons: over the middle of the selection,
  /// kept inside the plot; null when nothing is selected or it is off-screen.
  double? _selButtons() {
    final sel = _selection;
    if (sel == null || widget.onSetSlide == null) return null;
    final xa = _xOf(sel.t0), xb = _xOf(sel.t1);
    if (xb < _lw || xa > _lw + _plotW) return null;
    final lo = _lw + 2, hi = _lw + _plotW - _btnW - 2;
    if (hi < lo) return null;
    return ((xa + xb) / 2 - _btnW / 2).clamp(lo, hi).toDouble();
  }

  static const _closeW = 26.0;

  /// Left x of the ✕ in the top right corner of the selected stretch (of the last one when
  /// several are picked); null when nothing is selected or it is off-screen.
  double? _closeX() {
    if (widget.onCloseSelection == null) return null;
    final ViewRange? r = widget.marks.isNotEmpty ? widget.marks.last : _selection;
    if (r == null) return null;
    final xa = _xOf(widget.marks.isNotEmpty ? widget.marks.first.t0 : r.t0), xb = _xOf(r.t1);
    if (xb < _lw || xa > _lw + _plotW) return null;
    final lo = _lw + 2, hi = _lw + _plotW - _closeW - 2;
    if (hi < lo) return null;
    return (xb - _closeW - 3).clamp(lo, hi).toDouble();
  }

  Widget _closeButton() {
    final pal = widget.palette;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onCloseSelection,
      child: Container(
        width: _closeW,
        height: _closeW,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: pal.bg.withOpacity(0.55),
          shape: BoxShape.circle,
          border: Border.all(color: pal.pace.withOpacity(0.45), width: 1),
        ),
        child: Icon(Icons.close, size: 16, color: pal.pace.withOpacity(0.85)),
      ),
    );
  }

  Widget _modeButtons() {
    final pal = widget.palette;
    final on = widget.selectionSlide;
    Widget b(bool slide, IconData icon, String tip) {
      final active = on == slide;
      return Tooltip(
        message: tip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onSetSlide?.call(slide),
          child: Container(
            width: _btnW / 2 - 1, // less the rim
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? pal.pace.withOpacity(0.3) : Colors.transparent,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, size: 17, color: pal.pace.withOpacity(active ? 0.75 : 0.4)),
          ),
        ),
      );
    }

    return Container(
      width: _btnW,
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: pal.pace.withOpacity(0.3), width: 1),
      ),
      child: Row(children: [
        b(false, Icons.push_pin, tr('Закреплено на трассе', 'Pinned to the track')),
        b(true, Icons.swap_horiz, tr('Скользит с графиком', 'Slides with the chart')),
      ]),
    );
  }
}

/// Grips sit this far above the bottom of the plot.
const _gripDy = 18.0;

// ---------------------------------------------------------------------------
// Overview strip: whole workout HR profile + current window, tap/drag to seek.

class _Overview extends StatelessWidget {
  final ProcessedSeries series;
  final double t0, t1;
  final double? cursorT;
  final ValueChanged<double> onSeek;
  final Palette pal;
  final double left, right;
  final bool pace;
  final VoidCallback? onToggle;
  final bool laps;
  final bool land;
  final List<ViewRange> others;

  /// Width of the ♥ / ⏱ switch at the left end of the strip.
  static const switchW = 22.0;

  /// Strip: a 2 px gap above, the drawing (28 high, 26 in landscape) and the chart's own top
  /// margin (plotTop) as the 2 px gap below: 2 + 28 + 2 in portrait, 2 + 26 + 2 in landscape.
  static double padFor(bool land) => 2.0;
  static double heightFor(bool land) => land ? 28.0 : 30.0;

  const _Overview({
    this.others = const [],
    required this.series,
    required this.t0,
    required this.t1,
    required this.onSeek,
    required this.pal,
    required this.left,
    required this.right,
    this.cursorT,
    this.pace = false,
    this.onToggle,
    this.laps = false,
    this.land = false,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      final l0 = left + switchW;
      double tAt(double dx) {
        final w = box.maxWidth - l0 - right;
        final u = ((dx - l0) / w).clamp(0.0, 1.0);
        return series.tMin + u * (series.tMax - series.tMin);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          if (d.localPosition.dx < l0) {
            onToggle?.call(); // ♥ / ⏱ switch
          } else {
            onSeek(tAt(d.localPosition.dx));
          }
        },
        onHorizontalDragUpdate: (d) => onSeek(tAt(d.localPosition.dx)),
        child: CustomPaint(
          size: Size(box.maxWidth, _Overview.heightFor(land)),
          painter: _OverviewPainter(series, t0, t1, cursorT, pal, left, right, pace, laps, _Overview.padFor(land), others),
        ),
      );
    });
  }
}

class _OverviewPainter extends CustomPainter {
  final ProcessedSeries s;
  final double t0, t1;
  final double? cursorT;
  final Palette pal;
  final double left, right;
  final bool pace;
  final bool laps;
  final double pad;
  final List<ViewRange> others;
  _OverviewPainter(
      this.s, this.t0, this.t1, this.cursorT, this.pal, this.left, this.right, this.pace, this.laps, this.pad,
      [this.others = const []]);

  @override
  void paint(Canvas canvas, Size size) {
    // the plate, the switch, the laps and the line of the whole workout stand still: painted once
    ready(canvas, Offset.zero & size, ('strip', s, pal, left, right, pace, laps, pad, speedMode),
        (c) => _still(c, size),
        pad: 0);
    _frame(canvas, _place(size));
  }

  /// Inside the edge of the plate.
  Rect _place(Size size) =>
      Rect.fromLTRB(left + _Overview.switchW, pad + 1, size.width - right - 1, size.height - 1);

  void _still(Canvas canvas, Size size) {
    // a raised plate (the gap above it is left to the page's gap colour)
    paintVol(canvas, Rect.fromLTRB(0, pad, size.width, size.height), VolDeco.panel(pal.dark));
    // ♥ / ⏱ switch
    final sw = Rect.fromLTRB(left, pad, left + _Overview.switchW - 2, size.height);
    paintVol(canvas, Rect.fromLTRB(math.max(3, sw.left), sw.top + 3, sw.right, sw.bottom - 4), VolDeco.key(pal.dark).r(5));
    final tp = TextPainter(
      text: TextSpan(
          text: pace ? '⏱' : '♥',
          style: TextStyle(fontSize: 14, color: pace ? pal.pace : pal.hr)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, sw.center - Offset(tp.width / 2, tp.height / 2));

    final r = _place(size);
    final span = math.max(1.0, s.tMax - s.tMin);
    double x(double t) => r.left + (t - s.tMin) / span * r.width;

    // laps
    final lp = Paint()
      ..color = pal.muted
      ..strokeWidth = 1;
    for (final l in laps ? s.laps.skip(1) : const <LapStats>[]) {
      canvas.drawLine(Offset(x(l.startSec), r.top), Offset(x(l.startSec), r.bottom), lp);
    }

    // HR profile 90..185, or pace on the constant scale (faster = higher); a ride has its own
    var (pLo, pHi) = paceScale;
    if (pace && speedMode) {
      final fin = s.paceMin.where((v) => v.isFinite && v < 20).toList()..sort();
      if (fin.length > 10) {
        pLo = fin[(fin.length * 0.03).floor()];
        pHi = fin[(fin.length * 0.90).floor()] + 1;
      }
    }
    final path = Path();
    var st = false;
    final step = math.max(1, s.length ~/ 800);
    for (var i = 0; i < s.length; i += step) {
      final h = pace ? s.paceMin[i] : s.hr[i];
      if (h.isNaN || !h.isFinite) continue;
      final y = pace
          ? r.top + ((h - pLo) / (pHi - pLo)).clamp(0.0, 1.0) * r.height
          : r.bottom - ((h - 90) / 95).clamp(0.0, 1.0) * r.height;
      if (!st) {
        path.moveTo(x(s.t[i]), y);
        st = true;
      } else {
        path.lineTo(x(s.t[i]), y);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = pace ? pal.pace : pal.hr
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
  }

  static double _lastWidth = 0;

  void _frame(Canvas canvas, Rect r) {
    final span = math.max(1.0, s.tMax - s.tMin);
    double x(double t) => r.left + (t - s.tMin) / span * r.width;
    final win = Rect.fromLTRB(
        x(t0).clamp(r.left, r.right).toDouble(), r.top, x(t1).clamp(r.left, r.right).toDouble(), r.bottom);
    final winColor = pace ? pal.hr : pal.pace; // stands out against the line drawn
    // a raised frame, never thinner than 5 px; the line shows through it as it is
    final slider = win.width < 5 ? Rect.fromCenter(center: win.center, width: 5, height: win.height) : win;
    // other groups of loops, pale: a finger there goes to them
    for (final o in others) {
      final a = x(o.t0), b = math.max(x(o.t1), a + 5);
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(a, r.top, b, r.bottom).deflate(.5), const Radius.circular(3)),
          Paint()
            ..color = winColor.withOpacity(.5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
    // while the chart is scrolled the frame keeps its size: a ready picture goes along
    final keeps = (slider.width - _lastWidth).abs() < .05;
    _lastWidth = slider.width;
    if (keeps) {
      final w = (slider.width * 10).round() / 10;
      ready(canvas, Rect.fromLTWH(slider.left, slider.top, w, slider.height), ('frame', winColor),
          (c) => _slider(c, Rect.fromLTWH(0, 0, w, slider.height), winColor),
          glide: true);
    } else {
      _slider(canvas, slider, winColor);
    }
    if (cursorT != null) {
      final cx = x(cursorT!);
      canvas.drawLine(Offset(cx, r.top), Offset(cx, r.bottom),
          // thinner and paler than the cursor of the chart
          Paint()
            ..color = pal.cursor.withOpacity(.55)
            ..strokeWidth = 1);
    }
  }

  static void _slider(Canvas canvas, Rect slider, Color winColor) {
    final rr = RRect.fromRectAndRadius(slider.deflate(0.75), const Radius.circular(3));
    // the shadow lies only outside
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(slider.inflate(6))
      ..addRRect(rr));
    canvas.drawRRect(
        rr.shift(const Offset(0, 1.2)),
        Paint()
          ..color = const Color(0x59000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.4));
    canvas.restore();
    canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [
            Color.lerp(winColor, Colors.white, .35)!,
            Color.lerp(winColor, Colors.black, .2)!,
          ]).createShader(slider));
  }

  @override
  bool shouldRepaint(covariant _OverviewPainter o) =>
      o.t0 != t0 || o.t1 != t1 || o.cursorT != cursorT || o.others.length != others.length || o.s != s || o.pal != pal || o.left != left || o.right != right || o.pace != pace || o.laps != laps || o.pad != pad;
}

// ---------------------------------------------------------------------------

class _ChartPainter extends CustomPainter {
  final ProcessedSeries series;
  final HrZones zones;
  final bool showCadence;
  final double d0; // left edge in chart seconds
  final double pps;
  final Rival? rival; // an older workout on a stretch of this one
  final String rivalDay;
  final bool bare;
  final double? cursorT;
  final Palette pal;
  final ViewRange? selection;
  final List<ViewRange> marks;
  final Set<int> excluded;
  final bool slide;
  final double left, right;
  final String lang;
  final bool showHr, showPace, showEle;
  final bool showEff;
  final bool showPower;
  final int curve;
  final bool lapFlags;
  final double plotTop;
  final double hrLo, hrHi; // heart-rate scale
  final double speedTop; // top of the speed scale of a ride
  final (double, double) pace; // pace scale of a run

  final bool gliding; // on the move: between the pixels too

  _ChartPainter({
    this.gliding = false,
    required this.plotTop,
    required this.hrLo,
    required this.hrHi,
    required this.speedTop,
    required this.pace,
    required this.series,
    required this.zones,
    required this.showCadence,
    required this.d0,
    required this.pps,
    required this.pal,
    required this.excluded,
    this.slide = false,
    required this.left,
    required this.right,
    required this.lang,
    this.showHr = true,
    this.showPace = true,
    this.showEle = true,
    this.showEff = false,
    this.showPower = false,
    this.curve = 1,
    this.lapFlags = false,
    this.selection,
    this.marks = const [],
    this.cursorT,
    this.rival,
    this.rivalDay = '',
    this.bare = false,
  });

  final List<Rect> _placed = [];
  double _digitSize = 28;

  Color get hrColor => pal.hr;
  Color get paceColor => pal.pace;
  Color get cadColor => pal.cad;
  Color get eleFill => pal.ele;

  late Rect plot;
  late double t0, t1; // visible window in real seconds
  late double paceLo, paceHi;
  double get cadLo => speedMode ? 30.0 : 110.0; // a ride: pedal revolutions
  double get cadHi => speedMode ? 130.0 : 195.0;

  /// Left edge of the window; at rest on whole pixels of the screen, so that texts, tags and thin
  /// lines are sharp.
  late final double _d0 = () {
    if (gliding) return d0;
    final dpr = WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
    return (d0 * pps * dpr).roundToDouble() / (dpr * pps);
  }();
  double xT(double t) => plot.left + (series.toD(t) - _d0) * pps;

  /// What stands still while the chart moves under it: the pinned cursor, the sliding selection.
  double _xStill(double t) => plot.left + (series.toD(t) - d0) * pps;
  double yHr(double v) => plot.bottom - (v - hrLo) / (hrHi - hrLo) * plot.height;
  double yPace(double p) => speedMode
      ? plot.bottom - ((p > 0 ? 60 / p : 0) / speedTop).clamp(0.0, 1.0) * plot.height
      : plot.top + ((p - paceLo) / (paceHi - paceLo)).clamp(0.0, 1.0) * plot.height;
  double yCad(double c) =>
      plot.bottom - ((c - cadLo) / (cadHi - cadLo)).clamp(0.0, 1.0) * plot.height;

  @override
  void paint(Canvas canvas, Size size) {
    if (series.length < 2) return;
    plot = Rect.fromLTRB(left, plotTop, size.width - right, size.height - _L.bottom);
    _placed.clear();
    t0 = series.fromD(d0);
    t1 = series.fromD(d0 + plot.width / pps);
    _ranges();

    // what stands still while the chart moves: the ground, the zones, the figures of the side
    // scales. Painted once, then only put in its place
    _digitSize = _zoneDigits();
    ready(
        canvas,
        Offset.zero & size,
        ('chart', left, right, plotTop, hrLo, hrHi, speedTop, pace, pal, lang, speedMode,
          (showHr, showPace, !showHr && showEff ? series.eff : null, !showPace && showPower ? series.pow : null),
          [for (final z in zones.bands) '${z.low}-${z.high}'].join(' ')),
        (c) => _ground(c, size),
        pad: 10);

    canvas.save();
    canvas.clipRect(plot);
    // ready strips go along with the chart; while they are not there yet, or the zoom changes,
    // everything is drawn as it is
    if (!_Strips.lay(canvas, this, size)) _moving(canvas);
    if (showHr) _hrMaxWord(canvas);
    _cursorLine(canvas);
    _selection(canvas);
    _excludedLaps(canvas);
    _valueLabels(canvas);
    _cursor(canvas);
    _selHandles(canvas);
    _rivalPlate(canvas);
    canvas.restore();
    _lastPps = pps;

    _axes(canvas, size);
  }

  /// What goes along with the chart and depends on nothing but its place and zoom.
  void _moving(Canvas canvas) {
    _grid(canvas);
    if (showEle) _elevation(canvas);
    _pauses(canvas);
    _laps(canvas);
    if (showHr) _hrMaxLine(canvas);
    if (showEff) _effLine(canvas);
    if (showPower) _powerLine(canvas);
    if (showCadence) _cadence(canvas);
    _rivalLines(canvas);
    if (showPace) _line(canvas, 'pace', series.paceMin, yPace, (speedMode, speedTop, paceLo, paceHi), paceColor, 2.0,
        gapColor: paceColor, keep: series.paceExtSet);
    if (showHr) _line(canvas, 'hr', series.hr, (v) => yHr(v.clamp(hrLo, hrHi).toDouble()), (hrLo, hrHi), hrColor, 2.2,
        keep: series.hrExtSet,
        gapColor: pal.hrGap);
  }

  /// The same chart, [width] px of it from the place [x] (px of the strip of the whole workout), at
  /// the left edge of the canvas.
  void _stretch(Canvas canvas, double x, double width) {
    final p = _ChartPainter(
        gliding: true,
        plotTop: plotTop,
        hrLo: hrLo,
        hrHi: hrHi,
        speedTop: speedTop,
        pace: pace,
        series: series,
        zones: zones,
        showCadence: showCadence,
        d0: x / pps,
        pps: pps,
        pal: pal,
        excluded: const {},
        left: 0,
        right: 0,
        lang: lang,
        showHr: showHr,
        showPace: showPace,
        showEle: showEle,
        showEff: showEff,
        showPower: showPower,
        curve: curve,
        lapFlags: lapFlags,
        rival: rival);
    p
      ..plot = Rect.fromLTWH(0, plot.top, width, plot.height)
      ..t0 = series.fromD(p.d0)
      ..t1 = series.fromD(p.d0 + width / pps)
      .._ranges()
      .._moving(canvas);
  }

  /// Everything the look of [_moving] depends on.
  List<Object?> _stripKey() => [
        series, series.byDistance, pal, lang, plot.top, plot.bottom, hrLo, hrHi, speedTop, pace, speedMode, zones.hrMax, //
        showHr, showPace, showEle, showCadence, showEff, showPower, curve, lapFlags, GrainFade.now, rival,
      ];

  void _ground(Canvas canvas, Size size) {
    // 2 px gaps (a tone darker) above the chart and above the time / km band, a raised plate
    // like the data line
    canvas.drawRect(Offset.zero & size, Paint()..color = pal.gap);
    canvas.drawRect(Rect.fromLTRB(0, plotTop, size.width, plot.bottom), Paint()..color = pal.bg);
    paintVol(canvas, Rect.fromLTRB(0, plot.bottom + 2, size.width, size.height), VolDeco.panel(pal.dark));
    canvas.save();
    canvas.clipRect(plot);
    if (showHr) _zonesBg(canvas); // the zones are of the heart rate
    canvas.restore();
    _sideAxes(canvas, size);
  }

  TextPainter _pauseText(Pause p) => _tp('${tr('пауза', 'pause')} ${_fmtHms(p.len)}', pal.text, 10, true);
  Rect _pauseBox(double cx, TextPainter lbl) => Rect.fromCenter(
      center: Offset(cx, plot.top + plot.height * 0.45), width: lbl.width + 8, height: lbl.height + 4);

  /// Squeezed pauses: hatched band with the real pause length.
  void _pauses(Canvas c) {
    if (series.pauses.isEmpty) return;
    final fill = Paint()..color = pal.dark ? const Color(0xFF2A2A2A) : const Color(0xFFD9D7D3);
    final hatch = Paint()
      ..color = pal.muted.withOpacity(0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    void band(Canvas c, Rect r) {
      c.drawRect(r, fill);
      c.save();
      c.clipRect(r);
      final lines = Path();
      for (var x = r.left - r.height; x < r.right; x += 8) {
        lines
          ..moveTo(x, r.bottom)
          ..lineTo(x + r.height, r.top);
      }
      c.drawPath(lines, hatch);
      c.restore();
    }

    final still = _samePps(pps, _lastPps);
    for (final p in series.pauses) {
      if (p.end < t0 || p.start > t1) continue;
      final r = Rect.fromLTRB(xT(p.start), plot.top, xT(p.end), plot.bottom);
      if (r.width < 3) continue; // distance axis: a pause takes no room
      // the hatching is some fifty lines: while the zoom stays, a ready picture goes along
      still
          ? ready(c, r, ('pause', pal.dark, pal.muted), (c) => band(c, Offset.zero & r.size), pad: 0, glide: gliding)
          : band(c, r);
      final cx = r.center.dx;
      final lbl = _pauseText(p);
      final box = _pauseBox(cx, lbl);
      c.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)),
          Paint()..color = pal.tagBg.withOpacity(0.9));
      lbl.paint(c, box.topLeft + const Offset(4, 2));
      _placed.add(box);
    }
  }

  /// Stops while the watch kept recording: light band and HR recovery.
  void _stops(Canvas c) {
    for (final r in series.recoveries) {
      if (r.paused || r.end < t0 || r.start > t1) continue;
      final rect = Rect.fromLTRB(xT(r.start), plot.top, xT(r.end), plot.bottom);
      c.drawRect(rect, Paint()..color = pal.muted.withOpacity(0.12));
      final drop = r.hr0 != null && (r.hr60 ?? r.hr30 ?? r.hrEnd) != null
          ? (r.hr0! - (r.hr60 ?? r.hr30 ?? r.hrEnd)!).round()
          : null;
      final per = r.hr60 != null ? '60 ${tr('с', 's')}' : (r.hr30 != null ? '30 ${tr('с', 's')}' : _fmtHms(r.len));
      final txt = '${tr('стоп', 'stop')} ${_fmtHms(r.len)}'
          '${drop != null ? '  ♥ −$drop / $per' : ''}';
      final lbl = _tp(txt, pal.text, 10, true);
      final box = Rect.fromCenter(
          center: Offset(rect.center.dx, plot.top + plot.height * 0.3),
          width: lbl.width + 8,
          height: lbl.height + 4);
      if (_placed.any((p) => p.overlaps(box))) continue;
      c.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)),
          Paint()..color = pal.tagBg.withOpacity(0.9));
      lbl.paint(c, box.topLeft + const Offset(4, 2));
      _placed.add(box);
    }
  }

  static final _ranges95 = Expando<(double, double)>();

  /// 5th and 95th percentile, sorted out once per workout and not in every frame.
  static (double, double) _range(List<double> v, bool Function(double) ok) => _ranges95[v] ??= () {
        final fin = v.where(ok).toList()..sort();
        return fin.length < 20 ? (0.0, 0.0) : (fin[(fin.length * 0.05).floor()], fin[(fin.length * 0.95).floor()]);
      }();

  // dark yellow by day, orange at night: purple is the distance axis
  Color get effColor => pal.dark ? const Color(0xFFFFA726) : const Color(0xFFE0A800);
  Color get powColor => pal.dark ? const Color(0xFF66BB6A) : const Color(0xFF2E7D32);

  /// The heart rate is off: its side scale and the tags are given to the efficiency; those of the
  /// pace to the power.
  bool get effScale => !showHr && showEff && series.eff.isNotEmpty;
  bool get powScale => !showPace && showPower && series.pow.isNotEmpty;

  static bool _isPos(double x) => x.isFinite && x > 0;

  /// Height of a value on its own scale: nine tenths of the plot from the 5th to the 95th percentile.
  double _yOwn(List<double> v, double x) {
    final (lo, hi) = _range(v, _isPos);
    if (hi - lo < 1e-6) return plot.center.dy;
    return plot.bottom - ((x - lo) / (hi - lo)).clamp(-0.05, 1.05) * plot.height * 0.9 - plot.height * 0.05;
  }

  /// Figures of such a scale at the side.
  void _ownScale(Canvas c, List<double> v, Color col, List<double> steps, int digits, {required bool onLeft}) {
    final (lo0, hi0) = _range(v, _isPos);
    if (hi0 - lo0 < 1e-6) return;
    final px = plot.height * 0.9 / (hi0 - lo0);
    final step = steps.firstWhere((s) => s * px >= 22, orElse: () => steps.last);
    // the line may go a twentieth beyond both ends
    final lo = lo0 - (hi0 - lo0) * .05, hi = hi0 + (hi0 - lo0) * .05;
    for (var x = (lo / step).ceil() * step; x <= hi; x += step) {
      final y = _yOwn(v, x);
      if (y < plot.top + 6 || y > plot.bottom - 6) continue;
      _text(c, Lang.num(x.toStringAsFixed(digits)), Offset(onLeft ? left - _L.gap : plot.right + _L.gap, y), col,
          _L.font,
          right: onLeft, vcenter: true);
    }
  }

  /// Efficiency: metres per heartbeat, own scale (5th..95th percentile).
  void _effLine(Canvas c) {
    final v = series.eff;
    if (v.isEmpty) return;
    final (lo, hi) = _range(v, _isPos);
    if (hi - lo < 1e-6) return;
    final color = effColor;
    _line(
        c,
        'eff',
        v,
        (x) => _yOwn(v, x),
        (lo, hi),
        color,
        1.6,
        gapColor: color.withOpacity(0.5));
  }

  /// Running power: watts, own scale (5th..95th percentile of the non-zero samples).
  void _powerLine(Canvas c) {
    final v = series.pow;
    if (v.isEmpty) return;
    final (lo, hi) = _range(v, _isPos);
    if (hi - lo < 1e-6) return;
    final color = powColor;
    _line(
        c,
        'power',
        v,
        (x) => _yOwn(v, x),
        (lo, hi),
        color,
        1.6,
        gapColor: color.withOpacity(0.5));
  }

  void _excludedLaps(Canvas c) {
    if (excluded.isEmpty) return;
    final p = Paint()..color = pal.excluded;
    final lbl = _tp(tr('нерабочий', 'not working'), pal.zoneDigit, math.max(11.0, _digitSize / 2), true);
    for (final l in series.laps) {
      if (!excluded.contains(l.index)) continue;
      if (l.endSec < t0 || l.startSec > t1) continue;
      final r = Rect.fromLTRB(xT(l.startSec), plot.top, xT(l.endSec), plot.bottom);
      c.drawRect(r, p);
      // label in the middle of the part on screen
      final vis = r.intersect(plot);
      if (vis.width < lbl.width + 12) continue;
      final box = Rect.fromCenter(
          center: Offset(vis.center.dx, plot.top + plot.height * 0.62), width: lbl.width, height: lbl.height);
      if (_placed.any((q) => q.overlaps(box))) continue;
      lbl.paint(c, box.topLeft);
    }
  }


  /// The selected stretch stays clear; everything around it fades towards the background.
  void _selection(Canvas c) {
    if (marks.isNotEmpty) {
      _marks(c);
      return;
    }
    final sel = selection;
    if (sel == null || sel.t1 < t0 || sel.t0 > t1) return;
    final at = slide ? _xStill : xT;
    final r = Rect.fromLTRB(at(sel.t0), plot.top, at(sel.t1), plot.bottom);
    final veil = Paint()..color = pal.bg.withOpacity(0.62);
    if (r.left > plot.left) c.drawRect(Rect.fromLTRB(plot.left, plot.top, math.min(r.left, plot.right), plot.bottom), veil);
    if (r.right < plot.right) c.drawRect(Rect.fromLTRB(math.max(r.right, plot.left), plot.top, plot.right, plot.bottom), veil);
    final edge = Paint()
      ..color = pal.pace
      ..strokeWidth = 2;
    c.drawLine(r.topLeft, r.bottomLeft, edge);
    c.drawLine(r.topRight, r.bottomRight, edge);
  }

  /// Several picked stretches: each stays clear with its edges, the rest fades.
  void _marks(Canvas c) {
    final veil = Paint()..color = pal.bg.withOpacity(0.62);
    final edge = Paint()
      ..color = pal.pace
      ..strokeWidth = 2;
    var x = plot.left;
    for (final m in marks) {
      final a = xT(m.t0).clamp(plot.left, plot.right).toDouble();
      final b = xT(m.t1).clamp(plot.left, plot.right).toDouble();
      if (a > x) c.drawRect(Rect.fromLTRB(x, plot.top, a, plot.bottom), veil);
      if (m.t1 >= t0 && m.t0 <= t1) {
        if (a > plot.left) c.drawLine(Offset(a, plot.top), Offset(a, plot.bottom), edge);
        if (b < plot.right) c.drawLine(Offset(b, plot.top), Offset(b, plot.bottom), edge);
      }
      x = math.max(x, b);
    }
    if (x < plot.right) c.drawRect(Rect.fromLTRB(x, plot.top, plot.right, plot.bottom), veil);
  }

  /// Grips: edges (resize) and centre (move).
  void _selHandles(Canvas c) {
    final sel = selection;
    if (sel == null || sel.t1 < t0 || sel.t0 > t1) return;
    final at = slide ? _xStill : xT;
    final xa = at(sel.t0), xb = at(sel.t1);
    // outlined, see-through grips low in the chart
    final y = plot.bottom - _gripDy;
    // as see-through as the pin / slide switch
    final col = pal.pace.withOpacity(0.45);
    final line = Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // ears: only the outer half of each grip, sticking out of the selection
    const r = 10.4;
    c.drawArc(Rect.fromCircle(center: Offset(xa, y), radius: r), math.pi / 2, math.pi, false, line);
    c.drawArc(Rect.fromCircle(center: Offset(xb, y), radius: r), -math.pi / 2, math.pi, false, line);
    if (!slide && xb - xa > 40) {
      final ctr = Offset((xa + xb) / 2, y);
      c.drawCircle(ctr, 13, line);
      // ↔ drawn with the same line
      final a = ctr.translate(-7.2, 0), b = ctr.translate(7.2, 0);
      c.drawLine(a, b, line);
      c.drawPath(
          Path()
            ..moveTo(a.dx + 3.9, a.dy - 3.9)
            ..lineTo(a.dx, a.dy)
            ..lineTo(a.dx + 3.9, a.dy + 3.9)
            ..moveTo(b.dx - 3.9, b.dy - 3.9)
            ..lineTo(b.dx, b.dy)
            ..lineTo(b.dx - 3.9, b.dy + 3.9),
          line);
    }
  }

  void _ranges() {
    // the speed scale starts from standing still: no pace is cut off
    paceLo = speedMode ? 0 : pace.$1;
    paceHi = speedMode ? double.infinity : pace.$2;
  }

  /// Size of the big zone digits, fixed on screen: all the size of the zone-4 digit
  /// (the narrowest band); 5 sits at the bottom of its band, 1 at the top,
  /// so the column of digits stays together
  double _zoneDigits() {
    double sizeOf(int k) {
      final z = zones.bands[k];
      final top = yHr(math.min(z.high.toDouble(), hrHi));
      final bot = yHr(math.max(z.low.toDouble(), hrLo));
      return math.min(28.0, (bot - top) * 0.8);
    }

    var size = 28.0;
    if (zones.bands.length >= 4 && sizeOf(3) >= 11) {
      size = sizeOf(3);
    } else {
      for (var k = 0; k < zones.bands.length; k++) {
        final s = sizeOf(k);
        if (s >= 11) size = math.min(size, s);
      }
    }
    return size;
  }

  void _zonesBg(Canvas c) {
    for (var k = 0; k < zones.bands.length; k++) {
      final z = zones.bands[k];
      final top = yHr(math.min(z.high.toDouble(), hrHi));
      final bot = yHr(math.max(z.low.toDouble(), hrLo));
      if (bot <= top) continue;
      c.drawRect(Rect.fromLTRB(plot.left, top, plot.right, bot),
          Paint()..color = zoneColorOf(pal.zones, k, zones.bands.length));
    }
    final line = Paint()
      ..color = pal.zoneLine
      ..strokeWidth = 0.8;
    for (final z in zones.bands.skip(1)) {
      final y = yHr(z.low.toDouble());
      c.drawLine(Offset(plot.left, y), Offset(plot.right, y), line);
    }
    final size = _digitSize;
    final last = zones.bands.length - 1;
    for (var k = 0; k < zones.bands.length; k++) {
      final z = zones.bands[k];
      final top = yHr(math.min(z.high.toDouble(), hrHi));
      final bot = yHr(math.max(z.low.toDouble(), hrLo));
      if (bot - top < 14) continue;
      final y = k == last
          ? bot - size * 0.62
          : k == 0
              ? top + size * 0.62
              : (top + bot) / 2;
      _text(c, '${k + 1}', Offset(plot.left + 14, y), pal.zoneDigit, size, bold: true, center: true);
    }
  }

  void _grid(Canvas c) {
    Paint pen(Color col) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    // 10-second lines (faint)
    if (pps * 10 >= 5) {
      final lines = Path();
      for (var t = (t0 / 10).ceil() * 10.0; t <= t1; t += 10) {
        if (t % 60 == 0 || series.pauseAt(t) != null) continue;
        final x = xT(t);
        lines
          ..moveTo(x, plot.top)
          ..lineTo(x, plot.bottom);
      }
      c.drawPath(lines, pen(pal.grid10));
    }
    // minute lines (strong)
    final mStep = pps * 60 >= 6 ? 60.0 : (pps * 300 >= 6 ? 300.0 : 600.0);
    final lines = Path();
    for (var t = (t0 / mStep).ceil() * mStep; t <= t1; t += mStep) {
      if (series.pauseAt(t) != null) continue;
      final x = xT(t);
      lines
        ..moveTo(x, plot.top)
        ..lineTo(x, plot.bottom);
    }
    c.drawPath(lines, pen(pal.gridMin));
  }

  double _eleY(double e) {
    final (lo, hi) = series.eleRange;
    return plot.bottom - 2 - (e - lo) / (hi - lo) * plot.height * 0.22;
  }

  /// Same zoom as in the frame before (or as good as): what is laid out then can be kept.
  static bool _samePps(double a, double b) => (a - b).abs() <= b * 1e-6;
  static double _lastPps = 0; // of the frame before
  static _EleShape? _ele;

  void _elevation(Canvas c) {
    final x0 = _d0 * pps, w = plot.width; // place on the endless strip of the whole workout, px
    final total = series.toD(series.t.last) * pps;
    var e = _ele;
    if (e == null || !e.fits(this, math.max(0.0, x0), math.min(total, x0 + w))) {
      e?.dispose();
      // while the zoom changes, only what is seen; else a width more on each side, so that
      // scrolling and playback just move the ready shape
      final more = _samePps(pps, _lastPps) ? w : 2.0;
      e = _ele = _EleShape(this, math.max(0.0, x0 - more), math.min(total, x0 + w + more));
    }
    c.save();
    c.translate(plot.left + e.from - x0, 0);
    e.draw(c, x0 - e.from, w);
    c.restore();
  }

  void _laps(Canvas c) {
    if (!lapFlags) return;
    final col = pal.dark ? const Color(0xFF9E9E9E) : const Color(0xFF8D8D8D);
    final p = Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final dashes = Path();
    for (final l in series.laps) {
      if (l.startSec < t0 - 1 || l.startSec > t1 + 1) continue;
      final x = xT(l.startSec);
      if (l.index > 1) {
        _dashInto((_) => dashes, [Offset(x, plot.top), Offset(x, plot.bottom)], 7, 4);
      }
    }
    c.drawPath(dashes, p);
    // numbered flag at the top of the line, as on the map
    final pole = Paint()..color = pal.dark ? const Color(0xFFB0BEC5) : const Color(0xFF37474F);
    final cloth = Paint()..color = const Color(0xFFE53935);
    for (final l in series.laps) {
      if (l.startSec < t0 - 1 || l.startSec > t1 + 1) continue;
      final x = math.max(plot.left + 1, xT(l.startSec));
      final tp = _tp('${l.index}', Colors.white, 9.5, true);
      final w = math.max(16.0, tp.width + 6);
      final top = plot.top + 2;
      c.drawRect(Rect.fromLTWH(x - 1, top, 2, 24), pole);
      final f = Rect.fromLTWH(x + 1, top, w, 13);
      c.drawRect(f, cloth);
      tp.paint(c, f.center - Offset(tp.width / 2, tp.height / 2));
      _placed.add(Rect.fromLTRB(x - 2, top, f.right + 1, top + 25));
    }
  }

  static final Map<String, _LineShape> _lines = {};

  /// Solid polyline over the data; holes (NaN or time gaps > 15 s) are
  /// bridged with a dashed segment in [gapColor]. Laid out once for a wide stretch and then only
  /// moved, as the ground under it. [scale]: what the heights depend on, besides the plot.
  void _line(Canvas c, String name, List<double> v, double Function(double) y, Object scale, Color color, double w,
      {required Color gapColor, bool dashedAll = false, Set<int>? keep}) {
    final x0 = _d0 * pps, total = series.toD(series.t.last) * pps;
    final from = math.max(0.0, x0), to = math.min(total, x0 + plot.width);
    final key = [v, series.byDistance, plot.top, plot.bottom, scale, curve];
    var l = _lines[name];
    if (l == null || !l.fits(key, pps, from, to)) {
      final more = _samePps(pps, _lastPps) ? plot.width : 2.0;
      final f = math.max(0.0, x0 - more), t = math.min(total, x0 + plot.width + more);
      final (solid, gaps) = _lineShape(v, y, f, t, dashedAll: dashedAll, keep: keep);
      l = _lines[name] = _LineShape(key, pps, f, t, solid, gaps);
    }
    c.save();
    c.translate(plot.left + l.from - x0, 0);
    final sp = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeJoin = StrokeJoin.round
      // the pieces meet as the parts of one line do; dashes are never cut
      ..strokeCap = dashedAll ? StrokeCap.butt : StrokeCap.round
      ..isAntiAlias = true;
    l.solid.draw(c, sp, x0 - l.from, x0 - l.from + plot.width);
    final g = l.gaps;
    if (g != null) {
      c.drawPath(
          g,
          Paint()
            ..color = gapColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = w
            ..isAntiAlias = true);
    }
    c.restore();
  }

  /// The line itself and the dashes over its holes, for [from]..[to] px of the strip, in px from
  /// [from].
  (_Pieces, Path?) _lineShape(List<double> v, double Function(double) y, double from, double to,
      {required bool dashedAll, Set<int>? keep}) {
    final a = math.max(0, series.lowerBound(series.fromD(from / pps)) - 1);
    final b = math.min(series.length - 1, series.lowerBound(series.fromD(to / pps)) + 1);
    double xOf(double t) => series.toD(t) * pps - from;
    // thinning step on a fixed index grid (power of two): points stay put
    // while panning, so the line does not "breathe"
    var step = 1;
    if (!dashedAll && curve > 0 && series.length > 1) {
      final each = (xOf(series.t.last) - xOf(series.t.first)).abs() / (series.length - 1);
      final need = each > 0 ? _thinPx[curve.clamp(0, 4)] / each : 1.0;
      while (step < need) {
        step *= 2;
      }
    }
    // extend past the window (aligned to the grid) so the edges are stable
    // and gaps at the edges are bridged too
    var a2 = math.max(0, (a ~/ step) * step - 2 * step),
        b2 = math.min(series.length - 1, b + 2 * step);
    // dashes start anew at the same points of the workout, whatever stretch is laid out: the
    // strips meet without a break
    const mend = 64;
    if (dashedAll) a2 = (a2 ~/ mend) * mend;
    while (a2 > 0 && v[a2].isNaN) {
      a2--;
    }
    while (b2 < series.length - 1 && v[b2].isNaN) {
      b2++;
    }
    final runs = <List<Offset>>[];
    final runIdx = <List<int>>[];
    final gaps = <List<Offset>>[];
    var run = <Offset>[];
    var idx = <int>[];
    Offset? last;
    double? lastT;
    for (var i = a2; i <= b2; i++) {
      final val = v[i];
      if (val.isNaN) continue;
      final t = series.t[i];
      final p = Offset(xOf(t), y(val));
      if (last != null) {
        final hole = (i > 0 && v[i - 1].isNaN) || (t - lastT! > 15);
        if (hole) {
          gaps.add([last, p]);
          if (run.length > 1) {
            runs.add(run);
            runIdx.add(idx);
          }
          run = <Offset>[];
          idx = <int>[];
        }
      }
      run.add(p);
      idx.add(i);
      last = p;
      lastT = t;
    }
    if (run.length > 1) {
      runs.add(run);
      runIdx.add(idx);
    }

    final solid = _Pieces();
    for (var k = 0; k < runs.length; k++) {
      final r = runs[k];
      if (dashedAll) {
        final ix = runIdx[k];
        for (var n = 0; n < r.length - 1;) {
          var m = n + 1;
          while (m < r.length - 1 && ix[m] % mend != 0) {
            m++;
          }
          _dashInto(solid.at, r.sublist(n, m + 1), 6, 4);
          n = m;
        }
      } else if (curve <= 0 || r.length < 3) {
        solid.addLine(dense(r));
      } else {
        _curveInto(solid, dense(_thin(r, runIdx[k], keep ?? const {}, step)));
      }
    }
    if (gaps.isEmpty) return (solid, null);
    final gpath = Path();
    for (final g in gaps) {
      _dashInto((_) => gpath, g, 5, 4);
    }
    return (solid, gpath);
  }

  /// Minimum spacing (px) of points kept for the curve per smoothness level.
  static const _thinPx = [0.0, 3.0, 6.0, 10.0, 16.0];

  /// Of the points that fall into the same half a pixel across, the first, the highest, the lowest
  /// and the last: on a wide stretch there are more points than pixels.
  static List<Offset> dense(List<Offset> p) {
    if (p.length < 8 || (p.last.dx - p.first.dx) * 2 > p.length) return p;
    final out = <Offset>[];
    var a = 0;
    while (a < p.length) {
      final cell = (p[a].dx * 2).floor();
      var b = a, lo = a, hi = a;
      while (b + 1 < p.length && (p[b + 1].dx * 2).floor() == cell) {
        b++;
        if (p[b].dy < p[lo].dy) lo = b;
        if (p[b].dy > p[hi].dy) hi = b;
      }
      final (m, n) = lo < hi ? (lo, hi) : (hi, lo);
      out.add(p[a]);
      if (m > a) out.add(p[m]);
      if (n > m) out.add(p[n]);
      if (b > n) out.add(p[b]);
      a = b + 1;
    }
    return out;
  }

  /// Keeps every [step]-th sample (absolute index), and always keeps the ends and the
  /// peaks / troughs in [keep], so a smoother line never cuts a real peak.
  static List<Offset> _thin(List<Offset> p, List<int> idx, Set<int> keep, int step) {
    if (step <= 1 || p.length < 3) return p;
    final out = <Offset>[p.first];
    for (var i = 1; i < p.length - 1; i++) {
      if (idx[i] % step == 0 || keep.contains(idx[i])) out.add(p[i]);
    }
    out.add(p.last);
    return out;
  }

  /// Smooth curve through every point (Catmull-Rom as cubic Béziers). Control
  /// points stay within each segment, so the curve never overshoots a point:
  /// peaks keep their true height.
  static void _curveInto(_Pieces to, List<Offset> p) {
    if (p.length < 3) {
      to.addLine(p);
      return;
    }
    Path? now;
    for (var i = 0; i < p.length - 1; i++) {
      final path = to.at(p[i].dx);
      if (!identical(path, now)) {
        now = path;
        path.moveTo(p[i].dx, p[i].dy);
      }
      to.reach(p[i].dx, p[i + 1].dx);
      final p0 = p[math.max(0, i - 1)], p1 = p[i], p2 = p[i + 1];
      final p3 = p[math.min(p.length - 1, i + 2)];
      var c1 = p1 + (p2 - p0) / 6;
      var c2 = p2 - (p3 - p1) / 6;
      final lo = math.min(p1.dy, p2.dy), hi = math.max(p1.dy, p2.dy);
      final l = math.min(p1.dx, p2.dx), r = math.max(p1.dx, p2.dx);
      c1 = Offset(c1.dx.clamp(l, r).toDouble(), c1.dy.clamp(lo, hi).toDouble());
      c2 = Offset(c2.dx.clamp(l, r).toDouble(), c2.dy.clamp(lo, hi).toDouble());
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }
  }

  void _cadence(Canvas c) {
    _line(c, 'cad', series.cad, yCad, (cadLo, cadHi), cadColor.withOpacity(0.85), 1.6,
        gapColor: cadColor.withOpacity(0.45), dashedAll: true);
  }

  void _hrMaxLine(Canvas c) {
    final m = zones.hrMax.toDouble();
    if (m < hrLo || m > hrHi) return;
    final y = yHr(m);
    // fine dots that belong to the chart: they go along with it
    const step = 4.0;
    c.drawPoints(
        ui.PointMode.points,
        [for (var x = plot.left - (d0 * pps) % step; x < plot.right + step; x += step) Offset(x, y)],
        Paint()
          ..color = hrColor.withOpacity(.75)
          ..strokeWidth = 1.3
          ..strokeCap = StrokeCap.round);
  }

  void _hrMaxWord(Canvas c) {
    final m = zones.hrMax.toDouble();
    if (m < hrLo || m > hrHi) return;
    _text(c, '${tr('макс', 'max')} ${zones.hrMax}', Offset(plot.left + 4, yHr(m) - 13), hrColor, 9.5);
  }

  /// Appends a dashed version of polyline [pts] to [out] (cheap: no PathMetrics).
  static void _dashInto(Path Function(double x) to, List<Offset> pts, double on, double off) {
    var out = to(pts.first.dx);
    var drawing = true;
    var left = on; // length left in the current dash/gap
    for (var k = 1; k < pts.length; k++) {
      var a = pts[k - 1];
      final b = pts[k];
      var segLen = (b - a).distance;
      if (segLen == 0) continue;
      final dir = (b - a) / segLen;
      if (drawing) out.moveTo(a.dx, a.dy);
      while (segLen > 0) {
        final step = math.min(left, segLen);
        final nxt = a + dir * step;
        if (drawing) out.lineTo(nxt.dx, nxt.dy);
        a = nxt;
        segLen -= step;
        left -= step;
        if (left <= 0) {
          drawing = !drawing;
          left = drawing ? on : off;
          if (drawing) {
            out = to(a.dx); // a dash is whole in one piece
            out.moveTo(a.dx, a.dy);
          }
        }
      }
    }
  }

  static _Labels? _labels;

  static final _tagShadow = Paint()
    ..color = const Color(0x4D000000)
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2);
  // all tags are of one height: one gradient does for them all
  static Paint _tagFill(Color a, Color b) =>
      Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, 14), [a, b]);
  static final _tagDay = _tagFill(const Color(0xFFFFFFFF), const Color(0xFFDDE1E6));
  static final _tagNight = _tagFill(const Color(0xFF45484D), const Color(0xFF1C1D1F));

  /// Values at the lines. Which ones are shown, and on which side of the line, is worked out for
  /// the whole workout at once: they used to depend on the edge of the window and flashed while
  /// the chart moved.
  void _valueLabels(Canvas c) {
    final x0 = _d0 * pps, w = plot.width;
    var l = _labels;
    if (l == null || !l.fits(this, x0, x0 + w)) {
      final all = _samePps(pps, _lastPps);
      l = _labels = _Labels(this, all ? double.negativeInfinity : x0 - 60, all ? double.infinity : x0 + w + 60);
    }
    final dx = plot.left - x0;
    // raised: a soft shadow, light from above; [r] is the box, its top at zero
    void plate(Canvas c, _Tag t, Rect box) {
      final r = RRect.fromRectAndRadius(box, const Radius.circular(3));
      c.drawRRect(r.shift(const Offset(0, 1.3)), _tagShadow);
      c.drawRRect(r, pal.dark ? _tagNight : _tagDay);
      c.drawRRect(
          r,
          _stroke
            ..color = t.color
            ..strokeWidth = 0.7);
      t.tp.paint(c, Offset(box.left + 3, 1));
    }

    final still = _samePps(pps, _lastPps); // while the zoom changes, every tag is new in every frame
    void draw(_Tag t, Rect box) {
      if (still) {
        ready(c, box, (t.tp, t.color, pal.dark), (c) => plate(c, t, Offset.zero & box.size), pad: 5, glide: gliding);
        return;
      }
      c.save();
      c.translate(0, box.top);
      plate(c, t, box.shift(Offset(0, -box.top)));
      c.restore();
    }

    // tags at the very edge are held back to be seen whole, unless another one stands there
    final near = <Rect>[], held = <(_Tag, Rect)>[];
    for (final t in l.tags) {
      if (t.x < x0 || t.x > x0 + w) continue;
      final box = t.box.translate(dx, 0);
      final left = box.left.clamp(plot.left + 1, math.max(plot.left + 1, plot.right - box.width - 1)).toDouble();
      if (left != box.left) {
        held.add((t, Rect.fromLTWH(left, box.top, box.width, box.height)));
        continue;
      }
      if (box.left < plot.left + 60 || box.right > plot.right - 60) near.add(box);
      draw(t, box);
    }
    for (final (t, box) in held) {
      if (near.any((r) => r.overlaps(box))) continue;
      near.add(box);
      draw(t, box);
    }
    for (final (at, tp) in l.digits) {
      if (at.dx + tp.width > x0 && at.dx < x0 + w) tp.paint(c, at.translate(dx, 0));
    }
  }

  /// The line of the cursor: pale, under the lines and the values of the chart.
  void _cursorLine(Canvas c) {
    final ct = cursorT;
    if (ct == null || ct < t0 || ct > t1) return;
    final x = _xStill(ct);
    c.drawLine(
        Offset(x, plot.top),
        Offset(x, plot.bottom),
        Paint()
          ..color = pal.cursor.withOpacity(.4)
          ..strokeWidth = 1.2);
  }

  /// The dots of the cursor on the lines.
  void _cursor(Canvas c) {
    final ct = cursorT;
    if (ct == null || ct < t0 || ct > t1) return;
    final x = _xStill(ct);
    final i = series.indexNearTime(ct);
    void dot(double y, Color col) {
      c.drawCircle(Offset(x, y), 5, Paint()..color = pal.tagBg);
      c.drawCircle(Offset(x, y), 3.5, Paint()..color = col);
    }

    if (effScale && series.eff[i].isFinite) dot(_yOwn(series.eff, series.eff[i]), effColor);
    if (powScale && series.pow[i].isFinite && series.pow[i] > 0) dot(_yOwn(series.pow, series.pow[i]), powColor);
    if (showHr && !series.hr[i].isNaN) dot(yHr(series.hr[i].clamp(hrLo, hrHi).toDouble()), hrColor);
    if (showPace && series.paceMin[i].isFinite) dot(yPace(series.paceMin[i]), paceColor);
    if (showCadence && !series.cad[i].isNaN) dot(yCad(series.cad[i]), cadColor);
  }

  /// The plate on the cursor as it lies on the chart now: its right end is the cross.
  static Rect? rivalPlate;
  static (Object, TextPainter)? _rivalText;

  Color _pale(Color c) => Color.lerp(c, pal.dark ? Colors.white : Colors.black, .35)!;

  /// The older workout at the same places: its pace and heart rate, pale, under the lines of this one.
  void _rivalLines(Canvas c) {
    final r = rival;
    if (r == null || r.t1 < t0 || r.t0 > t1) return;
    final x0 = plot.left - d0 * pps;
    void line(List<double> v, double Function(double) y, Color col) {
      final path = Path();
      var on = false;
      for (var k = 0; k < r.mine.length; k++) {
        // one point more on each side, for the line to reach the edge
        if (!v[k].isFinite) {
          on = false;
          continue;
        }
        if (k + 1 < r.mine.length && r.mine[k + 1] < t0 || k > 0 && r.mine[k - 1] > t1) continue;
        final x = x0 + series.toD(r.mine[k]) * pps, at = y(v[k]);
        on ? path.lineTo(x, at) : path.moveTo(x, at);
        on = true;
      }
      c.drawPath(
          path,
          Paint()
            ..color = _pale(col).withOpacity(.62)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeJoin = StrokeJoin.round);
    }

    if (showPace) line(r.pace, yPace, paceColor);
    if (showHr) line(r.hr, (v) => yHr(v.clamp(hrLo, hrHi).toDouble()), hrColor);
  }

  /// On the cursor: the day, pace and heart rate of the older workout at this place, and who is ahead.
  void _rivalPlate(Canvas c) {
    final r = rival, ct = cursorT;
    rivalPlate = null;
    if (r == null || ct == null || !r.at(ct)) return;
    final x = _xStill(ct), k = r.index(ct), g = r.behind(ct), s = g.abs().round();
    void dot(double y, Color col) {
      c.drawCircle(Offset(x, y), 3.4, Paint()..color = pal.tagBg);
      c.drawCircle(Offset(x, y), 2.4, Paint()..color = _pale(col));
    }

    if (showPace && r.pace[k].isFinite) dot(yPace(r.pace[k]), paceColor);
    if (showHr && r.hr[k].isFinite) dot(yHr(r.hr[k].clamp(hrLo, hrHi).toDouble()), hrColor);

    final behind = g > 0 && s > 0;
    final col = behind
        ? (pal.dark ? const Color(0xFFFF8A80) : const Color(0xFFC62828))
        : (pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32));
    final key = (r, k, s, behind, pal, lang, speedMode);
    if (_rivalText?.$1 != key) {
      final word = s == 0
          ? tr('вровень', 'level')
          : '${behind ? tr('ты позади', 'you are behind') : tr('ты впереди', 'you are ahead')} ${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
      _rivalText = (
        key,
        TextPainter(
            text: TextSpan(style: const TextStyle(fontSize: 12, height: 1.25, fontWeight: FontWeight.w800), children: [
              TextSpan(text: '$rivalDay  ', style: TextStyle(color: pal.muted)),
              TextSpan(text: r.pace[k].isFinite ? _fmtPace(r.pace[k]) : '–', style: TextStyle(color: paceColor)),
              TextSpan(text: r.hr[k].isFinite ? '  ${r.hr[k].round()}' : '  –', style: TextStyle(color: hrColor)),
              TextSpan(text: '\n$word', style: TextStyle(color: col)),
            ]),
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr)
          ..layout()
      );
    }
    final tp = _rivalText!.$2, w = tp.width + (bare ? 14 : 38);
    final left = (x - w / 2).clamp(plot.left + 2, math.max(plot.left + 2, plot.right - w - 2)).toDouble();
    final box = Rect.fromLTWH(left, plot.top + 5, w, tp.height + 6), b = RRect.fromRectAndRadius(box, const Radius.circular(5));
    c.drawRRect(b, Paint()..color = pal.dark ? const Color(0xF0222222) : const Color(0xF5FFFFFF));
    c.drawRRect(
        b.deflate(.5),
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    tp.paint(c, Offset(box.left + 7, box.center.dy - tp.height / 2));
    if (bare) return;
    rivalPlate = box.inflate(5);
    final q = Offset(box.right - 14, box.center.dy), p = Paint()
      ..color = pal.muted
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    c.drawLine(q + const Offset(-4.5, -4.5), q + const Offset(4.5, 4.5), p);
    c.drawLine(q + const Offset(4.5, -4.5), q + const Offset(-4.5, 4.5), p);
  }

  void _sideAxes(Canvas c, Size size) {
    // HR ticks (left) or a thin strip when folded
    if (!showHr) {
      if (effScale && left > _L.collapsed) {
        _ownScale(c, series.eff, effColor, const [.01, .02, .05, .1, .2, .5, 1, 2], 2, onLeft: true);
      } else if (left <= _L.collapsed) {
        c.drawRect(Rect.fromLTRB(1, plot.top, left - 2, plot.bottom),
            Paint()..color = (effScale ? effColor : pal.muted).withOpacity(0.45));
      }
    } else if (left > _L.collapsed) {
      for (var v = (hrLo / 10).ceil() * 10.0; v <= hrHi; v += 10) {
        final y = yHr(v);
        _text(c, '${v.round()}', Offset(left - _L.gap, y), hrColor, _L.font,
            right: true, vcenter: true);
      }
    } else {
      c.drawRect(Rect.fromLTRB(1, plot.top, left - 2, plot.bottom),
          Paint()..color = hrColor.withOpacity(0.45));
    }
    // pace ticks (right)
    if (!showPace) {
      if (powScale && right > _L.collapsed) {
        _ownScale(c, series.pow, powColor, const [5, 10, 20, 50, 100, 200], 0, onLeft: false);
      } else if (right <= _L.collapsed) {
        c.drawRect(Rect.fromLTRB(plot.right + 2, plot.top, size.width - 1, plot.bottom),
            Paint()..color = (powScale ? powColor : pal.muted).withOpacity(0.45));
      }
    } else if (right > _L.collapsed) {
      if (speedMode) {
        // every 5 km/h; every 10 where the labels would touch (landscape)
        final step = plot.height * 5 / speedTop >= 13 ? 5.0 : 10.0;
        for (var v = 0.0; v <= speedTop; v += step) {
          final y = plot.bottom - v / speedTop * plot.height;
          _text(c, '${v.round()}', Offset(plot.right + _L.gap, y), paceColor, _L.font, vcenter: true);
        }
      }
      final pStep = (paceHi - paceLo) > 6 ? 1.0 : 0.5;
      for (var p = (paceLo / pStep).ceil() * pStep; !speedMode && p <= paceHi; p += pStep) {
        _text(c, _fmtPace(p), Offset(plot.right + _L.gap, yPace(p)), paceColor, _L.font,
            vcenter: true);
      }
    } else {
      c.drawRect(Rect.fromLTRB(plot.right + 2, plot.top, size.width - 1, plot.bottom),
          Paint()..color = paceColor.withOpacity(0.45));
    }

  }

  void _axes(Canvas c, Size size) {
    // the cursor goes on through the scales, under their figures
    final ct = cursorT;
    if (ct != null && ct >= t0 && ct <= t1) {
      final x = _xStill(ct);
      c.drawLine(
          Offset(x, plot.bottom + 3),
          Offset(x, size.height - 1),
          Paint()
            ..color = pal.cursor.withOpacity(.4)
            ..strokeWidth = 1.2);
    }
    // time row
    const tSteps = [10.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1200.0];
    var ts = tSteps.last;
    for (final s in tSteps) {
      if (s * pps >= 48) {
        ts = s;
        break;
      }
    }
    const timeRowY = 4.0; // top of the time digits under the plot
    const distRowY = 17.0; // top of the distance digits
    final digitH = _tp('0', pal.timeAxis, 10, true).height;
    final tLabels = <List<double>>[]; // [left, right] of every time label drawn
    var lastTx = -1e9;
    for (var t = (t0 / ts).ceil() * ts; t <= t1; t += ts) {
      if (series.pauseAt(t) != null) continue;
      final x = xT(t);
      if (x - lastTx < 40) continue;
      if (x < _L.axisBtn + 14) continue; // under the axis buttons
      lastTx = x;
      final label = _fmtHms(t);
      final w = _tp(label, pal.timeAxis, 10, true).width;
      tLabels.add([x - w / 2, x + w / 2]);
      _text(c, label, Offset(x, plot.bottom + timeRowY),
          pal.timeAxis, 10,
          center: true, bold: true);
    }
    // short ticks in the gaps between the time digits; their step follows the zoom like the digits:
    // the finest even part of the digit step that stays at least 12 px apart
    {
      const tTicks = [5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 600.0];
      double? tk;
      for (final s0 in tTicks) {
        if (s0 >= ts) break;
        final n = ts / s0;
        if ((n - n.round()).abs() > 1e-6) continue;
        if (s0 * pps >= 12) {
          tk = s0;
          break;
        }
      }
      if (tk != null) {
        final paint = Paint()
          ..color = pal.timeAxis
          ..strokeWidth = 1;
        final cy = plot.bottom + timeRowY + digitH / 2;
        var lastX = -1e9;
        final ticks = <Offset>[];
        for (var t = (t0 / tk).ceil() * tk; t <= t1; t += tk) {
          if (series.pauseAt(t) != null) continue;
          final x = xT(t);
          if (x < _L.axisBtn + 14) continue;
          if (x - lastX < 3) continue; // stops on the distance axis squeeze them together
          if (tLabels.any((r) => x >= r[0] - 3 && x <= r[1] + 3)) continue;
          lastX = x;
          ticks
            ..add(Offset(x, cy - 2))
            ..add(Offset(x, cy + 2));
        }
        c.drawPoints(ui.PointMode.lines, ticks, paint);
      }
    }

    // distance row
    const dSteps = [0.05, 0.1, 0.2, 0.5, 1.0, 2.0];
    final d0 = series.dist[series.indexNearTime(t0)] / 1000;
    final d1 = series.dist[series.indexNearTime(t1)] / 1000;
    // Label step must not depend on where the window is (pace changes would
    // make it flip between 0.1/0.2/0.5 km while the runner moves): use a
    // fixed scale - exact on the distance axis, whole-workout average on time.
    final double kmPerPx;
    if (series.byDistance) {
      kmPerPx = ProcessedSeries.metresPerUnit / 1000 / math.max(1e-6, pps);
    } else {
      final totalKm = series.dist.isEmpty ? 0.0 : series.dist.last / 1000;
      final totalSec = math.max(1.0, series.tMax - series.tMin);
      kmPerPx = totalKm / totalSec / math.max(1e-6, pps);
    }
    var ds = dSteps.last;
    for (final s in dSteps) {
      if (kmPerPx <= 0 || s / kmPerPx >= 44) {
        ds = s;
        break;
      }
    }
    final dLabels = <List<double>>[];
    var lastKx = -1e9;
    for (var k = (d0 / ds).ceil(); k * ds <= d1 + 1e-9; k++) {
      final km = k * ds;
      final t = series.timeAtDist(km * 1000);
      if (t == null || t < t0 || t > t1) continue;
      final x = xT(t);
      if (x < _L.axisBtn + 14) continue; // under the axis buttons
      if (x - lastKx < 34) continue; // fast stretch: never overlap
      lastKx = x;
      final whole = (km - km.round()).abs() < 1e-6;
      final label = Lang.num(km.toStringAsFixed(ds < 0.1 ? 2 : (whole ? 0 : 1)));
      final w = _tp(label, pal.distAxis, 10, true).width;
      dLabels.add([x - w / 2, x + w / 2]);
      _text(c, label, Offset(x, plot.bottom + distRowY), pal.distAxis, 10,
          center: true, bold: true);
    }
    // short ticks in the gaps between the distance digits, step by zoom (10, 20, 50 m …)
    {
      const dTicks = [10.0, 20.0, 50.0, 100.0, 200.0, 500.0];
      final dsM = ds * 1000;
      double? mk;
      for (final m in dTicks) {
        if (m >= dsM - 1e-6) break;
        final n = dsM / m;
        if ((n - n.round()).abs() > 1e-6) continue;
        if (kmPerPx > 0 && m / 1000 / kmPerPx >= 12) {
          mk = m;
          break;
        }
      }
      if (mk != null) {
        final paint = Paint()
          ..color = pal.distAxis
          ..strokeWidth = 1;
        final cy = plot.bottom + distRowY + digitH / 2;
        final m0 = series.distAt(t0), m1 = series.distAt(t1);
        var lastX = -1e9;
        final ticks = <Offset>[];
        for (var m = (m0 / mk).ceil() * mk; m <= m1; m += mk) {
          final tt = series.timeAtDist(m);
          if (tt == null || tt < t0 || tt > t1) continue;
          final x = xT(tt);
          if (x < _L.axisBtn + 14) continue;
          if (x - lastX < 3) continue;
          if (dLabels.any((r) => x >= r[0] - 3 && x <= r[1] + 3)) continue;
          lastX = x;
          ticks
            ..add(Offset(x, cy - 2))
            ..add(Offset(x, cy + 2));
        }
        c.drawPoints(ui.PointMode.lines, ticks, paint);
      }
    }
  }

  // ---- text helpers --------------------------------------------------------

  static final Map<String, TextPainter> _tpCache = {};
  static final Paint _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.8;

  static TextPainter _tp(String s, Color color, double size, bool bold) {
    final key = '$s|${color.value}|$size|$bold';
    final hit = _tpCache[key];
    if (hit != null) return hit;
    if (_tpCache.length > 4000) _tpCache.clear();
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
            color: color, fontSize: size, fontWeight: FontWeight.w900),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return _tpCache[key] = tp;
  }

  void _text(Canvas c, String s, Offset o, Color color, double size,
      {bool bold = false, bool center = false, bool right = false, bool vcenter = false}) {
    final tp = _tp(s, color, size, bold);
    var dx = o.dx;
    var dy = o.dy;
    if (center) dx -= tp.width / 2;
    if (right) dx -= tp.width;
    if (vcenter || (center && size > 14)) dy -= tp.height / 2;
    tp.paint(c, Offset(dx, dy));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) =>
      old.gliding != gliding ||
      old.plotTop != plotTop ||
      old.hrLo != hrLo ||
      old.hrHi != hrHi ||
      old.speedTop != speedTop ||
      old.pace != pace ||
      old.series != series ||
      old.d0 != d0 ||
      old.pps != pps ||
      old.cursorT != cursorT ||
      old.slide != slide ||
      old.zones != zones ||
      old.showCadence != showCadence ||
      old.pal != pal ||
      old.selection != selection ||
      !identical(old.marks, marks) ||
      old.excluded != excluded ||
      old.lapFlags != lapFlags ||
      old.left != left ||
      old.right != right ||
      old.lang != lang ||
      old.showHr != showHr ||
      old.showPace != showPace ||
      old.showEle != showEle ||
      old.showEff != showEff ||
      old.showPower != showPower ||
      old.curve != curve;
}

/// The moving part of the chart in ready strips, side by side: while it goes sideways they are only
/// put in their places. Drawing the lines, the ground and the grid anew took half of every frame.
class _Strips {
  static const _px = 384; // width of a strip, dots of the screen
  static const _pad = 1; // dots more on each side, for the places between the dots
  static final _made = <int, ui.Image>{};
  static List<Object?> _key = const [];
  static double _pps = 0, _dpr = 0;

  static void _clear() {
    for (final i in _made.values) {
      i.dispose();
    }
    _made.clear();
  }

  /// True: the strips lie in their places. One strip a frame is made, the nearest ones ahead.
  static bool lay(Canvas c, _ChartPainter p, Size size) {
    if (!_ChartPainter._samePps(p.pps, _ChartPainter._lastPps)) return false;
    final dpr = WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
    final key = p._stripKey();
    if (!listEquals(key, _key) || !_ChartPainter._samePps(p.pps, _pps) || dpr != _dpr) {
      _clear();
      _key = key;
      _pps = p.pps;
      _dpr = dpr;
    }
    final plot = p.plot, x0 = p._d0 * p.pps, w = _px / dpr;
    final a = (x0 / w).floor(), b = ((x0 + plot.width) / w).ceil() - 1;
    // the strip is made for its place between the dots at rest: the same sharpness as when drawn
    final fx = plot.left * dpr % 1, top = (plot.top * dpr).floor(), h = (plot.bottom * dpr).ceil() - top;
    for (final n in [for (var n = a; n <= b; n++) n, b + 1, a - 1]) {
      if (_made.containsKey(n)) continue;
      final rec = ui.PictureRecorder(), k = Canvas(rec);
      k.translate(_pad + 0.0, -top.toDouble());
      k.scale(dpr);
      // more than the strip: a flag or the word of a pause may reach in from the one beside it
      const more = 60.0;
      k.clipRect(Rect.fromLTRB(-_pad / dpr, plot.top, w + _pad / dpr, plot.bottom));
      k.translate(fx / dpr - more, 0);
      p._stretch(k, n * w - more, w + 2 * more);
      final pic = rec.endRecording();
      _made[n] = pic.toImageSync(_px + 2 * _pad, h);
      pic.dispose();
      break;
    }
    _made.removeWhere((n, i) {
      final far = n < a - 2 || n > b + 2;
      if (far) i.dispose();
      return far;
    });
    for (var n = a; n <= b; n++) {
      if (!_made.containsKey(n)) return false;
    }
    final glide = p.gliding, paint = glide ? _slidePaint : _plainPaint;
    for (var n = a; n <= b; n++) {
      // dots of the screen from its left edge; whole ones at rest
      var at = plot.left * dpr - fx + (n * w - x0) * dpr;
      if (!glide) at = at.roundToDouble();
      c.drawImageRect(_made[n]!, Rect.fromLTWH(_pad + 0.0, 0, _px + 0.0, h + 0.0),
          Rect.fromLTWH(at / dpr, top / dpr, w, h / dpr), paint);
    }
    return true;
  }

  static final _plainPaint = Paint()..filterQuality = FilterQuality.none;
  static final _slidePaint = Paint()..filterQuality = FilterQuality.low;
}

/// A line of the chart for a stretch of the workout, in px from [from] on the strip of the whole
/// workout at one zoom.
/// A long line cut into pieces about a quarter of the screen wide: only those that are seen are
/// drawn, the rest costs nothing.
class _Pieces {
  static const width = 96.0;
  final _all = <int, (Path, List<double>)>{}; // the path and how far it reaches

  Path at(double x) {
    final (path, ends) = _all[(x / width).floor()] ??= (Path(), [x, x]);
    if (x < ends[0]) ends[0] = x;
    if (x > ends[1]) ends[1] = x;
    return path;
  }

  /// The piece with [x] goes on to [end].
  void reach(double x, double end) {
    final ends = _all[(x / width).floor()]!.$2;
    if (end < ends[0]) ends[0] = end;
    if (end > ends[1]) ends[1] = end;
  }

  void addLine(List<Offset> p) {
    Path? now;
    for (var i = 0; i < p.length - 1; i++) {
      final path = at(p[i].dx);
      if (!identical(path, now)) {
        now = path;
        path.moveTo(p[i].dx, p[i].dy);
      }
      path.lineTo(p[i + 1].dx, p[i + 1].dy);
      reach(p[i].dx, p[i + 1].dx);
    }
  }

  void draw(Canvas c, Paint paint, double from, double to) {
    for (final (path, ends) in _all.values) {
      // a dash that began in one piece may end 12 px into the next
      if (ends[1] >= from - 14 && ends[0] <= to + 14) c.drawPath(path, paint);
    }
  }
}

class _LineShape {
  final List<Object> key;
  final double pps, from, to;
  final _Pieces solid;
  final Path? gaps;
  const _LineShape(this.key, this.pps, this.from, this.to, this.solid, this.gaps);

  bool fits(List<Object> k, double p, double a, double b) {
    if (a < from - 1 || b > to + 1 || !_ChartPainter._samePps(p, pps) || !identical(k[0], key[0])) return false;
    for (var i = 1; i < k.length; i++) {
      if (k[i] != key[i]) return false;
    }
    return true;
  }
}

/// The ground under a stretch of the workout: slope colours and the line. In px from [from],
/// on the strip of the whole workout at one zoom.
class _EleShape {
  final double from, to;
  final double pps, bottom, height;
  final ProcessedSeries series;
  final bool byDistance;
  final Palette pal;
  final _edge = _Pieces();
  ui.Vertices? _band;

  final GrainFade? _grain = GrainFade.now;

  _EleShape(_ChartPainter p, this.from, this.to)
      : pps = p.pps,
        bottom = p.plot.bottom,
        height = p.plot.height,
        series = p.series,
        byDistance = p.series.byDistance,
        pal = p.pal {
    final s = series;
    final a = math.max(0, s.lowerBound(s.fromD(from / pps)) - 1);
    final b = math.min(s.length - 1, s.lowerBound(s.fromD(to / pps)) + 1);
    if (b <= a || s.ele[a].isNaN) return;
    double x(int i) => s.toD(s.t[i]) * pps - from;
    final xa = x(a), xb = x(b);
    _edge.addLine(_ChartPainter.dense([for (var i = a; i <= b; i++) Offset(x(i), p._eleY(s.ele[i]))]));

    // Under the line: red uphill, green downhill, the steeper the stronger (the same in every
    // workout, see [slopeShare]), dense at the line and gone below, see [GrainFade]. A column about
    // every 3 px, always at the same points of the workout.
    var every = 1;
    while (every * 2 <= (b - a) * 3 / math.max(1.0, xb - xa)) {
      every *= 2;
    }
    final pos = <Offset>[], tex = <Offset>[], cols = <Color>[], tri = <int>[];
    final gr = _grain;
    final steps = gr == null ? 8 : 1; // with the grain the fade is in its picture
    void column(int i) {
      final n = pos.length;
      final px = x(i), y = p._eleY(s.ele[i]), g = s.slope[i];
      final col = Color.lerp(pal.ele, g > 0 ? pal.up : pal.down, slopeShare(g))!;
      for (var k = 0; k <= steps; k++) {
        final f = k / steps;
        pos.add(Offset(px, y + GrainFade.height * f));
        cols.add(gr == null ? col.withOpacity(GrainFade.at(f)) : col);
        if (gr != null) tex.add(Offset(px * gr.dpr, GrainFade.height * gr.dpr * f));
      }
      if (n > 0) {
        for (var q = n - steps - 1; q < n - 1; q++) {
          tri.addAll([q, q + 1, q + steps + 1, q + 1, q + steps + 2, q + steps + 1]);
        }
      }
    }

    column(a);
    for (var i = (a ~/ every + 1) * every; i < b; i += every) {
      column(i);
    }
    column(b);
    _band = ui.Vertices(ui.VertexMode.triangles, pos,
        colors: cols, textureCoordinates: gr == null ? null : tex, indices: tri);
  }

  bool fits(_ChartPainter p, double a, double b) =>
      identical(series, p.series) &&
      identical(pal, p.pal) &&
      identical(_grain, GrainFade.now) &&
      byDistance == p.series.byDistance &&
      bottom == p.plot.bottom &&
      height == p.plot.height &&
      _ChartPainter._samePps(p.pps, pps) &&
      a >= from - 1 &&
      b <= to + 1;

  /// [seen]..[seen] + [width]: what is on the screen, px from [from].
  void draw(Canvas c, double seen, double width) {
    final v = _band;
    final gr = _grain;
    if (v != null) {
      gr == null
          ? c.drawVertices(v, BlendMode.dst, Paint())
          : c.drawVertices(v, BlendMode.modulate, Paint()..shader = gr.shader);
    }
    _edge.draw(
        c,
        Paint()
          ..color = pal.ele
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.5,
        seen,
        seen + width);
  }

  void dispose() {
    _band?.dispose();
    _band = null;
  }
}

class _Tag {
  final double x; // of the value itself
  final Rect box;
  final TextPainter tp;
  final Color color;
  const _Tag(this.x, this.box, this.tp, this.color);
}

/// Values shown at the lines, placed on the strip of the whole workout at one zoom (px): the
/// choice and the places do not depend on what part of it is on the screen.
class _Labels {
  final double from, to;
  final List<Object?> key;
  final double pps;
  final List<_Tag> tags = [];
  final List<(Offset, TextPainter)> digits = []; // elevation
  final Map<int, List<Rect>> _placed = {}; // by 64 px of the strip

  static List<Object?> _keyOf(_ChartPainter p) => [
        p.series, p.series.byDistance, p.pal, p.lang, p.plot.top, p.plot.bottom, p.plot.width, //
        p.hrLo, p.hrHi, p.paceLo, p.paceHi, p.speedTop, speedMode, p.showCadence, p.lapFlags,
        p.showHr, p.showPace, p.showEle, p.effScale, p.powScale,
      ];

  bool fits(_ChartPainter p, double a, double b) {
    if (a < from || b > to || !_ChartPainter._samePps(p.pps, pps)) return false;
    final k = _keyOf(p);
    for (var i = 0; i < k.length; i++) {
      if (k[i] != key[i]) return false;
    }
    return true;
  }

  void _occupy(Rect r) {
    for (var k = (r.left / 64).floor(); k <= (r.right / 64).floor(); k++) {
      (_placed[k] ??= []).add(r);
    }
  }

  bool _free(Rect r) {
    for (var k = (r.left / 64).floor(); k <= (r.right / 64).floor(); k++) {
      if (_placed[k]?.any((q) => q.overlaps(r)) ?? false) return false;
    }
    return true;
  }

  _Labels(_ChartPainter p, this.from, this.to)
      : key = _keyOf(p),
        pps = p.pps {
    final s = p.series, plot = p.plot, pal = p.pal;
    double xOf(double t) => s.toD(t) * pps;

    /// Value tag next to its line at height [lineY]. Tags never overlap: the preferred side, the
    /// other side, then one step further out on each side. If nothing is free the tag is
    /// skipped (or stands at the preferred place when [force]).
    void tag(String text, double x, double lineY, Color col, {bool above = true, bool force = false}) {
      if (x < from || x > to) return;
      final tp = _ChartPainter._tp(text, col, 9.5, false);
      final w = tp.width + 6, h = tp.height + 2, left = x - w / 2;
      const gap = 3.0;
      final up0 = lineY - gap - h, dn0 = lineY + gap, step = h + 2;
      final tops = above ? [up0, dn0, up0 - step, dn0 + step] : [dn0, up0, dn0 + step, up0 - step];
      Rect? box;
      for (final top in tops) {
        final cand = Rect.fromLTWH(left, top, w, h);
        if (cand.top < plot.top || cand.bottom > plot.bottom) continue;
        if (_free(cand)) {
          box = cand;
          break;
        }
      }
      if (box == null) {
        if (!force) return;
        box = Rect.fromLTWH(left, tops.first.clamp(plot.top, plot.bottom - h).toDouble(), w, h);
      }
      _occupy(box.inflate(1));
      tags.add(_Tag(x, box, tp, col));
    }

    // what stands there already: pause lengths and lap flags
    for (final q in s.pauses) {
      final a = xOf(q.start), b = xOf(q.end);
      if (b - a >= 3) _occupy(p._pauseBox((a + b) / 2, p._pauseText(q)));
    }
    if (p.lapFlags) {
      for (final l in s.laps) {
        final x = xOf(l.startSec);
        _occupy(Rect.fromLTRB(x - 2, plot.top + 2, x + 18, plot.top + 27));
      }
    }

    /// Peaks and troughs, those that have room. Returns their x positions, in order.
    /// [invert]: for pace a minimum value is drawn higher (faster).
    List<double> extrema(List<int> ext, List<double> v, double Function(double) y, Color col, String Function(double) fmt,
        {required bool invert, bool Function(double)? skip}) {
      final xs = <double>[];
      final lastX = <bool, double>{};
      for (final e in ext) {
        final i = e.abs() - 1;
        final val = v[i];
        if (val.isNaN || (skip != null && skip(val))) continue;
        final x = xOf(s.t[i]);
        final up = invert ? e < 0 : e > 0; // drawn on the upper side of the line
        final prev = lastX[up];
        if (prev != null && x - prev < 34) continue; // too dense at this zoom
        lastX[up] = x;
        tag(fmt(val), x, y(val), col, above: up, force: true);
        xs.add(x);
      }
      return xs;
    }

    double yHr(double v) => p.yHr(v.clamp(p.hrLo, p.hrHi).toDouble());
    // peaks and troughs first; grid labels avoid them
    final hrX = !p.showHr ? const <double>[] : extrema(s.hrExt, s.hr, yHr, p.hrColor, (v) => '${v.round()}', invert: false);
    final paceX = !p.showPace ? const <double>[] : extrema(s.paceExt, s.paceMin, p.yPace, p.paceColor, _fmtPace, invert: true, skip: (v) => v >= p.paceHi);
    bool near(List<double> xs, double x) {
      var lo = 0, hi = xs.length;
      while (lo < hi) {
        final m = (lo + hi) >> 1;
        xs[m] <= x - 40 ? lo = m + 1 : hi = m;
      }
      return lo < xs.length && xs[lo] < x + 40;
    }

    const steps = [10.0, 20.0, 30.0, 60.0, 120.0, 300.0, 600.0];
    // zoomed in to 30 s or less: a tag every 5 s (elevation too)
    final step = plot.width / pps <= 30 ? 5.0 : steps.firstWhere((v) => v * pps >= 46, orElse: () => steps.last);
    var eleRight = double.negativeInfinity; // right edge of the last elevation digits
    for (var t = (s.t.first / step).ceil() * step; t <= s.t.last; t += step) {
      final x = xOf(t);
      if (x > to) break;
      final i = s.indexNearTime(t);
      if ((s.t[i] - t).abs() > 5) continue;
      final e = s.ele[i];
      if (p.showEle && !e.isNaN) {
        final dig = _ChartPainter._tp('${e.round()}', pal.eleText, 10, false);
        // a stop (distance axis) or tight zoom: skip digits that would cover the previous ones
        if (x - dig.width / 2 >= eleRight + 4) {
          eleRight = x + dig.width / 2;
          // just under the elevation line, kept inside the plot
          if (x >= from) {
            digits.add((Offset(x - dig.width / 2, math.min(p._eleY(e) + 2, plot.bottom - dig.height)), dig));
          }
        }
      }
      if (x < from) continue;
      final h = s.hr[i];
      if (p.effScale && s.eff[i].isFinite) {
        tag(Lang.num(s.eff[i].toStringAsFixed(2)), x, p._yOwn(s.eff, s.eff[i]), p.effColor);
      }
      if (p.powScale && s.pow[i].isFinite && s.pow[i] > 0) {
        tag('${s.pow[i].round()}', x, p._yOwn(s.pow, s.pow[i]), p.powColor, above: false);
      }
      if (p.showHr && !h.isNaN && !near(hrX, x)) tag('${h.round()}', x, yHr(h), p.hrColor);
      final v = s.paceMin[i];
      if (p.showPace && v.isFinite && v < p.paceHi && !near(paceX, x)) tag(_fmtPace(v), x, p.yPace(v), p.paceColor, above: false);
      if (p.showCadence && !s.cad[i].isNaN) tag('${s.cad[i].round()}', x, p.yCad(s.cad[i]), p.cadColor);
    }
  }
}

String _fmtHms(double s) {
  final v = s.round();
  final h = v ~/ 3600;
  final m = (v % 3600) ~/ 60;
  final sec = v % 60;
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  return '$m:${sec.toString().padLeft(2, '0')}';
}

/// A bike ride is open: speed in km/h everywhere instead of pace (the data stay in min/km).
bool speedMode = false;

/// Highest speed on the chart's constant speed scale, km/h.
const speedMax = 80.0;

/// The constant heart-rate scale.
const hrScaleLo = 80.0, hrScaleHi = 200.0;

/// Heart-rate scale fitted to a workout: its lowest and highest pulse rounded out to 10,
/// at least 60 beats tall (a steady run must not turn into a saw).
(double, double) fitHrScale(List<double> hr) {
  var lo = double.infinity, hi = -double.infinity;
  for (final v in hr) {
    if (v.isNaN) continue;
    lo = math.min(lo, v);
    hi = math.max(hi, v);
  }
  if (!lo.isFinite || !hi.isFinite) return (hrScaleLo, hrScaleHi);
  lo = (lo / 10).floor() * 10.0;
  hi = (hi / 10).ceil() * 10.0;
  for (var up = true; hi - lo < 60; up = !up) {
    up ? hi += 10 : lo -= 10;
  }
  return (lo, hi);
}

/// The constant pace scale, the same for every run.
const (double, double) paceScale = (3, 16);

/// Pace scale fitted to a workout: from its fastest running pace to its slow running
/// (19 of 20 moments: speeding up from a stop always passes every slow pace), rounded out
/// to 0:30, at least 2:00 tall. Walking and stops do not stretch it; a walk is taken whole.
(double, double) fitPaceScale(List<double> paceMin) {
  final all = paceMin.where((v) => v.isFinite && v > 0).toList()..sort();
  if (all.length <= 10) return paceScale;
  var use = all.where((v) => v < 10).toList();
  if (use.length < all.length * 0.4) use = all; // a walk or a hike
  var lo = (use.first * 2).floor() / 2;
  var hi = math.min(20.0, (use[((use.length - 1) * 0.95).floor()] * 2).ceil() / 2);
  lo = lo.clamp(2.0, 18.0).toDouble();
  for (var down = true; hi - lo < 2; down = !down) {
    down ? hi += 0.5 : lo -= 0.5;
  }
  return (lo, hi);
}

/// Top of the speed scale fitted to a ride: the highest speed with a little room,
/// rounded up to 5, from 30 to 80 km/h.
double fitSpeedScale(List<double> paceMin) {
  var hi = 0.0;
  for (final p in paceMin) {
    if (p.isFinite && p > 0) hi = math.max(hi, 60 / p);
  }
  return ((hi * 1.05 / 5).ceil() * 5.0).clamp(30.0, speedMax).toDouble();
}

/// Unit next to a pace figure: "/км", or "км/ч" for a ride.
String paceUnit() => speedMode ? tr('км/ч', 'km/h') : tr('/км', '/km');

/// Unit next to cadence: steps, or pedal revolutions for a ride.
String cadUnit() => speedMode ? tr('об', 'rpm') : tr('шаг', 'spm');

String _fmtPace(double p) {
  if (!p.isFinite) return '–';
  if (speedMode) return p > 0 ? Lang.num((60 / p).toStringAsFixed(1)) : '–';
  var mins = p.floor();
  var secs = ((p - mins) * 60).round();
  if (secs == 60) {
    mins++;
    secs = 0;
  }
  return '$mins:${secs.toString().padLeft(2, '0')}';
}

String fmtHms(double s) => _fmtHms(s);
String fmtPace(double p) => _fmtPace(p);

/// Kilometres from metres: "1,23" in Russian, "1.23" in English.
String fmtKm(double meters) {
  return Lang.num((meters / 1000).toStringAsFixed(2));
}
