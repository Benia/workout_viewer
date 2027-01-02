import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show DisplayFeatureType;
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/faults.dart';
import '../flavor.dart';
import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/archive_import.dart';
import '../services/folder_store.dart';
import '../services/frame_meter.dart';
import '../services/rival.dart';
import '../services/series_processor.dart';
import '../services/loops.dart';
import '../services/owners.dart';
import '../services/premium.dart';
import 'paywall_screen.dart';
import '../services/settings_store.dart';
import '../services/updater.dart';
import '../services/vo2max.dart';
import '../services/weather.dart';
import '../services/workout_loader.dart';
import '../services/workout_stats.dart';
import '../services/workout_naming.dart';
import '../widgets/laps_table.dart';
import '../widgets/owner_dialog.dart';
import '../widgets/lap_flag.dart';
import '../widgets/loops_view.dart';
import '../widgets/map3d.dart';
import '../widgets/analysis_view.dart';
import '../widgets/keep_tab.dart';
import '../widgets/half_barrier.dart';
import '../widgets/still.dart';
import '../widgets/vol.dart';
import '../widgets/summary_view.dart';
import '../widgets/update_ui.dart';
import '../widgets/segments_block.dart';
import '../widgets/track_map.dart';
import '../widgets/workout_chart.dart';
import 'garmin_screen.dart';
import 'image_screen.dart';
import 'import_screen.dart';
import 'settings_screen.dart';
import 'vo2max_screen.dart';
import '../services/play_update.dart';
import 'zones_screen.dart';

class _Loaded {
  final WorkoutData data;
  final ProcessedSeries series;
  _Loaded(this.data, this.series);
}

/// Re-smoothing in a background isolate. Top-level on purpose: a closure made
/// inside the State would carry the State along and could not be sent.
Future<ProcessedSeries> _reprocess(WorkoutData d, int smoothing) async {
  try {
    return await Isolate.run(() => SeriesProcessor.process(d, smoothing: smoothing));
  } catch (_) {
    return SeriesProcessor.process(d, smoothing: smoothing);
  }
}

Future<_Loaded> _loadInIsolate(String path, int smoothing) => Isolate.run(() async {
      final d = await WorkoutLoader.load(path);
      final s = SeriesProcessor.process(d, smoothing: smoothing);
      s.loops; // found here, not on the screen's own thread
      return _Loaded(d, s);
    });

const _imageExts = ['.png', '.jpg', '.jpeg', '.webp'];

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key});

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  DateTime _lastUpdateCheck = DateTime.now();

  /// Runkee Lab: look for a newer version also when coming back to the app
  /// (Android keeps it in memory), at most every 30 minutes.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncShake();
    if (_appActive) _applySystemUi();
    if (!isLab || state != AppLifecycleState.resumed) return;
    if (DateTime.now().difference(_lastUpdateCheck).inMinutes < 30) return;
    _lastUpdateCheck = DateTime.now();
    Updater.check().then((u) {
      if (u != null && mounted) showUpdateBanner(context, u);
    });
  }

  static const _channel = MethodChannel('runkee/open');

  /// On while the sheet with the laps covers the chart and the map: what lies behind is one still
  /// picture then, not drawn anew in every frame of a swipe.
  final _still = SnapshotController();

  final _chartKey = GlobalKey<WorkoutChartState>();
  final _viewport = ValueNotifier<ViewRange>(const ViewRange(0, 1));

  WorkoutData? _data;
  ProcessedSeries? _series;
  HrZones _zones = const HrZones(); // from the settings

  /// Zones in use for this workout: the watch's own (from the FIT) when the
  /// file has them and the setting allows it, otherwise the settings.
  HrZones get _zonesNow {
    final d = _data;
    if (d != null && (_zones.useWatch || !Premium.pro.value) && d.watchZones.length >= 4) {
      return _zones.fromWatch(d.watchZones, max: d.watchMax, lthr: d.watchLthr, rest: d.watchRest);
    }
    return _zones;
  }
  bool _showCadence = false;
  bool _satellite = true;
  bool _map3d = false; // the map with houses: on by its button only, not kept
  bool _ownMap = isLab; // Lab: our own ordinary map, can be switched off in Settings
  bool _mapOpen = false;
  int _fitToken = 0;
  double? _cursorT;
  final _Lag _lagSel = _Lag(20);
  LapStats? _selCache;
  ProcessedSeries? _selCacheSeries;
  double _selCacheW = -1;

  void _refreshShown() {
    if (mounted) setState(() {});
  }

  /// Figures of the selection, refreshed at most 20 times a real second while it runs fast.
  LapStats _selStats(ProcessedSeries s) {
    final sel = _sel!;
    final before = _lagSel.shown;
    final shown = _lagSel.feed(
        (sel.t0 + sel.t1) / 2, _playing ? _speeds[_speedIdx].toDouble() : 0, _refreshShown);
    final w = sel.t1 - sel.t0;
    if (_selCache == null ||
        !identical(_selCacheSeries, s) ||
        shown != before ||
        (w - _selCacheW).abs() > 0.5) {
      _selCache = s.rangeStats(sel.t0, sel.t1);
      _selCacheSeries = s;
      _selCacheW = w;
    }
    return _selCache!;
  }
  int? _selLap;
  Set<int> _pick = {}; // laps picked in the lap table (numbers), kept until its cross
  final _lapHelp = ValueNotifier<bool>(false); // the lap table's how-to text unfolded
  List<ViewRange> _marks = []; // picked laps not following each other, shown together
  ViewRange? _sel;
  Set<int> _excluded = {};
  List<RecentItem> _recent = [];
  String? _error;
  bool _loading = false;
  bool _leftOff = false;
  bool _rightOff = false;
  // scales fitted to the workout: heart rate, speed of a ride, pace of a run
  bool _hrAuto = false, _speedAuto = false, _paceAuto = false;
  bool _full = false; // chart over the whole screen (landscape)
  bool _lock = true; // runner/cursor pinned to the middle of the chart
  int _smoothing = 1;
  bool _showHr = true, _showPace = true; // on at every start
  bool _showEle = true; // the relief: on at every start too
  bool _showEff = false;
  bool _showPower = false;
  String _trackColor = 'hr';
  WorkoutWeather? _weather;
  bool _overviewPace = false;
  bool _trail = true;
  bool _bubble = false;
  bool _syncZoom = true; // setting: map and chart scale follow each other
  bool _byDistance = false; // chart x by distance instead of time
  bool _hideStatus = false; // setting: no phone status bar, the app takes its place
  Timer? _reHide; // puts the status bar away again after a touch at the top edge
  bool _slide = false; // selection slides with the chart
  double _slideW = 60; // width of the sliding selection in seconds (time axis)
  double _slideD = 100; // ... and in metres (distance axis)
  List<FolderFile> _folder = [];
  Future<void>? _ready; // settings read, the folder known

  /// Whose the open workout is (null = not told, or a sample) and its name in the folder.
  bool? _own;
  String? _ownName;

  Palette get _pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  @override
  void initState() {
    super.initState();
    if (isLab) {
      FrameMeter.start();
      FrameMeter.place = _MeterTabs.chart;
    }
    _ready = _loadSettings();
    Premium.pro.addListener(_onPro);
    WidgetsBinding.instance.addObserver(this);
    _viewport.addListener(_onViewport);
    // look for a newer version a moment after start
    if (isLab) Future.delayed(const Duration(seconds: 3), () async {
      final u = await Updater.check();
      if (u != null && mounted) showUpdateBanner(context, u);
    });
    if (!isLab) Future.delayed(const Duration(seconds: 4), () {
      if (mounted) PlayUpdate.offer(context);
    });
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile' && call.arguments is String) {
        _openPath(call.arguments as String);
      }
      return null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final path = await _channel.invokeMethod<String>('getInitialFile');
        if (path != null) _openPath(path);
      } catch (e) {
        Faults.add('open', e);
      }
    });
  }

  @override
  void dispose() {
    Premium.pro.removeListener(_onPro);
    WidgetsBinding.instance.removeObserver(this);
    _playTicker.dispose();
    _still.dispose();
    _lagSel.dispose();
    _shakeSub?.cancel();
    _viewport.dispose();
    _loopView.dispose();
    _moved.dispose();
    _lapHelp.dispose();
    _reHide?.cancel();
    super.dispose();
  }

  // ---- playback: the runner runs by himself at ×3 … ×50 -------------------
  static const _speeds = [1, 3, 5, 10, 30, 60];
  static const _shake = EventChannel('runkee/shake');
  StreamSubscription<dynamic>? _shakeSub;
  bool _appActive = true;

  /// Shake the phone: the runner does a somersault. The sensor listens only while the runner
  /// is on the open map and the app is in front.
  void _syncShake() {
    final want = mounted && _appActive && _mapOpen && Premium.pro.value && _series != null;
    if (want && _shakeSub == null) {
      _shakeSub = _shake.receiveBroadcastStream().listen((_) {
        if (mounted) setState(() => _flipToken++);
      }, onError: (_) {});
    } else if (!want && _shakeSub != null) {
      _shakeSub!.cancel();
      _shakeSub = null;
    }
  }
  int _flipToken = 0;
  bool _lapFlags = false; // lap flags on the map and the chart (off at start)
  int _speedIdx = 1; // ×3
  // one step per screen frame (a 16 ms timer beat against the display and made the steps uneven)
  late final Ticker _playTicker = createTicker(_playStep);
  double _playT = 0;
  Duration _playLast = Duration.zero;

  bool get _playing => _playTicker.isActive;

  void _stopPlay() {
    if (!_playTicker.isActive) return;
    _playTicker.stop();
    if (mounted) setState(() {});
  }

  void _onPro() {
    if (!Premium.pro.value) _stopPlay();
    if (mounted) setState(() {});
  }

  /// true when Premium is on; otherwise opens the Premium screen (and refreshes after it).
  bool _gate() {
    if (Premium.pro.value) return true;
    needPro(context).then((_) {
      if (mounted) setState(() {});
    });
    return false;
  }

  void _togglePlay() {
    final s = _series;
    if (s == null) return;
    if (!_playing && !_gate()) return;
    if (_playing) return _stopPlay();
    _playT = _cursorT ?? s.tMin;
    if (_playT >= s.tMax - 1) _playT = s.tMin;
    _playLast = Duration.zero;
    _playTicker.start();
    setState(() {});
  }

  /// [el]: the time of this very frame. By the clock the steps were uneven: a frame is not begun
  /// at the same moment of its share every time.
  void _playStep(Duration el) {
    final s = _series;
    if (s == null || !mounted) return _stopPlay();
    final dt = (el - _playLast).inMicroseconds / 1e6;
    _playLast = el;
    var adv = dt * _speeds[_speedIdx];
    // pauses are squeezed on the chart: cross them at the same squeezed pace
    final p = s.pauseAt(_playT);
    if (p != null && p.shown > 0) adv *= p.len / p.shown;
    _playT += adv;
    if (_playT >= s.tMax) {
      _playT = s.tMax;
      _stopPlay();
    }
    if (!_lock) {
      _cursorT = _playT;
      _moved.value++;
    }
    _chartKey.currentState?.centerOn(_playT);
  }

  void _nextSpeed() => setState(() => _speedIdx = (_speedIdx + 1) % _speeds.length);

  Future<void> _loadSettings() async {
    final z = await SettingsStore.loadZones();
    final sat = await SettingsStore.loadSatellite();
    final rec = await SettingsStore.loadRecent();
    final (lo, ro) = await SettingsStore.loadScales();
    final lock = await SettingsStore.loadLock();
    _smoothing = await SettingsStore.loadSmoothing();
    _showEff = false; // efficiency, cadence and power lines start off every time
    _showPower = false;
    _applySystemUi();
    // a finger at the top edge brings the phone's status bar back, and with the bar
    // hidden by the setting Android leaves it there (over the date and menu line):
    // hide it again after 3 s, as Android itself does in full screen
    SystemChrome.setSystemUIChangeCallback((visible) async {
      _reHide?.cancel();
      if (visible && (_hideStatus || _full)) {
        _reHide = Timer(const Duration(seconds: 3), () {
          if (mounted) _applySystemUi();
        });
      }
    });
    _trackColor = await SettingsStore.loadTrackColor();
    _overviewPace = await SettingsStore.flag('overview_pace');
    _trail = await SettingsStore.flag('trail');
    _bubble = await SettingsStore.flag('bubble');
    _loopsHr = await SettingsStore.flag('loops_hr');
    _loopsPace = await SettingsStore.flag('loops_pace');
    _ownMap = isLab && await SettingsStore.flag('own_map');
    Map3D.tilt = (await SettingsStore.loadTilt() ?? Map3D.tilt).clamp(0.0, 65.0);
    _syncZoom = await SettingsStore.flag('sync_zoom');
    _byDistance = await SettingsStore.flag('axis_distance');
    final (ha, sa, pa) = await SettingsStore.loadAutoScales();
    await FolderStore.load();
    if (!mounted) return;
    _loadFolder();
    setState(() {
      _lock = lock;
      _leftOff = lo;
      _rightOff = ro;
      _hrAuto = ha;
      _speedAuto = sa;
      _paceAuto = pa;
      _zones = z;
      _satellite = sat;
      _recent = rec.where((r) => File(r.path).existsSync()).toList();
    });
    // new workouts for the VO₂max history: once, quietly, when the start page is up
    Future.delayed(const Duration(seconds: 2), () async {
      await Owners.learn(); // the watches of the workouts in Tracks
      Vo2History.refresh();
    });
  }

  // ---- opening files -------------------------------------------------------

  Future<void> _openFile() async {
    setState(() => _error = null);
    final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: false);
    final path = res?.files.single.path;
    if (path != null) _openPath(path);
  }

  // the built-in sample run (assets/sample_run.fit): something to look at before the user has files
  Future<void> _openSample() async {
    try {
      final bytes = await rootBundle.load('assets/sample_run.fit');
      final dir = await getTemporaryDirectory();
      final f = File(p.join(dir.path, 'sample_run.fit'));
      await f.writeAsBytes(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), flush: true);
      await _openPath(f.path, remember: false, sample: true, name: tr('Пример тренировки', 'Sample workout'));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _openPath(String path,
      {bool remember = true, String? name, bool? own, String? inFolder, bool sample = false}) async {
    if (!mounted) return;
    final ext = p.extension(path).toLowerCase();
    if (_imageExts.contains(ext)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ImageScreen(path: path)));
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      var r = await _loadInIsolate(path, 0); // raw data; smoothness is drawing only
      r.series.byDistance = _byDistance;
      if (name != null && name.trim().isNotEmpty) {
        r = _Loaded(r.data.withMeta(name: name.trim()), r.series);
      }
      final key = _keyOf(r.data);
      final saved = await SettingsStore.loadExcluded(key);
      if (!mounted) return;
      _stopPlay();
      setState(() {
        _data = r.data;
        speedMode = r.data.sport == 2; // a ride: speed in km/h instead of pace
        _own = null;
        _ownName = null;
        _series = r.series;
        _cursorT = null;
        _selLap = null;
        _pick = {};
        _marks = [];
        _sel = null;
        _loopsOn = false;
        _loopSet = 0;
        _loopHot = {};
        _loopLast = null;
        _rival = null;
        _mapOpen = r.series.lat.any((e) => e != null); // chart + map by default
        _excluded = Premium.pro.value ? (saved ?? {}) : {}; // all laps count as working until marked (free: always)
        _loading = false;
        _weather = null;
      });
      _opened.value++;
      _loadWeather(r.data, r.series);
      if (remember) _remember(path, r.data, r.series);
      // the sample is someone else's run: not into the user's folder, analysis and VO₂max history
      if (!sample) _settle(path, r.data, r.series, own: own, inFolder: inFolder);
    } catch (e) {
      Faults.add('open', e);
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
      _opened.value++;
    }
  }

  String _keyOf(WorkoutData d) =>
      d.startTime?.millisecondsSinceEpoch.toString() ?? d.sourceName;

  /// Walking laps (start, way home) are marked non-working by default.
  Set<int> _guessNonWorking(ProcessedSeries s) {
    final out = <int>{};
    for (final l in s.laps) {
      final pace = l.pace;
      final walk = pace == null || pace > 9.5;
      final noRunCad = l.avgCad == null || l.avgCad! < 140;
      if (walk && noRunCad) out.add(l.index);
    }
    return out;
  }

  /// Whose workout it is, and so what becomes of it: an own one goes into Tracks, someone
  /// else's into Guests. Asked when the watch is not known; closed without an answer, the
  /// workout is only shown. [own]: known already (a file of the folder, the person's Garmin).
  Future<void> _settle(String path, WorkoutData d, ProcessedSeries s, {bool? own, String? inFolder}) async {
    bool here() => mounted && identical(_data, d);
    try {
      await _ready; // a file that started the app comes before the settings
    } catch (_) {}
    final folder = FolderStore.uri != null;
    if (folder && inFolder == null && own == null && p.extension(path).toLowerCase() == '.zip') {
      // an export of many: every workout in it goes into the folder, one question for all
      try {
        if (WorkoutLoader.zipContent(await File(path).readAsBytes()).$1 > 1) {
          final job = ArchiveImport(
              cats: const {},
              onProgress: (_) {},
              ask: (_) async => here() ? askOwner(context, info: p.basename(path), archive: true) : null);
          await job.fromZip(Uri.file(path).toString());
          if (here()) setState(() => _own = job.own);
          if (mounted) _loadFolder();
          if (job.own == true) Vo2History.refresh();
          return;
        }
      } catch (e) {
        Faults.add('open', e);
        return;
      }
    }
    if (own == true && inFolder == null && d.device != null) await Owners.mark([d.device!], mine: true);
    own ??= await Owners.of(d);
    if (own == null && !folder) own = true; // nothing is kept or counted
    if (own == null) {
      final looked = await Owners.learn();
      own = await Owners.of(d);
      if (own == null && looked && !await Owners.knowsAny()) own = true; // the very first watch
      if (own == null) {
        if (!here()) return;
        own = await askOwner(context, info: '${_dateOf(d)} · ${fmtKm(d.totalDistanceM)} ${tr('км', 'km')} · ${fmtHms(d.durationSec)}');
        if (own == null) return;
      }
      if (d.device != null) await Owners.mark([d.device!], mine: own);
    }
    if (own && d.watchZones.length >= 4) {
      SettingsStore.saveLastWatch(d.watchZones, max: d.watchMax, lthr: d.watchLthr, rest: d.watchRest);
    }
    if (here()) {
      setState(() {
        _own = own;
        _ownName = inFolder;
      });
    }
    if (inFolder != null || !folder) return;
    final name = await _saveToFolder(path, d, s, own: own);
    if (here()) setState(() => _ownName = name);
  }

  /// Menu: the open workout is someone else's after all, or the person's own.
  Future<void> _changeOwner() async {
    final d = _data, was = _own, name = _ownName;
    if (d == null || was == null || name == null) return;
    final from = was ? FolderStore.uri : FolderStore.guestsUri, to = was ? FolderStore.guestsUri : FolderStore.uri;
    void say(String t, [Duration time = const Duration(seconds: 4)]) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(t), duration: time));
    }

    final failed = tr('Не удалось перенести', 'Could not move');
    if (from == null || to == null) return;
    try {
      final files = await FolderStore.list(dir: from);
      final f = files.where((x) => x.name == name).firstOrNull;
      if (f == null) return say(failed);
      var move = [f];
      var all = true;
      if (d.device != null) {
        final w = await Owners.watchesOf(files);
        final same = [for (final x in files) if (x.uri != f.uri && w[x.uri] == d.device) x];
        if (same.isNotEmpty) {
          if (!mounted) return;
          final a = await askMoveAll(context, same.length, toGuests: was);
          if (a == null) return;
          all = a;
          if (a) move = [f, ...same];
        }
      }
      if (move.length > 10) say(tr('Переношу…', 'Moving…'), const Duration(minutes: 5));
      String? now;
      var n = 0;
      for (final x in move) {
        final moved = await FolderStore.move(x, to);
        if (moved == null) continue;
        n++;
        if (x.uri == f.uri) now = moved;
      }
      if (now == null && n == 0) return say(failed);
      if (all && d.device != null) {
        await Owners.mark([d.device!], mine: !was);
        await Owners.setByHand(d, null);
      } else {
        await Owners.setByHand(d, !was); // this one goes against its watch
      }
      if (mounted && identical(_data, d) && now != null) {
        setState(() {
          _own = !was;
          _ownName = now;
        });
      }
      say(n < move.length
          ? '$failed: ${move.length - n}'
          : '${tr('Перенесено в папку', 'Moved to the folder')} ${was ? FolderStore.guestsDir : FolderStore.tracksDir}${n > 1 ? ': $n' : ''}');
      _loadFolder();
      Vo2History.refresh();
    } catch (e) {
      Faults.add('save', e);
      say(failed);
    }
  }

  /// Saves an opened workout into the folder under a readable name, once; returns the name:
  /// "2026-12-08 15-36 Порог 13,77 км · Chisinau Бег по пересеченной местности.zip".
  Future<String?> _saveToFolder(String path, WorkoutData d, ProcessedSeries s,
      {required bool own, Set<int>? excluded, bool again = false}) async {
    final dir = own ? FolderStore.uri : FolderStore.guestsUri;
    // free too: the folder fills up for everyone; seeing the whole history (past the
    // latest 25) and the Analysis are what Premium adds
    // an archive goes into the folder unpacked: the workout file itself never the ZIP
    if (p.extension(path).toLowerCase() == '.zip') {
      try {
        final (n, inner, bytes) = WorkoutLoader.zipContent(await File(path).readAsBytes());
        if (n != 1 || inner == null || bytes == null) return null; // many: see [_settle]
        final tmp = p.join((await getTemporaryDirectory()).path, inner);
        await File(tmp).writeAsBytes(bytes);
        path = tmp;
      } catch (e) {
        Faults.add('open', e);
        return null;
      }
    }
    if (p.extension(path).toLowerCase() == '.gz') {
      // unpacked too: other apps do not read .fit.gz
      try {
        final b = await File(path).readAsBytes();
        final tmp = p.join((await getTemporaryDirectory()).path, p.basenameWithoutExtension(path));
        await File(tmp).writeAsBytes(tidyFile(b, '', null) ?? b);
        path = tmp;
      } catch (e) {
        Faults.add('open', e);
        return null;
      }
    }
    final rename = await SettingsStore.flag('rename_files');
    var name = rename ? WorkoutNaming.folderName(path, d, s, _zonesNow, excluded ?? _excluded) : p.basename(path);
    final there = await FolderStore.find(name, dir: dir), size = await File(path).length();
    if (there != null && (!again || there.size == size)) return name;
    // the same file under another name (the kind and the words in it follow the zones and the language)
    final twin = await FolderStore.twin(name, size, dir: dir);
    if (twin != null) return twin;
    for (var k = 2; there != null && await FolderStore.find(name, dir: dir) != null; k++) {
      name = '${p.basenameWithoutExtension(there.name)} ($k)${p.extension(there.name)}';
    }
    if (!await FolderStore.save(path, name, dir: dir)) return null;
    if (own) {
      _loadFolder();
      Vo2History.refresh();
    }
    return name;
  }

  Future<void> _remember(String path, WorkoutData d, ProcessedSeries s) async {
    try {
      final key = _keyOf(d);
      final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'recent'));
      await dir.create(recursive: true);
      var keep = path;
      if (!p.isWithin(dir.path, path)) {
        keep = p.join(dir.path, '${DateTime.now().millisecondsSinceEpoch}_${p.basename(path)}');
        await File(path).copy(keep);
      }
      final list = await SettingsStore.loadRecent();
      for (final old in list.where((e) => e.key == key && e.path != keep)) {
        try {
          await File(old.path).delete();
        } catch (_) {}
      }
      list.removeWhere((e) => e.key == key);
      list.insert(
          0,
          RecentItem(
            path: keep,
            key: key,
            title: _titleOf(d),
            info: '',
            name: d.name,
            km: d.totalDistanceM / 1000,
            sec: d.durationSec,
            laps: s.laps.length,
            start: (d.startTime ?? _firstTime(d))?.millisecondsSinceEpoch,
            end: d.points.last.timestamp?.millisecondsSinceEpoch,
          ));
      while (list.length > 20) {
        final x = list.removeLast();
        try {
          await File(x.path).delete();
        } catch (_) {}
      }
      await SettingsStore.saveRecent(list);
      if (mounted) setState(() => _recent = list);
    } catch (e) {
      Faults.add('open', e);
    }
  }

  Future<void> _loadFolder() async {
    try {
      final l = await FolderStore.list();
      if (mounted) setState(() => _folder = l);
    } catch (e) {
      Faults.add('folder', e);
      if (mounted) setState(() => _folder = []);
    }
  }

  Future<void> _openFolderFile(FolderFile f, {bool own = true}) async {
    setState(() => _loading = true);
    String? path;
    try {
      path = await FolderStore.read(f);
    } catch (e) {
      Faults.add('folder', e);
    }
    if (!mounted) return;
    if (path == null) {
      setState(() {
        _loading = false;
        _error = '${tr('Не удалось открыть', 'Cannot open')}: ${f.name}';
      });
      _opened.value++;
      return;
    }
    await _openPath(path, own: own, inFolder: f.name);
  }

  // ---- an older workout beside the open one, on a stretch both have run ----
  Rival? _rival;
  SegView? _rivalFrom; // the stretch it was chosen on: Back goes there

  String get _rivalDay {
    final d = _rival?.day;
    if (d == null) return '';
    final c = _mon.containsKey(Lang.code.value) ? Lang.code.value : 'en';
    return '${d.day} ${_mon[c]![d.month - 1]}';
  }

  int? _startMs() => (_data?.startTime ?? _data?.points.firstOrNull?.timestamp)?.millisecondsSinceEpoch;

  Future<void> _openRival(FolderFile ref, int startMs, Rival rival, SegView from) async {
    Navigator.popUntil(context, (r) => r.isFirst);
    if (_startMs() != startMs) await _openFolderFile(ref);
    if (!mounted || _startMs() != startMs) return;
    _stopPlay();
    // the whole stretch on the chart, the cursor in its middle
    setState(() {
      _loopsOn = false;
      _sel = null;
      _marks = [];
      _rival = rival;
      _rivalFrom = from;
      _cursorT = (rival.t0 + rival.t1) / 2;
      if (_data?.hasGps ?? false) _mapOpen = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chartKey.currentState?.showRange(rival.t0, rival.t1);
      setState(() => _fitToken++);
    });
  }

  void _closeRival() => setState(() => _rival = null);

  /// Back with the older workout on: to the table it was chosen in.
  void _rivalBack() {
    final from = _rivalFrom;
    _stopPlay();
    _closeRival();
    if (from == null) return;
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => SegmentScreen(view: from, pal: _pal, onRival: _openRival)));
  }

  Future<void> _showFolder() async {
    // free too: the list itself caps at the recent workouts (see _FolderList)
    await _loadFolder();
    var guests = <FolderFile>[];
    try {
      guests = await FolderStore.guests();
    } catch (e) {
      Faults.add('folder', e);
    }
    if (!mounted) return;
    showModalBottomSheet(
      sheetAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: _pal.surface,
      constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85, maxWidth: double.infinity),
      builder: (ctx) => _FolderList(
        pal: _pal,
        files: _folder,
        guests: guests,
        showGuests: _own == false,
        onOpen: (f, own) {
          Navigator.pop(ctx);
          _openFolderFile(f, own: own);
        },
        onPick: () async {
          Navigator.pop(ctx);
          await _openSettings();
        },
      ),
    );
  }

  /// Opens the own workout next in time: before the open one ([way] -1) or after it (1); null
  /// when there is none. By the time of the start, so that copies of the open one are passed over.
  VoidCallback? _neighbour(int way) {
    final d = _data;
    if (d == null || _folder.isEmpty) return null;
    final own = _folder.where((f) => f.name == _ownName).firstOrNull;
    final at = own != null ? FolderStore.whenOf(own) : d.startTime?.toLocal();
    if (at == null) return null;
    FolderFile? best;
    for (final f in _folder) {
      final gap = FolderStore.whenOf(f).difference(at).inSeconds * way;
      if (gap < 60) continue;
      if (best == null || gap < FolderStore.whenOf(best).difference(at).inSeconds * way) best = f;
    }
    final to = best;
    return to == null ? null : () => _openFolderFile(to);
  }

  /// Another workout is open (or could not be): the window with its totals follows.
  final _opened = ValueNotifier<int>(0);

  static const _shareChannel = MethodChannel('runkee/share');
  final _shot = GlobalKey();
  final _barShot = GlobalKey(); // the row of the loops: it goes into the picture too
  bool _shooting = false; // a picture is being taken: without the buttons on the map

  /// A picture of the chart and the map as they are on the screen, under the date and the totals.
  Future<void> _shareView() async {
    final d = _data, s = _series;
    if (d == null || s == null || _shooting) return;
    _stopPlay();
    setState(() => _shooting = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      final img = await _picture(d, s);
      if (img == null) return;
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bd == null) return;
      final dir = Directory('${(await getTemporaryDirectory()).path}/share');
      await dir.create(recursive: true);
      final day = (d.startTime ?? DateTime.now()).toLocal().toIso8601String().substring(0, 10);
      final f = File('${dir.path}/runkee-$day.png');
      await f.writeAsBytes(bd.buffer.asUint8List());
      await _shareChannel.invokeMethod('image', {'path': f.path});
    } catch (e) {
      Faults.add('share', e);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Не удалось поделиться.', 'Could not share.'))));
      }
    } finally {
      if (mounted) setState(() => _shooting = false);
    }
  }

  Future<ui.Image?> _picture(WorkoutData d, ProcessedSeries s) async {
    final ro = _shot.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (ro == null) return null;
    final pal = _pal, w = ro.size.width, dpr = MediaQuery.devicePixelRatioOf(context);
    final body = await ro.toImage(pixelRatio: dpr);
    final barRo = _loopsOn ? _barShot.currentContext?.findRenderObject() as RenderRepaintBoundary? : null;
    final bar = await barRo?.toImage(pixelRatio: dpr);
    const plate = 54.0;
    final head = plate + (barRo == null ? 0 : barRo.size.height + 1);
    final raw = await rootBundle.load(isLab ? 'assets/icon_lab.png' : 'assets/icon_play.png');
    final codec = await ui.instantiateImageCodec(raw.buffer.asUint8List());
    final icon = (await codec.getNextFrame()).image;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(dpr);
    c.drawRect(Rect.fromLTWH(0, 0, w, head + 2 + ro.size.height), Paint()..color = pal.gap);
    paintVol(c, Rect.fromLTWH(0, 1, w, plate), VolDeco.panel(pal.dark));
    if (bar != null) {
      final h = barRo!.size.height;
      paintVol(c, Rect.fromLTWH(0, plate + 3, w, h), VolDeco.panel(pal.dark));
      c.drawImageRect(bar, Rect.fromLTWH(0, 0, bar.width.toDouble(), bar.height.toDouble()),
          Rect.fromLTWH((w - barRo.size.width) / 2, plate + 3, barRo.size.width, h), Paint());
    }
    c.drawImageRect(icon, Rect.fromLTWH(0, 0, icon.width.toDouble(), icon.height.toDouble()),
        const Rect.fromLTWH(9, 10, 36, 36), Paint()..filterQuality = FilterQuality.medium);
    void text(String t, double size, Color col, double y, {bool right = false, FontWeight weight = FontWeight.w800}) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontSize: size, fontWeight: weight, color: col)),
          textDirection: TextDirection.ltr,
          maxLines: 1)
        ..layout();
      tp.paint(c, Offset(right ? w - 12 - tp.width : 53, y - tp.height / 2));
      tp.dispose();
    }

    text(_dateOf(d), 17, pal.text, 19);
    text(_totals(d, s), 13.5, pal.muted, 40, weight: FontWeight.w600);
    text('Runkee', 14, pal.pace, 19, right: true);
    c.drawImageRect(body, Rect.fromLTWH(0, 0, body.width.toDouble(), body.height.toDouble()),
        Rect.fromLTWH(0, head + 1, w, ro.size.height), Paint());
    final pic = rec.endRecording();
    final out = await pic.toImage((w * dpr).round(), ((head + 2 + ro.size.height) * dpr).round());
    pic.dispose();
    body.dispose();
    bar?.dispose();
    icon.dispose();
    return out;
  }

  void _openVo2() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const Vo2maxScreen()));
  }

  Future<void> _openSettings() async {
    FrameMeter.place = null;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
    FrameMeter.place = _MeterTabs.chart;
    final z = await SettingsStore.loadZones();
    final sm = await SettingsStore.loadSmoothing();
    final eff = await SettingsStore.loadEff();
    final trail = await SettingsStore.flag('trail');
    final bubble = await SettingsStore.flag('bubble');
    final own = isLab && await SettingsStore.flag('own_map');
    _applySystemUi();
    if (!mounted) return;
    setState(() {
      _ownMap = own;
      _zones = z;
      _showEff = eff;
      _trail = trail;
      _bubble = bubble;
    });
    _loadFolder();
    Vo2History.refresh(); // another folder may have been chosen, an archive loaded
    // smoothing only changes how lines are drawn
    if (sm != _smoothing) setState(() => _smoothing = sm);
  }

  Future<void> _loadWeather(WorkoutData d, ProcessedSeries s) async {
    final st = d.startTime ?? _firstTime(d);
    final en = d.points.last.timestamp;
    if (st == null || en == null) return;
    var i = 0;
    while (i < s.length && (s.lat[i] == null || s.lon[i] == null)) {
      i++;
    }
    // 1) the watch's own record; 2) Lab: Open-Meteo, Play: Visual Crossing
    final fit = WeatherService.fromFit(d, st.toUtc(), en.toUtc());
    if (fit != null) {
      if (mounted && identical(_data, d)) setState(() => _weather = fit);
      return;
    }
    if (i >= s.length) return;

    final w = await WeatherService.get(_keyOf(d), s.lat[i]!, s.lon[i]!, st.toUtc(), en.toUtc(),
        provider: isLab ? 'open-meteo' : 'visualcrossing');
    if (mounted && identical(_data, d)) setState(() => _weather = w);
  }

  void _showWeather() {
    final w = _weather, d = _data;
    final from = d?.startTime ?? (d == null ? null : _firstTime(d)), to = d?.points.last.timestamp;
    if (w == null || from == null || to == null) return;
    if (!_gate()) return;
    // wide enough for «🌨 -16,3°» twice, on a narrow phone too
    final width = 345 * math.max(1.0, MediaQuery.textScalerOf(context).scale(1) / 1.15);
    final side = ((MediaQuery.sizeOf(context).width - width) / 2).clamp(8.0, 40.0);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _pal.surface,
        insetPadding: EdgeInsets.symmetric(horizontal: side, vertical: 24),
        scrollable: true, // a phone on its side
        title: Text(tr('Погода', 'Weather'), style: TextStyle(color: _pal.title)),
        content: SizedBox(
            width: 420, child: WeatherCard(w: w, from: from.toLocal(), to: to.toLocal(), pal: _pal)),
      ),
    );
  }

  // ---- interactions --------------------------------------------------------

  Future<void> _editZones() async {
    if (!_gate()) return;
    final r = await Navigator.push<HrZones>(
      context,
      MaterialPageRoute(builder: (_) => ZonesScreen(initial: _zones, workout: _data)),
    );
    if (r != null) setState(() => _zones = r);
  }

  /// Pinned mode: the cursor follows the middle of the visible chart.
  void _onViewport() {
    final s = _series;
    if (!_lock || s == null) return;
    final vr = _viewport.value;
    final midD = vr.d0 != null && vr.d1 != null
        ? (vr.d0! + vr.d1!) / 2
        : (s.toD(vr.t0) + s.toD(vr.t1)) / 2;
    final mid = WorkoutChartState.midTime(s, midD);
    if (mid == _cursorT) return;
    _cursorT = mid;
    _selLap = s.lapAt(mid)?.index;
    if (_slide && _sel != null) _sel = _slideWindow(s, mid);
    _moved.value++;
  }

  /// The cursor (and the selection sliding with it) moved, nothing else changed: only the
  /// figures, the chart and the map are built anew, not the top bar and the buttons. It happens
  /// in every frame of playback and dragging.
  final _moved = ValueNotifier(0);

  /// Sliding selection: fixed duration around [mid], shortened at the ends.
  ViewRange _slideWindow(ProcessedSeries s, double mid) {
    if (_byDistance) {
      // distance axis: the window keeps its length in metres, whatever the pace
      final h = _slideD / 2;
      final d = s.distAt(mid);
      final a = d - h, b = d + h;
      final t0 = a <= s.distAt(s.tMin) + 0.5 ? s.tMin : (s.timeAtDist(a) ?? s.tMin);
      final t1 = b >= s.distAt(s.tMax) - 0.5 ? s.tMax : (s.timeAtDist(b) ?? s.tMax);
      return ViewRange(t0.clamp(s.tMin, s.tMax).toDouble(), t1.clamp(s.tMin, s.tMax).toDouble());
    }
    final h = _slideW / 2;
    return ViewRange(math.max(s.tMin, mid - h), math.min(s.tMax, mid + h));
  }

  /// Remembers the length of a selection both in seconds and in metres, so the sliding
  /// window can keep whichever the chart axis is in (and switch between them).
  void _rememberSlideSize(ProcessedSeries s, ViewRange r) {
    _slideW = r.t1 - r.t0;
    _slideD = (s.distAt(r.t1) - s.distAt(r.t0)).abs();
  }

  void _toggleSlide() {
    final sel = _sel;
    final s = _series;
    if (sel == null || s == null) return;
    if (!_gate()) return;
    setState(() {
      _slide = !_slide;
      if (_slide) {
        _rememberSlideSize(s, sel);
        if (!_lock) {
          _lock = true;
          SettingsStore.saveLock(true);
        }
      }
    });
    // bring the selection to the middle line; from now on it slides with it
    if (_slide) _chartKey.currentState?.centerOn((sel.t0 + sel.t1) / 2);
  }

  /// Switch the chart between time and distance, keeping the same place.
  void _toggleAxis() {
    final s = _series;
    if (s == null) return;
    if (!_gate()) return;
    final vr = _viewport.value;
    final mid = _cursorT ?? s.fromD((s.toD(vr.t0) + s.toD(vr.t1)) / 2);
    // a sliding selection: take its present length on the old axis; clipped at the start / end it
    // is shorter than the real one, so then the remembered length stays
    final sel = _sel;
    if (_slide && sel != null && sel.t0 > s.tMin + 0.5 && sel.t1 < s.tMax - 0.5) _rememberSlideSize(s, sel);
    setState(() {
      _byDistance = !_byDistance;
      s.byDistance = _byDistance;
    });
    SettingsStore.setFlag('axis_distance', _byDistance);
    WidgetsBinding.instance.addPostFrameCallback((_) => _chartKey.currentState?.centerOn(mid));
  }

  void _toggleLock() {
    // free both ways: the cursor in the middle is on by default, so switching it back on
    // must not ask for Premium
    setState(() {
      _lock = !_lock;
      if (!_lock) _slide = false; // a sliding selection needs the middle line
      if (!_lock && _loopsOn && _mapOpen) _fitToken++; // the map stays: the whole loop on it
    });
    SettingsStore.saveLock(_lock);
    if (_lock) _onViewport();
  }

  void _onTapTime(double t) {
    if (_lock) {
      // pinned: bring the tapped point to the middle instead
      _chartKey.currentState?.centerOn(t);
      return;
    }
    setState(() {
      _cursorT = t;
      _selLap = _series?.lapAt(t)?.index;
      if (_mapOpen) _fitToken++;
    });
  }

  /// Double tap on the chart: open / close the map.
  void _onDoubleTapTime(double t) {
    setState(() {
      _cursorT = t;
      _selLap = _series?.lapAt(t)?.index;
      if (_data?.hasGps ?? false) {
        _mapOpen = !_mapOpen;
        if (_mapOpen) _fitToken++;
      }
    });
  }

  // ---- the loops over one another -------------------------------------------
  final _loopView = ValueNotifier<(double, double)?>(null); // the part of the way on the stretched chart

  /// The same part in the time of the loop the runner is in: for the map.
  ViewRange? _loopFocus(ProcessedSeries s) {
    final v = _loopView.value;
    if (!_loopsOn || v == null) return null;
    final g = s.loops[_loopSet], at = LoopsChart.loopAt(g, _cursorT);
    final q = g.all[at >= 0 ? at : (_loopHot.isEmpty ? 0 : _loopHot.reduce(math.min))];
    final a = LoopsChart.timeOf(s, q, v.$1), b = LoopsChart.timeOf(s, q, v.$2);
    return b > a ? ViewRange(a, b) : null;
  }

  bool _loopsOn = false;
  int _loopSet = 0; // which group of loops
  bool _loopsHr = true, _loopsPace = true; // the scales unfolded
  Set<int> _loopHot = {}; // the ones switched on, at first all
  int? _loopLast; // of them the one switched on last: a finger on the chart goes along it

  static Set<int> _every(Loops g) => {for (var k = 0; k < g.all.length; k++) k};

  void _toggleLoops() {
    final s = _series;
    if (s == null || !_loopsOn && !_gate()) return;
    setState(() {
      _loopsOn = !_loopsOn;
      if (_loopsOn) {
        // the group the cursor is in, else the longest way
        final ct = _cursorT;
        var k = ct == null ? -1 : s.loops.indexWhere((g) => ct >= g.t0 && ct <= g.t1);
        if (k < 0) {
          double way(Loops g) => g.length * g.all.length;
          k = 0;
          for (var i = 1; i < s.loops.length; i++) {
            if (way(s.loops[i]) > way(s.loops[k])) k = i;
          }
        }
        _loopSet = k;
        _loopHot = _every(s.loops[k]);
      }
      _loopLast = null;
      _loopView.value = null;
      if (_mapOpen) _fitToken++;
    });
  }

  /// A tap on a scale of the loops folds or unfolds it.
  void _loopsScale(bool left) {
    setState(() => left ? _loopsHr = !_loopsHr : _loopsPace = !_loopsPace);
    SettingsStore.setFlag(left ? 'loops_hr' : 'loops_pace', left ? _loopsHr : _loopsPace);
  }

  /// A tap on the number of a loop switches it alone on or off; all may be off.
  void _pickLoop(int k) => setState(() {
        _loopHot = {..._loopHot};
        if (_loopHot.remove(k)) {
          if (_loopLast == k) _loopLast = null;
        } else {
          _loopHot.add(k);
          _loopLast = k;
        }
        if (_mapOpen) _fitToken++;
      });

  /// A long press on any loop: all of them on; once they are, all off.
  void _pickLoops() => setState(() {
        final all = _every(_series!.loops[_loopSet]);
        _loopHot = _loopHot.length == all.length ? {} : all;
        _loopLast = null;
        if (_mapOpen) _fitToken++;
      });

  /// What the strip and the map show meanwhile: from the first loop that is on to the last one; none
  /// is on: the group.
  ViewRange _loopRange(ProcessedSeries s) {
    final g = s.loops[_loopSet];
    if (_loopHot.isEmpty) return ViewRange(g.t0, g.t1);
    return ViewRange(g.all[_loopHot.reduce(math.min)].t0, g.all[_loopHot.reduce(math.max)].t1);
  }

  /// The number of the loop the runner is in, for his plate on the map.
  Widget? _nowChip(ProcessedSeries s, bool dark) {
    if (!_loopsOn) return null;
    final g = s.loops[_loopSet], k = LoopsChart.loopAt(g, _cursorT);
    return k < 0 ? null : LoopChip(k, g.all.length, dark);
  }

  List<ViewRange> _loopMarksNow = const [];
  Object? _loopMarksOf, _loopMarksHot;

  /// The loops in colour on the map: those that are on.
  List<ViewRange> _loopMarks(ProcessedSeries s) {
    final g = s.loops[_loopSet];
    if (!identical(_loopMarksOf, g) || !identical(_loopMarksHot, _loopHot)) {
      _loopMarksOf = g;
      _loopMarksHot = _loopHot;
      _loopMarksNow = [
        for (var k = 0; k < g.all.length; k++)
          if (_loopHot.contains(k)) ViewRange(g.all[k].t0, g.all[k].t1)
      ];
    }
    return _loopMarksNow;
  }

  /// A finger on the strip: in the frame of another group, over to that group.
  void _loopStrip(double t) {
    final s = _series;
    if (s == null) return;
    bool holds(Loops g) => t >= g.t0 && t <= g.t1;
    if (!holds(s.loops[_loopSet])) {
      final k = s.loops.indexWhere(holds);
      if (k >= 0) {
        setState(() {
          _loopSet = k;
          _loopHot = _every(s.loops[k]);
          _loopLast = null;
          if (_mapOpen) _fitToken++;
        });
      }
    }
    _loopSeek(t);
  }

  /// A finger on the loops or on the strip over them. The chart under them goes along, so it
  /// opens at the same place afterwards.
  void _loopSeek(double t) {
    _stopPlay();
    _chartKey.currentState?.centerOn(t);
    if (_lock) return; // the cursor is the middle of the chart
    _cursorT = t;
    _selLap = _series?.lapAt(t)?.index;
    _moved.value++;
  }

  /// Tap on the map: put the cursor there and bring it into view on the chart.
  void _onPickTime(double t) {
    setState(() {
      _cursorT = t;
      _selLap = _series?.lapAt(t)?.index;
    });
    final vr = _viewport.value;
    final margin = (vr.t1 - vr.t0) * 0.1;
    if (t < vr.t0 + margin || t > vr.t1 - margin) {
      _chartKey.currentState?.centerOn(t);
    }
  }

  /// Set the length of the selection by hand (wheel picker), around its centre.
  Future<void> _editLength({required bool dist}) async {
    final s = _series, sel = _sel;
    if (s == null || sel == null) return;
    final curSec = sel.t1 - sel.t0;
    final curM = (s.distAt(sel.t1) - s.distAt(sel.t0)).abs();
    final res = await showDialog<_LenResult>(
      context: context,
      builder: (_) => _LengthPicker(
        pal: _pal,
        startDist: dist,
        sec: curSec,
        meters: curM,
        maxSec: s.tMax - s.tMin,
        maxM: s.dist.isEmpty ? 0 : s.dist.last - s.dist.first,
      ),
    );
    if (res == null || !mounted || _sel == null) return;
    final cur = _sel!;
    final mid = (cur.t0 + cur.t1) / 2;
    double t0, t1;
    if (res.dist) {
      final first = s.dist.first, last = s.dist.last;
      final len = res.value.clamp(10.0, math.max(10.0, last - first)).toDouble();
      var m0 = s.distAt(mid) - len / 2;
      var m1 = m0 + len;
      if (m0 < first) {
        m0 = first;
        m1 = first + len;
      }
      if (m1 > last) {
        m1 = last;
        m0 = last - len;
      }
      t0 = s.timeAtDist(m0) ?? s.tMin;
      t1 = s.timeAtDist(m1) ?? s.tMax;
    } else {
      final len = res.value.clamp(3.0, math.max(3.0, s.tMax - s.tMin)).toDouble();
      t0 = mid - len / 2;
      t1 = t0 + len;
      if (t0 < s.tMin) {
        t0 = s.tMin;
        t1 = s.tMin + len;
      }
      if (t1 > s.tMax) {
        t1 = s.tMax;
        t0 = s.tMax - len;
      }
    }
    if (t1 - t0 < 3) return;
    _onSelect(ViewRange(t0, t1), refit: false);
    // edited by distance while the chart runs by time (or the reverse): follow the choice
    if (res.dist != _byDistance) _toggleAxis();
    // the stretch takes half of the chart, in the middle; the map follows the chart
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chartKey.currentState?.showRange(t0, t1, share: 0.5);
      if (_mapOpen) setState(() => _fitToken++);
    });
  }

  /// ✕ on the chart: drops the selection (and picked stretches).
  void _clearSelection() {
    setState(() => _marks = []);
    _onSelect(null);
  }

  void _onSelect(ViewRange? r, {bool refit = true}) {
    if (r != null && !Premium.pro.value) {
      _gate();
      return;
    }
    final wasNull = _sel == null;
    setState(() {
      if (r != null) _loopsOn = false; // a stretch is chosen on the map: back to the chart
      _sel = r;
      if (wasNull || r == null) {
        _lagSel.reset(); // a new selection starts fresh
        _selCache = null;
      }
      if (r != null) _marks = [];
      if (r == null) _slide = false;
      if (r != null && _slide && _series != null) _rememberSlideSize(_series!, r);
      if (refit && (r == null || wasNull)) _fitToken++;
    });
  }

  /// Selection made on the map: show it on the chart too.
  void _onMapSelectEnd() {
    final sel = _sel;
    if (sel == null) return;
    if (sel.t1 - sel.t0 < 3) {
      _onSelect(null, refit: false);
      return;
    }
    _chartKey.currentState?.showRange(sel.t0, sel.t1);
  }

  /// A tap on the figures of the chosen stretch: back to it, with the runner in its middle.
  void _goToSelection() {
    final sel = _sel;
    if (sel == null) return;
    _stopPlay();
    if (!_lock && (_cursorT == null || _cursorT! < sel.t0 || _cursorT! > sel.t1)) {
      _cursorT = (sel.t0 + sel.t1) / 2;
      _moved.value++;
    }
    _chartKey.currentState?.goTo(sel.t0, sel.t1);
  }

  /// A tap on a scale folds / unfolds it; what the scale is fitted to stays.
  void _toggleScale(bool left) {
    setState(() {
      if (left) {
        _leftOff = !_leftOff;
      } else {
        _rightOff = !_rightOff;
      }
    });
    _saveScales();
  }

  /// A long press: constant <-> fitted to the workout, folded or not.
  void _autoScale(bool left) {
    setState(() {
      if (left) {
        _hrAuto = !_hrAuto;
      } else if (speedMode) {
        _speedAuto = !_speedAuto;
      } else {
        _paceAuto = !_paceAuto;
      }
    });
    _saveScales();
  }

  void _saveScales() => SettingsStore.saveScales(_leftOff, _rightOff, _hrAuto, _speedAuto, _paceAuto);

  /// Total distance, total time and (time of the working laps).
  String _totals(WorkoutData d, ProcessedSeries s) {
    var work = 0.0;
    for (final l in s.laps) {
      if (!_excluded.contains(l.index)) work += l.timeSec;
    }
    final base = '${fmtKm(d.totalDistanceM)} ${tr('км', 'km')} · ${fmtHms(d.durationSec)}';
    return s.laps.isEmpty || _excluded.isEmpty ? base : '$base (${fmtHms(work)})';
  }

  Future<void> _toggleLap(LapStats l) async {
    final d = _data;
    if (d == null) return;
    if (!_gate()) return;
    final next = Set<int>.from(_excluded);
    if (!next.remove(l.index)) next.add(l.index);
    setState(() => _excluded = next);
    await SettingsStore.saveExcluded(_keyOf(d), next);
  }

  /// Some laps off -> all working; all working -> all off.
  Future<void> _toggleAllLaps(ProcessedSeries s) async {
    final d = _data;
    if (d == null) return;
    if (!_gate()) return;
    final next = _excluded.isEmpty ? {for (final l in s.laps) l.index} : <int>{};
    setState(() => _excluded = next);
    await SettingsStore.saveExcluded(_keyOf(d), next);
  }

  /// Picked laps as stretches: laps following each other make one stretch.
  List<ViewRange> _blocksOf(ProcessedSeries s, Set<int> picked) {
    final out = <ViewRange>[];
    LapStats? first, last;
    for (final l in s.laps) {
      if (picked.contains(l.index)) {
        first ??= l;
        last = l;
      } else if (first != null) {
        out.add(ViewRange(first.startSec, last!.endSec));
        first = last = null;
      }
    }
    if (first != null) out.add(ViewRange(first.startSec, last!.endSec));
    return out;
  }

  void _showLaps() {
    final s = _series;
    if (s == null) return;
    final h = MediaQuery.of(context).size.height * 0.9;
    _still.allowSnapshotting = true;
    Navigator.push(context, FixedSheetRoute<void>(
      height: h,
      context: context,
      sheetAnimationStyle: AnimationStyle.noAnimation,
      backgroundColor: _pal.surface,
      builder: (ctx) => DefaultTabController(
        length: 3,
        child: Column(children: [
          if (isLab) const _MeterTabs(),
          Container(margin: const EdgeInsets.fromLTRB(8, 0, 8, 8), height: 40, decoration: VolDeco.key(_pal.dark), child: TabBar(
            dividerColor: Colors.transparent, indicatorSize: TabBarIndicatorSize.tab, indicator: VolDeco.keyOn(_pal.dark), labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700), labelPadding: EdgeInsets.zero,
            labelColor: VolDeco.onInk(_pal.dark),
            unselectedLabelColor: _pal.muted,
            indicatorColor: _pal.pace,
            tabs: [
              Tab(
                child: Builder(
                  builder: (tc) => Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(tr('Круги', 'Laps')),
                    // (i): unfolds how to use the lap table
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        // from another tab it is a tap on the tab: the help stays as it was
                        final c = DefaultTabController.of(tc);
                        if (c.index == 0 && !c.indexIsChanging) {
                          _lapHelp.value = !_lapHelp.value;
                        } else {
                          c.animateTo(0);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(6, 8, 2, 8),
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _lapHelp,
                          builder: (_, open, __) =>
                              Icon(open ? Icons.info : Icons.info_outline, size: 18),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
              Tab(text: tr('Сводка', 'Summary')),
              Tab(text: tr('Анализ', 'Analysis')),
            ],
          )),
          Expanded(
            child: TabBarView(children: [
      KeepTab(child: StatefulBuilder(
        builder: (ctx, setSheet) => LapsTable(
          series: s,
          zones: _zonesNow,
          pal: _pal,
          selected: _selLap,
          excluded: _excluded,
          onToggle: (l) async {
            await _toggleLap(l);
            setSheet(() {});
          },
          onToggleAll: () async {
            await _toggleAllLaps(s);
            setSheet(() {});
          },
          picked: _pick,
          help: _lapHelp,
          onPick: (v) {
            setState(() {
              _pick = v;
              if (v.isEmpty) _marks = [];
            });
          },
          onShowLaps: (v) {
            final blocks = _blocksOf(s, v);
            if (blocks.isEmpty) return;
            Navigator.pop(ctx);
            final a = blocks.first.t0, b = blocks.last.t1;
            _chartKey.currentState?.showRange(a, b);
            setState(() {
              _loopsOn = false;
              _pick = v;
              if (blocks.length == 1) {
                // one stretch: the usual selection with its tools
                _sel = blocks.first;
                _marks = [];
              } else {
                _sel = null;
                _slide = false;
                _marks = blocks;
              }
              _cursorT = a;
              if (_data?.hasGps ?? false) _mapOpen = true;
              _fitToken++;
            });
          },
          onLap: (l) {
            Navigator.pop(ctx);
            _chartKey.currentState?.showRange(l.startSec, l.endSec);
            setState(() {
              _loopsOn = false;
              _selLap = l.index;
              _cursorT = l.startSec;
              _sel = null;
              if (_data?.hasGps ?? false) _mapOpen = true;
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _fitToken++);
              });
            });
          },
        ),
      )),
              // the summary of one workout is free; comparing several is Premium
              KeepTab(child: SummaryView(data: _data!, series: s, pal: _pal, excluded: _excluded, zones: _zonesNow)),
              KeepTab(child: ValueListenableBuilder<bool>(
                valueListenable: Premium.pro,
                builder: (ctx, pro, _) => pro
                    ? AnalysisView(
                        files: _folder,
                        zones: _zones,
                        pal: _pal,
                        onOpen: (f) {
                          Navigator.pop(ctx);
                          _openFolderFile(f);
                        },
                        onPickFolder: () {
                          Navigator.pop(ctx);
                          _openSettings();
                        },
                        onRival: _openRival,
                      )
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(
                              tr('Сравнение тренировок: дрейф пульса, время в зонах и темп на пульсе.',
                                  'Comparing workouts: heart-rate drift, time in zones and pace on the pulse.'),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: _pal.text),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              icon: const Icon(Icons.lock_outline),
                              label: Text(tr('Анализ в Premium', 'Analysis is in Premium')),
                              onPressed: () => needPro(ctx),
                            ),
                          ]),
                        ),
                      ),
              )),
            ]),
          ),
        ]),
      ),
    )).whenComplete(() {
      _still.allowSnapshotting = false;
      FrameMeter.place = _MeterTabs.chart;
    });
  }

  void _showRecent() {
    if (!_gate()) return;
    showModalBottomSheet(
      sheetAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: _pal.surface,
      constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8, maxWidth: double.infinity),
      builder: (ctx) => _RecentList(
        items: _recent,
        pal: _pal,
        onOpen: (r) {
          Navigator.pop(ctx);
          _openPath(r.path, remember: true);
        },
      ),
    );
  }

  // ---- title -----------------------------------------------------------------

  static const _wd = {
    'ru': ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'],
    'en': ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
    'de': ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'],
    'ro': ['Lu', 'Ma', 'Mi', 'Jo', 'Vi', 'Sâ', 'Du'],
    'es': ['lu', 'ma', 'mi', 'ju', 'vi', 'sá', 'do'],
    'fr': ['lun', 'mar', 'mer', 'jeu', 'ven', 'sam', 'dim'],
    'it': ['lun', 'mar', 'mer', 'gio', 'ven', 'sab', 'dom'],
    'pl': ['pn', 'wt', 'śr', 'cz', 'pt', 'sb', 'nd'],
    'pt': ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'],
    'ja': ['月', '火', '水', '木', '金', '土', '日'],
    'uk': ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'],
    'nl': ['ma', 'di', 'wo', 'do', 'vr', 'za', 'zo'],
  };
  static const _mon = {
    'ru': ['янв', 'фев', 'мар', 'апр', 'май', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'],
    'en': ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
    'de': ['Jan', 'Feb', 'Mär', 'Apr', 'Mai', 'Jun', 'Jul', 'Aug', 'Sep', 'Okt', 'Nov', 'Dez'],
    'ro': ['ian', 'feb', 'mar', 'apr', 'mai', 'iun', 'iul', 'aug', 'sep', 'oct', 'noi', 'dec'],
    'es': ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'],
    'fr': ['janv', 'févr', 'mars', 'avr', 'mai', 'juin', 'juil', 'août', 'sept', 'oct', 'nov', 'déc'],
    'it': ['gen', 'feb', 'mar', 'apr', 'mag', 'giu', 'lug', 'ago', 'set', 'ott', 'nov', 'dic'],
    'pl': ['sty', 'lut', 'mar', 'kwi', 'maj', 'cze', 'lip', 'sie', 'wrz', 'paź', 'lis', 'gru'],
    'pt': ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'],
    'ja': ['1月', '2月', '3月', '4月', '5月', '6月', '7月', '8月', '9月', '10月', '11月', '12月'],
    'uk': ['січ', 'лют', 'бер', 'кві', 'тра', 'чер', 'лип', 'сер', 'вер', 'жов', 'лис', 'гру'],
    'nl': ['jan', 'feb', 'mrt', 'apr', 'mei', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec'],
  };

  /// "Вт 08 дек 2026 15:36-17:31" in the interface language.
  static String _fmtRange(DateTime st, DateTime fin) {
    String two(int v) => v.toString().padLeft(2, '0');
    String hm(DateTime x) => '${two(x.hour)}:${two(x.minute)}';
    final c = _wd.containsKey(Lang.code.value) ? Lang.code.value : 'en';
    return '${_wd[c]![st.weekday - 1]} ${two(st.day)} ${_mon[c]![st.month - 1]} ${st.year} '
        '${hm(st)}-${hm(fin)}';
  }

  String _clockAt(double t) {
    final st = _data?.startTime;
    if (st == null) return fmtHms(t);
    final x = st.toLocal().add(Duration(milliseconds: (t * 1000).round()));
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(x.hour)}:${two(x.minute)}:${two(x.second)}';
  }

  static String _dateOf(WorkoutData d) {
    final st = (d.startTime ?? _firstTime(d))?.toLocal();
    if (st == null) return d.name ?? 'Runkee';
    // "15 фев 2026"
    final c = _mon.containsKey(Lang.code.value) ? Lang.code.value : 'en';
    return '${st.day} ${_mon[c]![st.month - 1]} ${st.year}';
  }

  /// Everything the short header leaves out.
  /// The totals of the open workout; ‹ › go to the neighbours, the window stays.
  void _showInfo() {
    showDialog(
      context: context,
      builder: (ctx) => ValueListenableBuilder<int>(
        valueListenable: _opened,
        builder: (ctx, _, __) {
          final d = _data, s = _series, pal = _pal;
          if (d == null || s == null) return const SizedBox();
          final land = MediaQuery.of(ctx).orientation == Orientation.landscape;
          return Dialog(
            backgroundColor: pal.surface,
            surfaceTintColor: Colors.transparent,
            insetPadding: EdgeInsets.symmetric(horizontal: land ? 60 : 28, vertical: land ? 8 : 24),
            shape: blockDialogShape(pal, 18),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
              child: _infoBody(ctx, d, s, pal, land ? 4 : 2),
            ),
          );
        },
      ),
    );
  }

  Widget _infoBody(BuildContext ctx, WorkoutData d, ProcessedSeries s, Palette pal, int columns) {
    final st = (d.startTime ?? _firstTime(d))?.toLocal();
    final fin = d.points.last.timestamp?.toLocal() ?? st;
    String two(int v) => v.toString().padLeft(2, '0');
    final c = _wd.containsKey(Lang.code.value) ? Lang.code.value : 'en';
    final day = st == null ? '' : '${_wd[c]![st.weekday - 1]}, ${_dateOf(d)}';
    final hours = st == null ? '' : '${two(st.hour)}:${two(st.minute)} – ${two(fin!.hour)}:${two(fin.minute)}';
    final t = InfoTotals.of(d, s);

    Widget tile(IconData i, Color col, String? value, String label) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(i, size: 18, color: col),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(value ?? '–',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w700, color: value == null ? pal.muted : pal.text, height: 1.1)),
                  const SizedBox(height: 2),
                  Text(label, style: TextStyle(fontSize: 12, color: pal.muted, height: 1.1)),
                ]),
              ),
            ]),
          ),
        );

    final bpm = tr('уд', 'bpm');
    // what the watch has worked out, one digit after the point
    String? one(String k) => d.garmin[k] == null ? null : Lang.num(d.garmin[k]!.toStringAsFixed(1));
    // a figure that is not known stands as a dash: the window keeps its size from one workout to
    // another, and the arrows stay under the finger
    final tiles = <Widget>[
      tile(Icons.straighten, pal.pace, '${fmtKm(d.totalDistanceM)} ${tr('км', 'km')}', tr('Дистанция', 'Distance')),
      tile(Icons.schedule, _Ic.green, fmtHms(t.moving), tr('Время', 'Time')),
      tile(Icons.speed, pal.pace, t.pace == null ? null : '${fmtPace(t.pace!)} ${paceUnit()}',
          speedMode ? tr('Средняя скорость', 'Average speed') : tr('Средний темп', 'Average pace')),
      tile(Icons.pause_circle_outline, _Ic.green, fmtHms(d.durationSec), tr('С паузами', 'With pauses')),
      tile(Icons.favorite, pal.hr, t.avgHr == null ? null : '${t.avgHr!.round()} $bpm', tr('Средний пульс', 'Average HR')),
      tile(Icons.favorite_border, pal.hr, t.maxHr == null ? null : '${t.maxHr!.round()} $bpm', tr('Макс. пульс', 'Max HR')),
      tile(Icons.landscape_outlined, pal.eleText, t.up == null ? null : '${t.up!.round()} ${tr('м', 'm')}',
          tr('Общий подъём', 'Total ascent')),
      tile(Icons.local_fire_department_outlined, _Ic.coral, t.kcal == null ? null : '${t.kcal!.round()}',
          tr('Калории', 'Calories')),
      tile(Icons.flag_outlined, _Ic.sky, s.laps.isEmpty ? null : '${s.laps.length}', tr('Круги', 'Laps')),
      tile(Icons.monitor_heart_outlined, _Ic.violet, one('vo2max'), 'VO₂max'),
      tile(Icons.air, _Ic.green, one('te'), tr('Аэроб. эффект', 'Aerobic effect')),
      tile(Icons.bolt, _Ic.coral, one('anaerobicTe'), tr('Анаэроб. эффект', 'Anaerobic effect')),
    ];
    final effect = t.effect;
    Widget arrow(int way) {
      final go = _loading ? null : _neighbour(way);
      return Semantics(
        button: true,
        enabled: go != null,
        label: way < 0 ? tr('Предыдущая тренировка', 'Previous workout') : tr('Следующая тренировка', 'Next workout'),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: go,
          child: SizedBox(
              width: 44,
              height: 52,
              child: Icon(way < 0 ? Icons.chevron_left : Icons.chevron_right,
                  size: 34, color: go == null ? pal.muted.withOpacity(.3) : pal.pace)),
        ),
      );
    }

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        arrow(-1),
        Expanded(
          child: Column(children: [
            // the date opens the window in the header and closes it here
            Semantics(
              button: true,
              label: MaterialLocalizations.of(ctx).closeButtonLabel,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => Navigator.pop(ctx),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(day,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: pal.pace)),
                    const SizedBox(height: 2),
                    Text(hours, style: TextStyle(fontSize: 14, color: pal.muted)),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(d.name ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: pal.text)),
          ]),
        ),
        arrow(1),
      ]),
      const SizedBox(height: 10),
      Divider(height: 1, color: pal.muted.withOpacity(0.3)),
      const SizedBox(height: 4),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Column(children: [
          for (var k = 0; k < tiles.length; k += columns)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var n = k; n < k + columns; n++) n < tiles.length ? tiles[n] : const Spacer(),
            ]),
          Row(children: [
            tile(
                Icons.insights,
                _Ic.violet,
                effect == null ? null : _effectName(effect),
                // always two lines: the window keeps its height
                '${tr('Основной эффект', 'Primary effect')}\n${effect == null ? '' : _effectKind(effect)}'),
          ]),
        ]),
      ),
    ]);
  }

  static String _effectName(int k) => switch (k) {
        1 => tr('Восстановление', 'Recovery'),
        2 => tr('База', 'Base'),
        3 => tr('Темп', 'Tempo'),
        4 => tr('Порог', 'Threshold'),
        5 => 'VO₂max',
        6 => tr('Анаэробная ёмкость', 'Anaerobic capacity'),
        _ => tr('Спринт', 'Sprint'),
      };

  static String _effectKind(int k) => k <= 2
      ? tr('низкая аэробная нагрузка', 'low aerobic')
      : k <= 5
          ? tr('высокая аэробная нагрузка', 'high aerobic')
          : tr('анаэробная нагрузка', 'anaerobic');

  static String _titleOf(WorkoutData d) {
    final st = (d.startTime ?? _firstTime(d))?.toLocal();
    if (st == null) return d.name ?? 'Runkee';
    final fin = d.points.last.timestamp?.toLocal() ?? st;
    return _fmtRange(st, fin);
  }

  static String _recentTitle(RecentItem r) {
    if (r.start == null) return r.title; // saved by an older version
    final st = DateTime.fromMillisecondsSinceEpoch(r.start!);
    final fin = DateTime.fromMillisecondsSinceEpoch(r.end ?? r.start!);
    return _fmtRange(st, fin);
  }

  static String _recentInfo(RecentItem r) {
    if (r.km == null) return r.info;
    return [
      if (r.name != null) r.name!,
      '${fmtKm(r.km! * 1000)} ${tr('км', 'km')}',
      if (r.sec != null) fmtHms(r.sec!),
      if (r.laps != null) '${r.laps} ${tr('кр.', 'laps')}',
    ].join(' · ');
  }

  static DateTime? _firstTime(WorkoutData d) {
    for (final p in d.points) {
      if (p.timestamp != null) return p.timestamp;
    }
    return null;
  }

  Future<void> _chooseLang() async {
    final pal = _pal;
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: pal.surface,
        children: [
          for (final e in Lang.names.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, e.key),
              child: Row(children: [
                Icon(e.key == Lang.code.value ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: pal.pace, size: 20),
                const SizedBox(width: 12),
                Text(e.value, style: TextStyle(fontSize: 16, color: pal.text)),
              ]),
            ),
        ],
      ),
    );
    if (code != null) SettingsStore.setLang(code);
  }

  Future<void> _chooseOrientation() async {
    final pal = _pal;
    final opts = {
      'auto': tr('Автоповорот', 'Auto rotate'),
      'portrait': tr('Вертикально', 'Portrait'),
      'landscape': tr('Горизонтально', 'Landscape'),
    };
    final o = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: pal.surface,
        children: [
          for (final e in opts.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, e.key),
              child: Row(children: [
                Icon(
                    e.key == SettingsStore.orientation
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: pal.pace,
                    size: 20),
                const SizedBox(width: 12),
                Text(e.value, style: TextStyle(fontSize: 16, color: pal.text)),
              ]),
            ),
        ],
      ),
    );
    if (o != null) {
      await SettingsStore.setOrientation(o);
      if (mounted) setState(() {});
    }
  }

  Future<void> _openImport() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const ImportScreen()));
    if (!mounted) return;
    _loadFolder();
    Vo2History.refresh();
  }

  /// The folder row of the start page: the same choice as in the settings.
  Future<void> _pickFolder() async {
    if (!await pickRunkeeFolder(context) || !mounted) return;
    setState(() {});
    _loadFolder();
    Vo2History.refresh();
  }

  Future<void> _openGarmin() async {
    final pick = await Navigator.push<GarminPick>(
        context, MaterialPageRoute(builder: (_) => GarminScreen(keep: _keepGarmin)));
    if (pick == null) return;
    if (pick.file case final f?) {
      _openFolderFile(f);
    } else {
      _openPath(pick.path, name: pick.name, own: true);
    }
  }

  /// A workout downloaded and not opened: into the folder; the name of the file, null: not saved.
  /// [again]: downloaded once more, lies beside the old one unless it is the very same file.
  Future<String?> _keepGarmin(String path, bool again) async {
    final r = await _loadInIsolate(path, 0);
    if (r.data.device != null) await Owners.mark([r.data.device!], mine: true);
    final out = await SettingsStore.loadExcluded(_keyOf(r.data));
    return _saveToFolder(path, r.data, r.series, own: true, excluded: out ?? const {}, again: again);
  }

  void _setFull(bool v) {
    setState(() => _full = v);
    _applySystemUi();
  }

  /// Phone status bar: hidden by the setting "Hide the status bar"; the chart's full screen hides everything.
  Future<void> _applySystemUi() async {
    final hide = await SettingsStore.flag('hide_status');
    if (mounted && hide != _hideStatus) setState(() => _hideStatus = hide);
    if (_full) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else if (hide) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: [SystemUiOverlay.bottom]);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  // ---- build -------------------------------------------------------------------

  /// Camera cut-out in the top bar (when the status bar is hidden), in logical pixels.
  Rect? _cutout(BuildContext context) {
    if (!_hideStatus) return null;
    for (final f in MediaQuery.of(context).displayFeatures) {
      if (f.type == DisplayFeatureType.cutout && f.bounds.top < 60 && f.bounds.width < 200) return f.bounds;
    }
    return null;
  }

  /// The title stays left of the camera.
  Widget _leftOfCutout(BuildContext context, Widget title) {
    final c = _cutout(context);
    if (c == null) return title;
    return ConstrainedBox(constraints: BoxConstraints(maxWidth: math.max(60.0, c.left - 6 - 12)), child: title);
  }

  /// The app icon and the date in the top bar. Everything stays left of the camera and of the
  /// buttons: if there is not enough room (a large system font) the gaps close up, then the
  /// icon goes. The date is never cut and is the same size for every workout.
  /// ‹ date › : the workouts before and after; a tap on the date tells about this one.
  Widget _dateTitle(WorkoutData d, ProcessedSeries s, Palette pal) => LayoutBuilder(builder: (ctx, bc) {
        final date = _dateOf(d);
        final style = TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: pal.barText);
        final tp = TextPainter(
          text: TextSpan(text: date, style: DefaultTextStyle.of(ctx).style.merge(style)),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(ctx),
          maxLines: 1,
        )..layout();
        final w = tp.width.ceilToDouble();
        tp.dispose();

        final c = _cutout(ctx);
        final room = c == null ? bc.maxWidth : math.min(bc.maxWidth, c.left);
        // the icon is as high as the buttons on the right, whose row is shrunk beside the camera
        final icon = 33.4 * _barScale(ctx);
        const left = 9.5;
        // in the middle between the icon and the camera; a long date takes that room
        final gap = c == null ? 10.0 : ((room - left - icon - w) / 2).clamp(3.0, 20.0).toDouble();
        final tight = left + icon + 3 + w > room;
        return SizedBox(
          height: 46,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: tight ? 4 : left),
            // the icon is only a sign; the date opens the window of the workout
            Transform.translate(
              offset: const Offset(0, .33), // two dots of the screen lower than the middle of the buttons
              child: Image.asset(isLab ? 'assets/icon_lab.png' : 'assets/icon_play.png',
                  width: icon, height: icon, filterQuality: FilterQuality.medium, excludeFromSemantics: true),
            ),
            SizedBox(width: gap),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _showInfo,
              child: SizedBox(
                  width: w,
                  height: 46,
                  child: Center(child: Text(date, maxLines: 1, softWrap: false, style: style))),
            ),
          ]),
        );
      });

  /// How much the row of buttons is shrunk to stand right of the camera, see [_avoidCutout].
  double _barScale(BuildContext context) {
    final c = _cutout(context);
    if (c == null) return 1;
    final w = math.max(80.0, MediaQuery.of(context).size.width - c.right - 6);
    return math.min(1, w / _barWidth);
  }

  static const _barWidth = 208.0; // of the five buttons at full size

  /// The top-bar buttons stay right of the camera (shrunk a little if they do not fit).
  List<Widget> _avoidCutout(BuildContext context, List<Widget> actions) {
    final c = _cutout(context);
    if (c == null) return actions;
    final w = MediaQuery.of(context).size.width - c.right - 6;
    return [
      SizedBox(
        width: math.max(80.0, w),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Row(mainAxisSize: MainAxisSize.min, children: actions),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncShake());
    final s = _series;
    if (isLab) _MeterTabs.look(map: _mapOpen, d3: _map3d, own: _ownMap && !_satellite, loops: _loopsOn);
    final pal = _pal;
    final dark = pal.dark;
    final landscape = MediaQuery.of(context).orientation == Orientation.landscape;
    if (_full && !landscape) {
      // turned back to portrait: leave full screen
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _full) _setFull(false);
      });
    }
    final full = _full && landscape && s != null && !_loading;
    final hideBar = _hideStatus && !landscape && !full;
    final scaffold = Scaffold(
      // a workout on screen: the page shows only in the 2 px gaps between the panels
      backgroundColor: s != null && _data != null && !_loading ? pal.gap : pal.bg,
      appBar: full ? null : AppBar(
        toolbarHeight: 48,
        backgroundColor: pal.appBar,
        flexibleSpace: const VolBar(),
        surfaceTintColor: Colors.transparent,
        titleSpacing: _data != null && s != null ? 0 : 12,
        title: _data != null && s != null
            ? _dateTitle(_data!, s, pal)
            : _leftOfCutout(context, Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_data == null ? 'Runkee' : _titleOf(_data!),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: _data == null
                    ? TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: pal.barText)
                    : TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: pal.barText)),
            if (_data != null && s != null)
              // a long workout name is cut with "…"; nothing runs under the icons
              ClipRect(child: Row(children: [
                if (_data!.name != null)
                  Flexible(
                    child: Text('${_data!.name!} · ',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: pal.barText)),
                  ),
                Text(_totals(_data!, s),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: pal.barText)),
              ])),
          ],
        )),
        actions: _avoidCutout(context, [
          if (s != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: tr('Круги', 'Laps'),
              padding: EdgeInsets.zero,
            icon: VolKey(child: Icon(Icons.analytics_rounded, color: pal.pace, size: 22)),
              onPressed: _showLaps,
            ),
          if (s != null)
            IconButton(
              tooltip: tr('Погода', 'Weather'),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
            icon: VolKey(child: Icon(Icons.wb_cloudy_outlined, size: 20, color: _weather == null ? pal.muted : _Ic.sky)),
              onPressed: _weather == null ? null : _showWeather,
            ),
          IconButton(
            tooltip: tr('Ориентация экрана', 'Screen orientation'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            icon: VolKey(child: Icon(size: 20,
                switch (SettingsStore.orientation) {
                  'portrait' => Icons.stay_current_portrait,
                  'landscape' => Icons.stay_current_landscape,
                  _ => Icons.screen_rotation,
                },
                color: _Ic.green)),
            onPressed: () async {
              // auto -> portrait -> landscape -> auto
              final next = switch (SettingsStore.orientation) {
                'auto' => 'portrait',
                'portrait' => 'landscape',
                _ => 'auto',
              };
              await SettingsStore.setOrientation(next);
              if (mounted) setState(() {});
            },
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: tr('Открыть файл', 'Open file'),
            padding: EdgeInsets.zero,
            icon: const VolKey(child: Icon(Icons.folder_open, size: 20, color: _Ic.amber)),
            onPressed: _openFile,
          ),
          PopupMenuButton<int>(
            popUpAnimationStyle: AnimationStyle.noAnimation,
            padding: EdgeInsets.zero,
            icon: VolKey(child: Icon(Icons.more_vert, size: 20, color: pal.dark ? const Color(0xFFBA68C8) : _Ic.violet)),
            onSelected: (v) {
              if (v == 1) _showRecent();
              if (v == 11) _openSample();
              if (isLab && v == 5) _openGarmin();
              if (v == 6) _showFolder();
              if (v == 7) _openSettings();
              if (v == 8) SettingsStore.setDark(!SettingsStore.darkMode.value);
              if (v == 10) _openVo2();
              if (v == 12) _changeOwner();
              if (isLab && v == 9) _openImport();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 10,
                  child: ListTile(
                      leading: const Icon(Icons.speed, color: _Ic.green),
                      title: Text(tr('Оценка уровня VO₂max', 'VO₂max level estimate')))),
              if (isLab)
                const PopupMenuItem(
                  value: 5,
                  child: ListTile(
                      leading: Icon(Icons.cloud_download_outlined), title: Text('Garmin Connect'))),
              PopupMenuItem(
                  value: 1,
                  child: ListTile(
                      leading: const Icon(Icons.history), title: Text(tr('Последние', 'Recent')))),
              PopupMenuItem(
                  value: 11,
                  child: ListTile(
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(tr('Пример тренировки', 'Sample workout')))),
              PopupMenuItem(
                  value: 6,
                  child: ListTile(
                      leading: const Icon(Icons.folder_special_outlined),
                      title: Text(tr('Тренировки из папки', 'Workouts from folder')),
                      subtitle: FolderStore.uri == null
                          ? Text(tr('Выберите папку в Настройках', 'Choose the folder in Settings'))
                          : null)),
              if (_own != null && _ownName != null)
                PopupMenuItem(
                    value: 12,
                    child: ListTile(
                        leading: Icon(_own! ? Icons.group_outlined : Icons.person_outline, color: _Ic.sky),
                        title: Text(_own!
                            ? tr('Перенести в чужие', 'Move to not mine')
                            : tr('Перенести в мои', 'Move to mine')))),
              if (isLab)
                PopupMenuItem(
                  value: 9,
                  child: ListTile(
                      leading: const Icon(Icons.archive_outlined),
                      title: Text(tr('Загрузить архив', 'Import archive')))),
              PopupMenuItem(
                  value: 8,
                  child: ListTile(
                      leading: Icon(SettingsStore.darkMode.value ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
                      title: Text(SettingsStore.darkMode.value
                          ? tr('Дневная тема', 'Day theme')
                          : tr('Ночная тема', 'Night theme')))),
              PopupMenuItem(
                  value: 7,
                  child: ListTile(
                      leading: const Icon(Icons.settings_outlined),
                      title: Text(tr('Настройки', 'Settings')))),
            ],
          ),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : s == null
              ? _Empty(
                  onOpen: _openFile,
                  error: _error,
                  recent: _recent,
                  pal: pal,
                  onRecent: (r) => _openPath(r.path),
                  folder: _folder,
                  folderName: FolderStore.name,
                  onFolderFile: _openFolderFile,
                  onImport: _openImport,
                  onFolder: _pickFolder,
                  onSample: _openSample,
                )
              : ValueListenableBuilder<int>(
                  valueListenable: _moved,
                  child: _controls(context, s, pal),
                  builder: (_, __, controls) {
                    if (_still.allowSnapshotting && !_playing) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _still.clear();
                      });
                    }
                    return SnapshotWidget(
                      controller: _still,
                      mode: SnapshotMode.permissive,
                      // of a size of its own: what moves inside does not lay out and paint the
                      // whole screen anew
                      child: SizedBox.expand(child: _body(context, s, pal, controls!)),
                    );
                  },
                ),
    );
    final page = PopScope(
        canPop: _rival == null,
        onPopInvokedWithResult: (did, _) {
          if (!did) _rivalBack();
        },
        child: scaffold);
    if (!hideBar) return page;
    // status bar hidden: the app takes its place (nothing goes under the camera, see _avoidCutout)
    return MediaQuery.removePadding(context: context, removeTop: true, child: page);
  }

  /// The row of buttons under the chart and the map.
  Widget _controls(BuildContext context, ProcessedSeries s, Palette pal) {
    final landscape = MediaQuery.of(context).orientation == Orientation.landscape;
    return _frame(pal, _Controls(
      data: _data!,
      series: s,
      excluded: _excluded,
      pal: pal,
      onShare: _shareView,
      loopsOn: _loopsOn,
      onLoops: _loopsOn || s.loops.isNotEmpty ? _toggleLoops : null,
      viewport: _viewport,
      onReset: () => _chartKey.currentState?.resetZoom(),
      onFitAll: () => _chartKey.currentState?.fitAll(),
      onMap: (_data?.hasGps ?? false)
          ? () => setState(() {
                _mapOpen = !_mapOpen;
                _fitToken++;
              })
          : null,
      mapOpen: _mapOpen,
      onFull: landscape ? () => _setFull(true) : null,
      byDistance: _byDistance,
      onAxis: _toggleAxis,
      playing: _playing,
      speed: _speeds[_speedIdx],
      onPlay: _togglePlay,
      onSpeed: _nextSpeed,
      lock: _lock,
      onLock: _toggleLock,
    ));
  }

  /// The row above the chart: the figures under the cursor, or the loops.
  Widget _readout(ProcessedSeries s, Palette pal) => _loopsOn
      ? RepaintBoundary(
          key: _barShot,
          child: ListenableBuilder(listenable: Listenable.merge([_moved, _viewport]), builder: (context, _) => LoopsBar(
            loops: s.loops[_loopSet],
            pal: pal,
            hot: _loopHot,
            onTap: _pickLoop,
            onHold: _pickLoops,
            now: LoopsChart.loopAt(s.loops[_loopSet], _cursorT),
            land: MediaQuery.of(context).orientation == Orientation.landscape,
          )))
      : _figures(s, pal);

  Widget _figures(ProcessedSeries s, Palette pal) => _Readout(
        series: s,
        t: _cursorT,
        pal: pal,
        cadence: _showCadence,
        hr: _showHr,
        pace: _showPace,
        ele: _showEle,
        eff: _showEff,
        power: _showPower,
        onHr: () => setState(() => _showHr = !_showHr),
        onPace: () => setState(() => _showPace = !_showPace),
        onEle: () => setState(() => _showEle = !_showEle),
        onCadence: () {
          if (_gate()) setState(() => _showCadence = !_showCadence);
        },
        onEff: () {
          if (!_gate()) return;
          setState(() => _showEff = !_showEff);
          SettingsStore.saveEff(_showEff);
        },
        onPower: () {
          if (_gate()) setState(() => _showPower = !_showPower);
        },
        lapFlags: _lapFlags,
        pro: Premium.pro.value,
        onLapFlags: () => setState(() => _lapFlags = !_lapFlags),
      );

  Widget _body(BuildContext context, ProcessedSeries s, Palette pal, Widget controls) {
    final landscape = MediaQuery.of(context).orientation == Orientation.landscape;

    // the selection waits until the loops are closed
    final sel = _loopsOn ? null : _sel;
    final chart = WorkoutChart(
      key: _chartKey,
      over: _loopsOn
          ? LoopsChart(
              series: s,
              loops: s.loops[_loopSet],
              zones: _zonesNow,
              pal: pal,
              hot: _loopHot,
              last: _loopLast,
              scales: (_loopsHr, _loopsPace),
              onScale: _loopsScale,
              cursorT: _cursorT,
              onSeek: _loopSeek,
              onView: (v) => _loopView.value = v)
          : null,
      overRange: _loopsOn ? _loopRange(s) : null,
      overOthers: _loopsOn
          ? [
              for (var k = 0; k < s.loops.length; k++)
                if (k != _loopSet) ViewRange(s.loops[k].t0, s.loops[k].t1)
            ]
          : const [],
      onOverSeek: _loopStrip,
      series: s,
      zones: _zonesNow,
      showCadence: _showCadence && (_data?.hasCadence ?? false),
      cursorT: _cursorT,
      onTapTime: _onTapTime,
      onDoubleTapTime: _onDoubleTapTime,
      viewport: _viewport,
      palette: pal,
      selection: _sel,
      marks: _marks,
      onSelect: _onSelect,
      excluded: _excluded,
      lapFlags: _lapFlags,
      rival: _rival,
      rivalDay: _rivalDay,
      onCloseRival: _closeRival,
      selectionSlide: _slide,
      slideAt: (mid) => _slideWindow(s, mid),
      onCloseSelection: (_sel != null || _marks.isNotEmpty) ? _clearSelection : null,
      onSetSlide: (v) {
        if (v != _slide) _toggleSlide();
      },
      onUserGesture: _stopPlay,
      leftOff: _leftOff,
      rightOff: _rightOff,
      leftAuto: _hrAuto,
      rightAuto: speedMode ? _speedAuto : _paceAuto,
      onAutoScale: _autoScale,
      onToggleScale: _toggleScale,
      overscroll: _lock,
      bare: _shooting,
      showHr: _showHr,
      showPace: _showPace,
      showEle: _showEle || !Premium.pro.value, // free: the figure is not there to bring it back
      showEff: _showEff,
      showPower: _showPower,
      curve: _smoothing,
      overviewPace: _overviewPace,
      onToggleOverview: () {
        setState(() => _overviewPace = !_overviewPace);
        SettingsStore.setFlag('overview_pace', _overviewPace);
      },
    );

    final Widget chartW = Stack(children: [
      // the chart and the map are drawn apart: the runner's steps do not redraw the chart
      Positioned.fill(child: RepaintBoundary(child: chart)),
      if (!_shooting && !_loopsOn)
      Positioned(
        left: 0,
        bottom: 0,
        width: 34,
        height: chartBottomBand,
        child: Tooltip(
          message: _byDistance ? tr('Ось: километры', 'Axis: distance') : tr('Ось: время', 'Axis: time'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleAxis,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 0, 0),
              // exactly 26 x 26: same centre as the old 30 x 30 button, 2 px to the right
              child: Align(
                  alignment: Alignment.topLeft,
                  child: Still((_byDistance, pal), () => _AxisSwitch(byDistance: _byDistance, pal: pal))),
            ),
          ),
        ),
      ),
    ]);
    Widget main = chartW;
    if (_mapOpen) {
      final map = ListenableBuilder(
        listenable: Listenable.merge([_viewport, _loopView]),
        builder: (_, __) {
          final vr = _viewport.value;
          final seg = _loopsOn
              ? _loopRange(s)
              : _sel ?? (_marks.isNotEmpty ? ViewRange(_marks.first.t0, _marks.last.t1) : vr);
          final a = seg.t0.clamp(s.tMin, s.tMax).toDouble();
          final b = seg.t1.clamp(s.tMin, s.tMax).toDouble();
          return RepaintBoundary(
              child: TrackMap(
            series: s,
            segT0: a,
            segT1: b,
            marks: _loopsOn ? _loopMarks(s) : _marks,
            loops: _loopsOn,
            loopChip: _nowChip(s, pal.dark),
            cursorT: _cursorT,
            fitToken: _fitToken,
            satellite: _satellite && Premium.pro.value,
            map3d: _map3d && Premium.pro.value,
            onToggle3d: () {
              if (_gate()) setState(() => _map3d = !_map3d);
            },
            ownMap: _ownMap,
            on3dFail: () {
              if (!_map3d) return;
              setState(() => _map3d = false);
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                    SnackBar(content: Text(tr('3D сейчас недоступно', '3D is not available right now'))));
            },
            bare: _shooting,
            showRunner: Premium.pro.value,
            // time of day where the runner is
            title: _clockAt(_cursorT ?? a),
            onClose: () => setState(() => _mapOpen = false),
            onPickTime: _onPickTime,
            onSelect: (r) => _onSelect(r, refit: false),
            onSelectEnd: _onMapSelectEnd,
            follow: true,
            syncZoom: _syncZoom,
            focus: _loopFocus(s),
            onSyncZoom: (v) {
              setState(() => _syncZoom = v);
              SettingsStore.setFlag('sync_zoom', v);
            },
            onMapRange: _loopsOn ? null : (a, b) => _chartKey.currentState?.showRange(a, b, glide: true),
            dark: pal.dark,
            colorMode: _trackColor,
            zones: _zonesNow,
            female: _data?.female ?? false,
            bike: speedMode,
            run: _data?.sport == 1,
            onColorMode: (m) {
              setState(() => _trackColor = m);
              SettingsStore.saveTrackColor(m);
            },
            windFrom: _weather?.start.windFrom,
            windSpeed: _weather?.start.wind,
            trail: _trail,
            bubble: _bubble,
            rival: _rival,
            rivalDay: _rivalDay,
            lapFlags: _lapFlags,
            flipToken: _flipToken,
            start: _data?.startTime,
            playRate: _playing ? _speeds[_speedIdx].toDouble() : 1,
            // the map keeps the runner (free: the visible stretch) in the middle; in the loops it
            // stays where it is while the pin is off
            followRunner: !_loopsOn || _lock,
            onToggleSatellite: () {
              if (!_gate()) return;
              // from the 3D map: to the satellite, whatever lay under it
              setState(() {
                _satellite = _map3d || !_satellite;
                _map3d = false;
              });
              SettingsStore.saveSatellite(_satellite);
            },
          ));
        },
      );
      // 2 px gaps everywhere (the page colour shows through)
      main = landscape
          ? Row(children: [
              Expanded(flex: 3, child: chartW),
              const SizedBox(width: 2),
              // the chart carries its own 2 px at the top; the map gets the same
              Expanded(
                flex: 2,
                child: Column(children: [
                  const SizedBox(height: 2),
                  Expanded(child: _frame(pal, map, clip: true)),
                ]),
              ),
            ])
          : Column(children: [
              Expanded(flex: 3, child: SizedBox.expand(child: chartW)),
              const SizedBox(height: 2),
              Expanded(flex: 2, child: SizedBox.expand(child: _frame(pal, map, clip: true))),
            ]);
    }

    if (_full && landscape) {
      // With the map open its own buttons take the right edge, so these two go
      // to the right edge of the chart instead of on top of them.
      final pad = MediaQuery.of(context).padding;
      final w = MediaQuery.of(context).size.width - pad.left - pad.right;
      // below the data row, the selection bar and the distance strip (30)
      final btnTop = pad.top + _Readout.heightLand + (sel != null ? 32 : 0) + 30 + 4;
      final btnRight = _mapOpen ? pad.right + (w - 2) * 2 / 5 + 2 + 6 : 6.0;
      return Stack(children: [
        Positioned.fill(
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.zero,
              child: Column(children: [
                _frame(pal, _readout(s, pal)),
                if (sel != null) const SizedBox(height: 2),
                if (sel != null)
                  _frame(
                    pal,
                    _SelectionBar(
                      stats: _selStats(s),
                      pal: pal,
                      slide: _slide,
                      onSlide: _toggleSlide,
                      byDistance: _byDistance,
                      onEditTime: () => _editLength(dist: false),
                      onEditDist: () => _editLength(dist: true),
                      onGo: _goToSelection,
                    ),
                  ),
                Expanded(child: main),
              ]),
            ),
          ),
        ),
        Positioned(
          right: btnRight,
          top: btnTop,
          child: Material(
            color: pal.surface.withOpacity(0.85),
            shape: const CircleBorder(),
            elevation: 2,
            child: IconButton(
              icon: const Icon(Icons.fullscreen_exit, color: _Ic.indigo),
              onPressed: () => _setFull(false),
            ),
          ),
        ),
        Positioned(
          right: btnRight,
          top: btnTop + 50,
          child: Material(
            color: pal.surface.withOpacity(0.85),
            shape: const CircleBorder(),
            elevation: 2,
            child: IconButton(
              icon: Icon(_lock ? Icons.my_location : Icons.location_searching,
                  color: _lock ? pal.pace : pal.text),
              onPressed: _toggleLock,
            ),
          ),
        ),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
      children: [
        _frame(pal, _readout(s, pal)),
        if (sel != null) const SizedBox(height: 2),
        if (sel != null)
          _frame(pal, _SelectionBar(
            stats: _selStats(s),
            pal: pal,
            slide: _slide,
            onSlide: _toggleSlide,
            byDistance: _byDistance,
            onEditTime: () => _editLength(dist: false),
            onEditDist: () => _editLength(dist: true),
            onGo: _goToSelection,
          )),
        Expanded(child: SizedBox.expand(child: RepaintBoundary(key: _shot, child: main))),
        const SizedBox(height: 2),
        RepaintBoundary(child: controls),
      ],
    ),
    );
  }
}

// ---------------------------------------------------------------------------

/// One figure with its unit. Digits are tabular (all the same width) and, when
/// [sample] is given, the cell is never narrower than that sample, so the row
/// does not shake while the numbers change (playback, dragging a selection).
Widget _item(String v, Color c, Palette pal, [String? unit, String? sample, bool center = false, bool pale = false]) =>
    Still((v, c, pal, unit, sample, center, pale), () => _itemNew(v, c, pal, unit, sample, center, pale));

/// How much is left of the colour of a value whose line is off.
const _paleShare = .42;


Widget _itemNew(String v, Color c, Palette pal, String? unit, String? sample, bool center, bool pale) {
  Color of(Color x) => pale ? x.withOpacity(x.opacity * _paleShare) : x;
  InlineSpan span(String s) => TextSpan(children: [
        TextSpan(
            text: s,
            style: TextStyle(
                color: of(c),
                fontWeight: FontWeight.w800,
                fontFeatures: sample == null ? null : const [FontFeature.tabularFigures()])),
        if (unit != null) TextSpan(text: ' $unit', style: TextStyle(color: of(pal.muted), fontSize: 10)),
      ]);
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 5),
    child: sample == null
        ? Text.rich(span(v))
        : Stack(alignment: center ? Alignment.center : AlignmentDirectional.topStart, children: [
            Opacity(opacity: 0, child: Text.rich(span(sample))),
            Text.rich(span(v)),
          ]),
  );
}

/// Lab: tells the frame meter which tab is open.
class _MeterTabs extends StatefulWidget {
  /// The main screen counts apart with the map, without it and with the loops.
  static String _chart = '';
  static String get chart => _chart.isEmpty ? tr('График', 'Chart') : _chart;
  static void look({required bool map, required bool d3, required bool own, required bool loops}) {
    final was = chart;
    _chart = [loops ? tr('Круги', 'Loops') : tr('График', 'Chart'), if (map) d3 ? '3D' : own ? tr('новая карта', 'new map') : tr('карта', 'map')].join(' + ');
    if (FrameMeter.place == was) FrameMeter.place = _chart;
  }

  const _MeterTabs();
  @override
  State<_MeterTabs> createState() => _MeterTabsState();
}

class _MeterTabsState extends State<_MeterTabs> {
  TabController? _c;
  void _tell() =>
      FrameMeter.place = [tr('Таблица кругов', 'Laps'), tr('Сводка', 'Summary'), tr('Анализ', 'Analysis')][_c!.index];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = DefaultTabController.of(context);
    if (c == _c) return;
    _c = c..addListener(_tell);
    _tell();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Values under the cursor.
class _Readout extends StatelessWidget {
  static const height = 46.0;

  /// Landscape: one row, as high as the selection bar.
  static const heightLand = 32.0;
  static double heightOf(BuildContext c) =>
      MediaQuery.of(c).orientation == Orientation.landscape ? heightLand : height;
  final ProcessedSeries series;
  final double? t;
  final Palette pal;
  final bool hr, pace, ele, cadence, eff, power; // the lines that are on; a value whose line is off is paler
  final VoidCallback? onHr, onPace, onEle, onCadence, onEff, onPower; // a tap on the value: its line on / off
  final bool lapFlags;
  final bool pro; // free: time, distance, heart rate and pace only
  final VoidCallback? onLapFlags;
  static final _eleMax = Expando<double>();

  static Widget _tap(VoidCallback? f, String name, Widget child) => Semantics(
      button: true,
      label: name,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: f, child: child));

  const _Readout(
      {required this.series,
      this.pro = true,
      required this.pal,
      this.t,
      this.hr = true,
      this.pace = true,
      this.onHr,
      this.onPace,
      this.ele = true,
      this.onEle,
      this.cadence = false,
      this.eff = false,
      this.power = false,
      this.onCadence,
      this.onEff,
      this.onPower,
      this.lapFlags = false,
      this.onLapFlags});

  @override
  Widget build(BuildContext context) {
    final tt = t;
    final land = MediaQuery.of(context).orientation == Orientation.landscape;
    final rowH = _Readout.heightOf(context);
    if (tt == null) {
      return Container(
        height: rowH,
        color: pal.panel,
        alignment: Alignment.center,
        child: Text(
          tr('Нажатие — курсор, двойное — карта, долгое + протяжка — участок',
              'Tap — cursor, double tap — map, long press + drag — segment'),
          style: TextStyle(fontSize: 11.5, color: pal.muted),
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    final i = series.indexNearTime(tt);
    final lap = series.lapAt(tt);
    final hrNow = series.hr[i];
    final paceNow = series.paceMin[i];
    final cad = series.cad[i];
    final hasPow = series.power.isNotEmpty && (series.power[i] ?? 0) > 0;
    final hasEff = series.eff.isNotEmpty && series.eff[i].isFinite;
    final green = pal.dark ? const Color(0xFF66BB6A) : const Color(0xFF2E7D32);
    final amber = pal.dark ? const Color(0xFFFFA726) : const Color(0xFFE0A800);
    // two rows in four fixed columns: each value keeps its place, the upper one stands over the lower
    // time      distance   elevation  efficiency
    // pace      heart rate cadence    power
    final top = <Widget?>[
      _item(fmtHms(tt), pal.text, pal),
      _item(fmtKm(series.dist[i]), pal.text, pal, tr('км', 'km')),
      !pro ? null : _item('${series.ele[i].round()}', pal.eleText, pal, tr('м', 'm'), null, false, !ele),
      !pro ? null : hasEff ? _item(Lang.num(series.eff[i].toStringAsFixed(2)), amber, pal, tr('м/уд', 'm/beat'), null, false, !eff) : null,
    ];
    final bottom = <Widget?>[
      _item(fmtPace(paceNow), pal.pace, pal, paceUnit(), null, false, !pace),
      _item(hrNow.isNaN ? '–' : '${hrNow.round()}', pal.hr, pal, tr('уд', 'bpm'), null, false, !hr),
      !pro || cad.isNaN ? null : _item('${cad.round()}', pal.cad, pal, cadUnit(), null, false, !cadence),
      !pro ? null : hasPow ? _item('${series.power[i]!.round()}', green, pal, tr('Вт', 'W'), null, false, !power) : null,
    ];
    final flag = SizedBox(
      width: 30,
      child: lap == null
          ? null
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onLapFlags,
              child: Still((lapFlags, lap.index, pal),
                  () => Center(child: Opacity(opacity: lapFlags ? 1 : 0.55, child: LapFlag(lap.index, size: 22)))),
            ),
    );
    if (land) {
      // landscape: one row; every value has its own slot, as wide as its widest reading,
      // so nothing shifts when the number of digits changes; no reading: a dash
      Widget slot(String tmpl, Color c, String? unit, Widget? value) => Stack(children: [
            Still((tmpl, c, unit, pal), () => Opacity(opacity: 0, child: _item(tmpl, c, pal, unit))),
            value ?? _item('–', pal.muted, pal),
          ]);
      final slots = <Widget>[
        _tap(onPace, speedMode ? tr('Скорость', 'Speed') : tr('Темп', 'Pace'),
            slot(speedMode ? '00,0' : '00:00', pal.pace, paceUnit(), paceNow.isFinite && paceNow > 0 ? bottom[0] : null)),
        slot('0:00:00', pal.text, null, top[0]),
        slot('00,00', pal.text, tr('км', 'km'), top[1]),
        _tap(onHr, tr('Пульс', 'Heart rate'), slot('000', pal.hr, tr('уд', 'bpm'), hrNow.isNaN ? null : bottom[1])),
        if (pro && series.hasCadence)
          _tap(onCadence, tr('Каденс', 'Cadence'), slot('000', pal.cad, cadUnit(), cad.isNaN ? null : bottom[2])),
        if (pro) _tap(onEle, tr('Высота', 'Elevation'), slot('000', pal.eleText, tr('м', 'm'), top[2])),
        if (pro && series.hasEffAny)
          _tap(onEff, tr('Линия эффективности', 'Efficiency line'),
              slot('0,00', amber, tr('м/уд', 'm/beat'), hasEff ? top[3] : null)),
        if (pro && series.hasPower)
          _tap(onPower, tr('Мощность', 'Power'), slot('000', green, tr('Вт', 'W'), hasPow ? bottom[3] : null)),
      ];
      return Container(
        height: rowH,
        color: pal.panel,
        child: Row(children: [
          flag,
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: slots),
            ),
          ),
        ]),
      );
    }
    // every column is as wide as its widest reading in this workout (hidden samples),
    // so columns never shift; the free space is shared equally between them; no shrinking
    final eleMax = _eleMax[series] ??= () {
      var hi = 0.0;
      for (final e in series.ele) {
        if (!e.isNaN && e.abs() > hi) hi = e.abs();
      }
      return hi;
    }();
    String digits(double v) => '0' * math.max(1, v.round().toString().length);
    Widget slot(String tmpl, Color c, String? unit, Widget? value) => Stack(children: [
          Still((tmpl, c, unit, pal), () => Opacity(opacity: 0, child: _item(tmpl, c, pal, unit))),
          if (value != null) value,
        ]);
    Widget column(Widget up, Widget down, {Widget? onUp, Widget? onDown}) {
      final figures = Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [up, down],
      );
      if (onUp == null && onDown == null) return figures;
      // the whole upper and lower half answer to a finger, not the figures alone
      return Stack(children: [
        figures,
        Positioned.fill(
            child: Column(children: [
          Expanded(child: onUp ?? const SizedBox.expand()),
          Expanded(child: onDown ?? const SizedBox.expand()),
        ])),
      ]);
    }

    const whole = SizedBox.expand();
    final cols = <Widget>[
      column(slot(fmtHms(series.tMax - series.tMin).replaceAll(RegExp(r'\d'), '0'), pal.text, null, top[0]),
          slot(speedMode ? '00,0' : '00:00', pal.pace, paceUnit(), bottom[0]),
          onDown: _tap(onPace, speedMode ? tr('Скорость', 'Speed') : tr('Темп', 'Pace'), whole)),
      column(slot(fmtKm(series.dist.isEmpty ? 0 : series.dist.last).replaceAll(RegExp(r'\d'), '0'), pal.text, tr('км', 'km'), top[1]),
          slot('000', pal.hr, tr('уд', 'bpm'), bottom[1]),
          onDown: _tap(onHr, tr('Пульс', 'Heart rate'), whole)),
      if (pro)
        column(slot(digits(eleMax), pal.eleText, tr('м', 'm'), top[2]),
            series.hasCadence ? slot('000', pal.cad, cadUnit(), bottom[2]) : const SizedBox(),
            onUp: _tap(onEle, tr('Высота', 'Elevation'), whole),
            onDown: series.hasCadence ? _tap(onCadence, tr('Каденс', 'Cadence'), whole) : null),
      if (pro && (series.hasEffAny || series.hasPower))
        column(series.hasEffAny ? slot('0,00', amber, tr('м/уд', 'm/beat'), top[3]) : const SizedBox(),
            series.hasPower ? slot('000', green, tr('Вт', 'W'), bottom[3]) : const SizedBox(),
            onUp: series.hasEffAny ? _tap(onEff, tr('Линия эффективности', 'Efficiency line'), whole) : null,
            onDown: series.hasPower ? _tap(onPower, tr('Мощность', 'Power'), whole) : null),
    ];
    return Container(
      height: rowH,
      color: pal.panel,
      child: LayoutBuilder(
        builder: (_, box) => Row(
          children: [
            // tap: lap flags on the map on / off (faded while off)
            flag,
            // the figures keep to the left 87% of the panel; the rest on the right is reserved
            SizedBox(
              width: math.max(0.0, box.maxWidth * 0.87 - 30),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: cols),
            ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}

/// Same layout with every digit as 0: the outline follows the value and only grows with a new digit.
String _zeros(String v) => v.replaceAll(RegExp(r'\d'), '0');

/// A tappable figure: the dashed outline says it can be edited.
Widget _editable(VoidCallback onTap, Palette pal, Widget child, {Color? active}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: CustomPaint(
          painter: _DashedBox(active ?? pal.muted, bold: active != null),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 1), child: child),
        ),
      ),
    );

class _DashedBox extends CustomPainter {
  final Color color;
  final bool bold;
  _DashedBox(this.color, {this.bold = false});
  @override
  void paint(Canvas c, Size size) {
    final p = Paint()
      ..color = bold ? color : color.withOpacity(0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = bold ? 1.6 : 1;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)));
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 6) {
        c.drawPath(m.extractPath(d, math.min(d + 3, m.length)), p);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBox o) => o.color != color || o.bold != bold;
}

class _LenResult {
  final bool dist;
  final double value; // seconds or metres
  const _LenResult(this.dist, this.value);
}

/// Wheel picker for the selection length: minutes : seconds, or km , metres.
class _LengthPicker extends StatefulWidget {
  final Palette pal;
  final bool startDist;
  final double sec, meters, maxSec, maxM;
  const _LengthPicker(
      {required this.pal,
      required this.startDist,
      required this.sec,
      required this.meters,
      required this.maxSec,
      required this.maxM});
  @override
  State<_LengthPicker> createState() => _LengthPickerState();
}

class _LengthPickerState extends State<_LengthPicker> {
  static const _step = 50; // metres per wheel notch
  late bool _dist = widget.startDist;
  late FixedExtentScrollController _a, _b;
  int _ia = 0, _ib = 0;
  late final double _pace = widget.meters > 20 ? widget.sec / widget.meters : 0.35; // s per metre

  int get _maxA => _dist ? (widget.maxM / 1000).floor() : math.min(999, (widget.maxSec / 60).floor());
  int get _countB => _dist ? 1000 ~/ _step : 60;

  @override
  void initState() {
    super.initState();
    _setFrom(_dist, _dist ? widget.meters : widget.sec);
  }

  void _setFrom(bool dist, double value) {
    _dist = dist;
    if (dist) {
      var k = (value / 1000).floor();
      var n = ((value - k * 1000) / _step).round();
      if (n >= _countB) {
        k++;
        n = 0;
      }
      _ia = k.clamp(0, _maxA).toInt();
      _ib = n;
    } else {
      final v = value.round();
      _ia = (v ~/ 60).clamp(0, _maxA).toInt();
      _ib = v % 60;
    }
    _a = FixedExtentScrollController(initialItem: _ia);
    _b = FixedExtentScrollController(initialItem: _ib);
  }

  double get _value => _dist ? _ia * 1000.0 + _ib * _step : _ia * 60.0 + _ib;

  void _switch(bool dist) {
    if (dist == _dist) return;
    final other = _dist ? _value * _pace : _value / _pace; // via the pace of the stretch
    _a.dispose();
    _b.dispose();
    setState(() => _setFrom(dist, other));
  }

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  Widget _wheel(FixedExtentScrollController c, int n, String Function(int) label, ValueChanged<int> on) {
    final pal = widget.pal;
    return SizedBox(
      width: 84,
      height: 132,
      child: ListWheelScrollView.useDelegate(
        controller: c,
        itemExtent: 44,
        diameterRatio: 3,
        perspective: 0.002,
        physics: const FixedExtentScrollPhysics(),
        onSelectedItemChanged: (i) => setState(() => on(i)),
        childDelegate: ListWheelChildBuilderDelegate(
          childCount: n,
          builder: (_, i) => Center(
            child: Text(label(i),
                style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w400,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: pal.text.withOpacity(0.9))),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final other = _dist ? _value * _pace : _value / _pace;
    final hint = _dist
        ? '≈ ${fmtHms(other)} ${tr('по темпу участка', 'at the stretch pace')}'
        : '≈ ${fmtKm(other)} ${tr('км по темпу участка', 'km at the stretch pace')}';
    Widget tab(String t, bool d) => Expanded(child: VolButton(t, () => _switch(d), on: _dist == d, height: 40));
    return Dialog(
      backgroundColor: pal.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Длина участка', 'Stretch length'),
              style: TextStyle(color: pal.text, fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          Row(children: [
            tab(tr('Время', 'Time'), false),
            const SizedBox(width: 8),
            tab(tr('Расстояние', 'Distance'), true),
          ]),
          const SizedBox(height: 6),
          Text(_dist ? tr('километры , метры', 'kilometres , metres') : tr('минуты : секунды', 'minutes : seconds'),
              style: TextStyle(color: pal.muted, fontSize: 12)),
          Stack(alignment: Alignment.center, children: [
            Container(
              height: 44,
              width: 210,
              decoration: BoxDecoration(
                border: Border.symmetric(
                    horizontal: BorderSide(color: pal.muted.withOpacity(0.5), width: 1.5)),
              ),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [
              _wheel(_a, _maxA + 1, (i) => '$i', (i) => _ia = i),
              Text(_dist ? ',' : ':', style: TextStyle(color: pal.muted, fontSize: 24)),
              _wheel(_b, _countB, (i) => _dist ? (i * _step).toString().padLeft(3, '0') : i.toString().padLeft(2, '0'),
                  (i) => _ib = i),
            ]),
          ]),
          Text(hint, style: TextStyle(color: pal.muted, fontSize: 13)),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Отмена', 'Cancel'))),
            TextButton(
                onPressed: () => Navigator.pop(context, _LenResult(_dist, _value)),
                child: Text(tr('Применить', 'Apply'))),
          ]),
        ]),
      ),
    );
  }
}

/// Shows a fast-changing value no more often than [rate] times per real second
/// at any speed (playback x3..x60 or a quick drag); slow changes pass through
/// at once. When the value stops, it catches up after a moment.
class _Lag {
  final double rate; // updates per real second
  _Lag(this.rate);
  double? shown;
  double? _latest, _lastT;
  DateTime? _lastAt;
  double _vel = 0; // data seconds per real second
  Timer? _timer;

  void reset() {
    shown = _latest = _lastT = null;
    _lastAt = null;
    _vel = 0;
    _timer?.cancel();
  }

  void dispose() => _timer?.cancel();

  /// [t]: the live value (data seconds). [speed]: known playback speed, or 0.
  /// [refresh] is called once to show the final value after the motion stops.
  double? feed(double? t, double speed, VoidCallback refresh) {
    if (t == null) {
      reset();
      return null;
    }
    _latest = t;
    final now = DateTime.now();
    final at = _lastAt;
    if (at == null || _lastT == null) {
      _lastT = t;
      _lastAt = now;
    } else {
      final dt = now.difference(at).inMicroseconds / 1e6;
      if (dt > 0.5) {
        _vel = 0; // a new gesture
        _lastT = t;
        _lastAt = now;
      } else if (dt > 0.012) {
        _vel = _vel * 0.7 + ((t - _lastT!).abs() / dt) * 0.3;
        _lastT = t;
        _lastAt = now;
      }
    }
    // at most [rate] updates per real second; never finer than one data second
    final step = math.max(1.0, (speed > 0 ? speed : _vel) / rate);
    if (shown == null || (t - shown!).abs() >= step) {
      shown = t;
    } else if (t != shown) {
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 400), () {
        shown = _latest;
        _vel = 0;
        refresh();
      });
    }
    return shown;
  }
}

/// Figures of the long-press selection.
class _SelectionBar extends StatelessWidget {
  final LapStats stats;
  final Palette pal;
  final bool slide;
  final VoidCallback onSlide;
  final bool byDistance;
  final VoidCallback onEditTime, onEditDist;
  final VoidCallback onGo; // a tap beside the two figures that are edited
  const _SelectionBar(
      {required this.stats,
      required this.onGo,
      required this.onEditTime,
      required this.onEditDist,
      required this.pal,
      required this.slide,
      required this.onSlide,
      required this.byDistance});

  @override
  Widget build(BuildContext context) {
    final l = stats;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onGo,
      child: Container(
      height: 32,
      color: Color.alphaBlend(pal.selection.withOpacity(0.35), pal.bg), // opaque: it sits on the gap colour
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                const SizedBox(width: 5),
                _editable(onEditTime, pal,
                    _item(fmtHms(l.timeSec), byDistance ? pal.text : pal.timeAxis, pal, null, _zeros(fmtHms(l.timeSec)), true),
                    active: byDistance ? null : pal.timeAxis),
                _editable(onEditDist, pal,
                    _item(fmtKm(l.distanceM), byDistance ? pal.distAxis : pal.text, pal, tr('км', 'km'), _zeros(fmtKm(l.distanceM)), true),
                    active: byDistance ? pal.distAxis : null),
                _item(l.pace == null ? '–' : fmtPace(l.pace!), pal.pace, pal, paceUnit(), '0:00'),
                _item(l.avgHr?.round().toString() ?? '–', pal.hr, pal, tr('ср', 'avg'), '000'),
                _item(l.maxHr?.round().toString() ?? '–', pal.hr, pal, tr('макс', 'max'), '000'),
                if (l.avgCad != null) _item('${l.avgCad!.round()}', pal.cad, pal, cadUnit(), '000'),
                _item('↑${l.ascentM?.round() ?? 0} ↓${l.descentM?.round() ?? 0}', pal.eleText, pal,
                    tr('м', 'm'), '↑000 ↓000'),
              ]),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

/// Icon colours shared by the header and the panels.
class _Ic {
  static const sky = Color(0xFF29B6F6);
  static const green = Color(0xFF43A047);
  static const amber = Color(0xFFFFA000);
  static const violet = Color(0xFF8E24AA);
  static const teal = Color(0xFF00897B);
  static const indigo = Color(0xFF5C6BC0);
  static const coral = Color(0xFFF4511E);
}

/// A block of the main screen on a raised plate. [clip]: the corners cut what fills it.
Widget _frame(Palette pal, Widget child, {bool clip = false}) => clip
    // the map: it hides the plate
    ? Stack(fit: StackFit.passthrough, children: [
        Padding(padding: const EdgeInsets.all(1), child: ClipRect(child: child)),
        Positioned.fill(
            child: IgnorePointer(
                child: RepaintBoundary(child: CustomPaint(painter: PanelEdge(VolDeco.panel(pal.dark), pal.gap))))),
      ])
    : DecoratedBox(
        decoration: VolDeco.panel(pal.dark),
        child: Padding(padding: const EdgeInsets.all(1), child: child),
      );

class _Controls extends StatelessWidget {
  final WorkoutData data;
  final ProcessedSeries series;
  final Set<int> excluded;
  final Palette pal;
  final VoidCallback? onShare; // a picture of the chart and the map
  final VoidCallback? onLoops; // null: fewer than two loops
  final bool loopsOn;
  final VoidCallback onReset, onFitAll;
  final ValueNotifier<ViewRange> viewport;
  final VoidCallback? onMap;
  final bool mapOpen;
  final VoidCallback? onFull;
  final bool byDistance;
  final VoidCallback? onAxis;
  final bool lock;
  final VoidCallback? onLock;
  final bool playing;
  final int speed;
  final VoidCallback? onPlay;
  final VoidCallback? onSpeed;

  const _Controls({
    required this.data,
    required this.series,
    required this.excluded,
    required this.pal,
    this.onShare,
    this.onLoops,
    this.loopsOn = false,
    required this.viewport,
    required this.onReset,
    required this.onFitAll,
    this.onMap,
    this.mapOpen = false,
    this.onFull,
    this.byDistance = false,
    this.onAxis,
    this.lock = false,
    this.onLock,
    this.playing = false,
    this.speed = 3,
    this.onPlay,
    this.onSpeed,
  });

  @override
  Widget build(BuildContext context) {
    Widget b(IconData i, String tip, VoidCallback? f, Color c, {bool on = false}) => IconButton(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
            icon: VolKey(on: on, child: Icon(i, size: 20, color: f == null ? pal.muted : (on ? VolDeco.onInk(pal.dark) : c))),
          onPressed: f,
        );
    return Material(
      elevation: 0,
      color: pal.panel,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 44,
          // the first button keeps its place (as with even spacing before the zoom button
          // was set apart); the zoom button (or full screen, the last one) stands as far from
          // the right edge as the first button from the left; the rest share the space evenly
          child: LayoutBuilder(builder: (_, box) {
            final left = <Widget>[
                b(Icons.stacked_line_chart, tr('Круги друг на друге', 'Loops over one another'), onLoops, _Ic.amber,
                    on: loopsOn),
                b(Icons.share_outlined, tr('Поделиться', 'Share'), onShare, _Ic.violet),
                // play / pause and the speed (tap the ×N to change it)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: playing ? tr('Пауза', 'Pause') : tr('Воспроизвести', 'Play'),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    icon: VolKey(w: 36, child: Icon(playing ? Icons.pause : Icons.play_arrow, size: 26, color: _Ic.coral)),
                    onPressed: onPlay,
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onSpeed,
                    child: SizedBox(
                      // fixed width, so the buttons do not shift when the speed changes
                      width: 40,
                      height: 40,
                      child: Center(
                        child: Text('×$speed',
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _Ic.coral)),
                      ),
                    ),
                  ),
                ]),
                b(Icons.map_outlined, tr('Карта', 'Map'), onMap, _Ic.green, on: mapOpen),
                IconButton(
                  tooltip: tr('Бегун по центру', 'Runner in the middle'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
            icon: VolKey(on: lock, child: Icon(lock ? Icons.my_location : Icons.location_searching, size: 20, color: lock ? VolDeco.onInk(pal.dark) : pal.muted)),
                  onPressed: onLock,
                ),
            ];
            final right = <Widget>[
            // made anew only when the whole workout comes into view or leaves it, not at every move
            _WhenWhole(
                  viewport: viewport,
                  series: series,
                  builder: (all) => b(
                      all ? Icons.zoom_in_map : Icons.zoom_out_map,
                      all ? tr('Обычный масштаб', 'Normal scale') : tr('Вся тренировка', 'Whole workout'),
                      loopsOn ? null : (all ? onReset : onFitAll),
                      _Ic.teal),
                ),
              if (onFull != null)
                b(Icons.fullscreen, tr('График на весь экран', 'Chart full screen'), onFull, _Ic.indigo),
            ];
            // widths: icon buttons 40, play 36 + speed 40
            final leftW = 40.0 * (left.length - 1) + 76;
            final rightW = 40.0 * right.length;
            final edge = math.max(0.0, (box.maxWidth - rightW - leftW) / (left.length + 1));
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: edge),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [...left, ...right]),
            );
          }),
        ),
      ),
    );
  }
}

/// Tells whether the whole workout is in view.
class _WhenWhole extends StatefulWidget {
  final ValueNotifier<ViewRange> viewport;
  final ProcessedSeries series;
  final Widget Function(bool all) builder;
  const _WhenWhole({required this.viewport, required this.series, required this.builder});
  @override
  State<_WhenWhole> createState() => _WhenWholeState();
}

class _WhenWholeState extends State<_WhenWhole> {
  late bool _all = _now();

  bool _now() {
    final s = widget.series, vr = widget.viewport.value;
    return vr.d0 != null && vr.d1 != null
        ? vr.d1! - vr.d0! >= (s.dMax - s.dMin) * 0.98
        : vr.t0 <= s.tMin + 1 && vr.t1 >= s.tMax - 1;
  }

  void _look() {
    final v = _now();
    if (v != _all) setState(() => _all = v);
  }

  @override
  void initState() {
    super.initState();
    widget.viewport.addListener(_look);
  }

  @override
  void didUpdateWidget(_WhenWhole old) {
    super.didUpdateWidget(old);
    if (old.viewport != widget.viewport) {
      old.viewport.removeListener(_look);
      widget.viewport.addListener(_look);
    }
    _all = _now();
  }

  @override
  void dispose() {
    widget.viewport.removeListener(_look);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_all);
}

class _RecentList extends StatelessWidget {
  final List<RecentItem> items;
  final Palette pal;
  final ValueChanged<RecentItem> onOpen;
  const _RecentList({required this.items, required this.pal, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(tr('Пока пусто', 'Nothing yet'), style: TextStyle(color: pal.muted)),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      itemCount: items.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: pal.muted.withOpacity(0.25)),
      itemBuilder: (_, k) {
        final r = items[k];
        return ListTile(
          leading: Icon(Icons.directions_run, color: pal.pace),
          title: Text(_ViewerScreenState._recentTitle(r),
              style: TextStyle(fontWeight: FontWeight.w700, color: pal.title, fontSize: 15)),
          subtitle: Text(_ViewerScreenState._recentInfo(r), style: TextStyle(color: pal.muted)),
          onTap: () => onOpen(r),
        );
      },
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onOpen;
  final String? error;
  final List<RecentItem> recent;
  final Palette pal;
  final ValueChanged<RecentItem> onRecent;
  final List<FolderFile> folder;
  final String? folderName;
  final ValueChanged<FolderFile> onFolderFile;
  final VoidCallback onImport;
  final VoidCallback onFolder;
  final VoidCallback onSample;
  const _Empty({
    required this.onOpen,
    required this.onSample,
    required this.onImport,
    required this.onFolder,
    required this.recent,
    required this.pal,
    required this.onRecent,
    required this.folder,
    required this.onFolderFile,
    this.folderName,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    // workouts of one's own: no introduction, the list comes up higher
    final own = recent.isNotEmpty || folder.isNotEmpty;
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (own)
          const SizedBox(height: 12)
        else ...[
          const SizedBox(height: 24),
          Icon(Icons.timeline, size: 56, color: pal.muted),
          const SizedBox(height: 10),
          Text(
            tr(
                'Открой файл с часов: FIT, GPX, TCX, CSV или ZIP.\n'
                    'Или через «Поделиться» → Runkee.',
                'Open a file from your watch: FIT, GPX, TCX, CSV or ZIP.\n'
                    'Or use Share → Runkee.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: pal.text),
          ),
          const SizedBox(height: 16),
        ],
        if (error != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(error!, style: const TextStyle(color: Colors.redAccent), textAlign: TextAlign.center),
          ),
          const SizedBox(height: 10),
        ],
        FilledButton.icon(
          onPressed: onOpen,
          icon: const Icon(Icons.folder_open),
          label: Text(tr('Открыть файл', 'Open file')),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: onImport,
          icon: const Icon(Icons.archive_outlined),
          label: Text(tr('Загрузить архив', 'Import archive')),
        ),
        if (!own) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 3, 16, 8),
            child: Text(
              tr('Вся история из Garmin или Strava\nодним файлом. Подскажем, где скачать.',
                  'Your whole history from Garmin or Strava\nin one file. We show where to get it.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: pal.muted, fontSize: 12.5),
            ),
          ),
          OutlinedButton.icon(
            onPressed: onSample,
            icon: const Icon(Icons.play_circle_outline),
            label: Text(tr('Пример тренировки', 'Sample workout')),
          ),
        ],
        const SizedBox(height: 8),
        ListTile(
          leading: Icon(Icons.folder_outlined, color: pal.muted),
          title: Text(
              // a workouts folder chosen on its own, without the Runkee folder
              FolderStore.rootName == null && folderName != null
                  ? tr('Папка для тренировок', 'Workouts folder')
                  : tr('Папка Runkee', 'Runkee folder'),
              style: TextStyle(fontWeight: FontWeight.w700, color: pal.title, fontSize: 15)),
          subtitle: Text(FolderStore.rootName ?? folderName ?? tr('Не выбрана', 'Not selected'),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted)),
          trailing: Icon(Icons.chevron_right, size: 20, color: pal.muted),
          onTap: onFolder,
        ),
        if (recent.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(tr('Последние', 'Recent'),
                  style: TextStyle(fontWeight: FontWeight.w800, color: pal.title, fontSize: 15)),
            ),
          ),
      ],
    );
    return ListView(
      children: [
        head,
        for (final r in recent)
          ListTile(
            leading: Icon(Icons.directions_run, color: pal.pace),
            title: Text(_ViewerScreenState._recentTitle(r),
                style: TextStyle(fontWeight: FontWeight.w700, color: pal.title, fontSize: 15)),
            subtitle: Text(_ViewerScreenState._recentInfo(r), style: TextStyle(color: pal.muted)),
            onTap: () => onRecent(r),
          ),
        if (folderName != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('${tr('Папка', 'Folder')}: $folderName',
                style: TextStyle(fontWeight: FontWeight.w800, color: pal.title, fontSize: 15)),
          ),
          for (final f in folder.take(30)) _folderTile(f, pal, () => onFolderFile(f)),
        ],
      ],
    );
  }
}

Widget _folderTile(FolderFile f, Palette pal, VoidCallback onTap) {
  String two(int v) => v.toString().padLeft(2, '0');
  final m = f.modified;
  return ListTile(
    dense: true,
    leading: Icon(Icons.insert_drive_file_outlined, color: pal.muted),
    title: Text(f.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: pal.text, fontWeight: FontWeight.w600)),
    subtitle: Text(
        '${two(m.day)}.${two(m.month)}.${m.year} ${two(m.hour)}:${two(m.minute)} · '
        '${(f.size / 1024).toStringAsFixed(0)} KB',
        style: TextStyle(color: pal.muted)),
    onTap: onTap,
  );
}

class _FolderList extends StatefulWidget {
  final Palette pal;
  final List<FolderFile> files, guests; // Tracks and Guests
  final bool showGuests;
  final void Function(FolderFile f, bool own) onOpen;
  final VoidCallback onPick;
  const _FolderList(
      {required this.pal,
      required this.files,
      required this.guests,
      required this.showGuests,
      required this.onOpen,
      required this.onPick});

  @override
  State<_FolderList> createState() => _FolderListState();
}

class _FolderListState extends State<_FolderList> {
  late bool _guests = widget.showGuests && widget.guests.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    if (FolderStore.uri == null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              tr('Папка для тренировок не выбрана.', 'No workouts folder chosen.'),
              style: TextStyle(color: pal.text)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: widget.onPick,
            icon: const Icon(Icons.settings_outlined),
            label: Text(tr('Настройки', 'Settings')),
          ),
        ]),
      );
    }
    // free: the most recent ones only (newest first already) -- full history is Premium
    const freeCap = 25;
    final pro = Premium.pro.value;
    final files = _guests ? widget.guests : widget.files;
    final shown = pro ? files : files.take(freeCap).toList();
    final hidden = files.length - shown.length;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
            '${tr('Папка', 'Folder')}: ${_guests ? '${FolderStore.rootName ?? FolderStore.name}/${FolderStore.guestsDir}' : FolderStore.name}',
            style: TextStyle(fontWeight: FontWeight.w800, color: pal.title, fontSize: 15)),
      ),
      if (widget.guests.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(children: [
            for (final g in [false, true])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: VolButton.chip(
                    '${g ? tr('Чужие', 'Not mine') : tr('Мои', 'Mine')}: '
                    '${(g ? widget.guests : widget.files).length}',
                    () => setState(() => _guests = g),
                    on: _guests == g),
              ),
          ]),
        ),
      if (files.isEmpty)
        Padding(
          padding: const EdgeInsets.all(24),
          child: Text(tr('Папка пуста', 'Folder is empty'), style: TextStyle(color: pal.muted)),
        )
      else
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final f in shown) _folderTile(f, pal, () => widget.onOpen(f, !_guests)),
              if (hidden > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: InkWell(
                    onTap: () => needPro(context),
                    child: Text(
                        '${tr('Ещё', 'More')}: $hidden — ${tr('доступны в Premium', 'available in Premium')}',
                        style: TextStyle(color: pal.muted, decoration: TextDecoration.underline)),
                  ),
                ),
            ],
          ),
        ),
    ]);
  }
}

/// One 30 x 30 button for the axis under the chart: the upper-left half (clock) is the time
/// axis, the lower-right half (ruler) is the distance axis; the half in use is filled with
/// the axis colour.
class _AxisSwitch extends StatelessWidget {
  final bool byDistance;
  final Palette pal;
  const _AxisSwitch({required this.byDistance, required this.pal});

  @override
  Widget build(BuildContext context) {
    final onInk = pal.dark ? const Color(0xFF1C1C1C) : Colors.white;
    final offInk = pal.text.withOpacity(0.42);
    return SizedBox(
      width: 26,
      height: 26,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: CustomPaint(
          painter: _AxisSwitchPainter(byDistance, pal.timeAxis, pal.distAxis, pal.text.withOpacity(0.28)),
          child: Stack(children: [
            Positioned(
                left: 2,
                top: 2,
                child: Icon(Icons.schedule, size: 12, color: byDistance ? offInk : onInk)),
            Positioned(
                right: 2,
                bottom: 2,
                child: Icon(Icons.straighten, size: 12, color: byDistance ? onInk : offInk)),
          ]),
        ),
      ),
    );
  }
}

class _AxisSwitchPainter extends CustomPainter {
  final bool byDistance;
  final Color time, dist, line;
  const _AxisSwitchPainter(this.byDistance, this.time, this.dist, this.line);

  @override
  void paint(Canvas c, Size sz) {
    final w = sz.width, h = sz.height;
    final upper = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(0, h)
      ..close();
    final lower = Path()
      ..moveTo(w, 0)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    c.drawPath(byDistance ? lower : upper, Paint()..color = byDistance ? dist : time);
    final p = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    c.drawLine(Offset(w, 0), Offset(0, h), p);
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & sz, const Radius.circular(6)), p);
  }

  @override
  bool shouldRepaint(covariant _AxisSwitchPainter old) =>
      old.byDistance != byDistance || old.time != time || old.dist != dist || old.line != line;
}
