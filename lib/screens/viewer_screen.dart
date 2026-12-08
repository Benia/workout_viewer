import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/series_processor.dart';
import '../services/settings_store.dart';
import '../services/workout_loader.dart';
import '../widgets/laps_table.dart';
import '../widgets/track_map.dart';
import '../widgets/workout_chart.dart';
import 'garmin_screen.dart';
import 'image_screen.dart';
import 'zones_screen.dart';

class _Loaded {
  final WorkoutData data;
  final ProcessedSeries series;
  _Loaded(this.data, this.series);
}

Future<_Loaded> _loadInIsolate(String path) => Isolate.run(() async {
      final d = await WorkoutLoader.load(path);
      return _Loaded(d, SeriesProcessor.process(d));
    });

const _imageExts = ['.png', '.jpg', '.jpeg', '.webp'];

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key});

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  static const _channel = MethodChannel('runkee/open');

  final _chartKey = GlobalKey<WorkoutChartState>();
  final _viewport = ValueNotifier<ViewRange>(const ViewRange(0, 1));

  WorkoutData? _data;
  ProcessedSeries? _series;
  HrZones _zones = const HrZones();
  bool _showCadence = true;
  bool _satellite = true;
  bool _mapOpen = false;
  int _fitToken = 0;
  double? _cursorT;
  int? _selLap;
  ViewRange? _sel;
  Set<int> _excluded = {};
  List<RecentItem> _recent = [];
  String? _error;
  bool _loading = false;
  bool _leftOff = false;
  bool _rightOff = false;
  bool _full = false; // chart over the whole screen (landscape)
  bool _lock = false; // runner/cursor pinned to the middle of the chart

  Palette get _pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _viewport.addListener(_onViewport);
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
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _viewport.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final z = await SettingsStore.loadZones();
    final sat = await SettingsStore.loadSatellite();
    final rec = await SettingsStore.loadRecent();
    final (lo, ro) = await SettingsStore.loadScales();
    if (!mounted) return;
    setState(() {
      _leftOff = lo;
      _rightOff = ro;
      _zones = z;
      _satellite = sat;
      _recent = rec.where((r) => File(r.path).existsSync()).toList();
    });
  }

  // ---- opening files -------------------------------------------------------

  Future<void> _openFile() async {
    setState(() => _error = null);
    final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: false);
    final path = res?.files.single.path;
    if (path != null) _openPath(path);
  }

  Future<void> _openPath(String path, {bool remember = true, String? name}) async {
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
      var r = await _loadInIsolate(path);
      if (name != null && name.trim().isNotEmpty) {
        final d = r.data;
        r = _Loaded(
            WorkoutData(
              sourceName: d.sourceName,
              name: name.trim(),
              points: d.points,
              startTime: d.startTime,
              laps: d.laps,
            ),
            r.series);
      }
      final key = _keyOf(r.data);
      final saved = await SettingsStore.loadExcluded(key);
      if (!mounted) return;
      setState(() {
        _data = r.data;
        _series = r.series;
        _cursorT = null;
        _selLap = null;
        _sel = null;
        _mapOpen = false;
        _excluded = saved ?? _guessNonWorking(r.series);
        _loading = false;
      });
      if (remember) _remember(path, r.data, r.series);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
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
            info: '${d.name != null ? '${d.name} · ' : ''}${fmtKm(d.totalDistanceM)} km · ${fmtHms(d.durationSec)} · ${s.laps.length} L',
          ));
      while (list.length > 20) {
        final x = list.removeLast();
        try {
          await File(x.path).delete();
        } catch (_) {}
      }
      await SettingsStore.saveRecent(list);
      if (mounted) setState(() => _recent = list);
    } catch (_) {}
  }

  // ---- interactions --------------------------------------------------------

  Future<void> _editZones() async {
    final r = await Navigator.push<HrZones>(
      context,
      MaterialPageRoute(builder: (_) => ZonesScreen(initial: _zones)),
    );
    if (r != null) setState(() => _zones = r);
  }

  /// Pinned mode: the cursor follows the middle of the visible chart.
  void _onViewport() {
    final s = _series;
    if (!_lock || s == null) return;
    final vr = _viewport.value;
    final mid = s.fromD((s.toD(vr.t0) + s.toD(vr.t1)) / 2).clamp(s.tMin, s.tMax).toDouble();
    if (mid == _cursorT) return;
    setState(() {
      _cursorT = mid;
      _selLap = s.lapAt(mid)?.index;
    });
  }

  void _toggleLock() {
    setState(() => _lock = !_lock);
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

  void _onSelect(ViewRange? r, {bool refit = true}) {
    final wasNull = _sel == null;
    setState(() {
      _sel = r;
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

  void _toggleScale(bool left) {
    setState(() {
      if (left) {
        _leftOff = !_leftOff;
      } else {
        _rightOff = !_rightOff;
      }
    });
    SettingsStore.saveScales(_leftOff, _rightOff);
  }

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
    final next = Set<int>.from(_excluded);
    if (!next.remove(l.index)) next.add(l.index);
    setState(() => _excluded = next);
    await SettingsStore.saveExcluded(_keyOf(d), next);
  }

  void _showLaps() {
    final s = _series;
    if (s == null) return;
    final h = MediaQuery.of(context).size.height * 0.9;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: _pal.surface,
      constraints: BoxConstraints(maxHeight: h, minHeight: h, maxWidth: double.infinity),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => LapsTable(
          series: s,
          zones: _zones,
          pal: _pal,
          selected: _selLap,
          excluded: _excluded,
          onToggle: (l) async {
            await _toggleLap(l);
            setSheet(() {});
          },
          onShowRange: (a, b) {
            Navigator.pop(ctx);
            _chartKey.currentState?.showRange(a, b);
            setState(() {
              _sel = ViewRange(a, b);
              _cursorT = a;
              if (_data?.hasGps ?? false) _mapOpen = true;
              _fitToken++;
            });
          },
          onLap: (l) {
            Navigator.pop(ctx);
            _chartKey.currentState?.showRange(l.startSec, l.endSec);
            setState(() {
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
      ),
    );
  }

  void _showRecent() {
    showModalBottomSheet(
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

  static const _wdRu = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
  static const _wdEn = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _monRu = [
    'янв', 'фев', 'мар', 'апр', 'май', 'июн',
    'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'
  ];
  static const _wdDe = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];
  static const _monDe = [
    'Jan', 'Feb', 'Mär', 'Apr', 'Mai', 'Jun',
    'Jul', 'Aug', 'Sep', 'Okt', 'Nov', 'Dez'
  ];
  static const _monEn = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  static String _titleOf(WorkoutData d) {
    final st = (d.startTime ?? _firstTime(d))?.toLocal();
    if (st == null) return d.name ?? 'Runkee';
    final fin = d.points.last.timestamp?.toLocal() ?? st;
    String two(int v) => v.toString().padLeft(2, '0');
    String hm(DateTime x) => '${two(x.hour)}:${two(x.minute)}';
    final c = Lang.code.value;
    final wd = (c == 'en' ? _wdEn : (c == 'de' ? _wdDe : _wdRu))[st.weekday - 1];
    final mon = (c == 'en' ? _monEn : (c == 'de' ? _monDe : _monRu))[st.month - 1];
    return '$wd ${two(st.day)} $mon ${st.year} '
        '${hm(st)}-${hm(fin)}';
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

  Future<void> _openGarmin() async {
    final pick = await Navigator.push<GarminPick>(
        context, MaterialPageRoute(builder: (_) => const GarminScreen()));
    if (pick != null) _openPath(pick.path, name: pick.name);
  }

  void _setFull(bool v) {
    setState(() => _full = v);
    SystemChrome.setEnabledSystemUIMode(v ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  // ---- build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = _series;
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
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: full ? null : AppBar(
        toolbarHeight: _data == null ? 46 : 54,
        backgroundColor: pal.appBar,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 12,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(_data == null ? 'Runkee' : _titleOf(_data!),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: pal.title)),
            ),
            if (_data != null && s != null)
              // a long workout name is cut with "…" instead of shrinking the text
              Row(children: [
                if (_data!.name != null)
                  Flexible(
                    child: Text('${_data!.name!} · ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: pal.title.withOpacity(0.85))),
                  ),
                Text(_totals(_data!, s),
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600, color: pal.title.withOpacity(0.85))),
              ]),
          ],
        ),
        actions: [
          if (s != null)
            IconButton(
              tooltip: tr('Круги', 'Laps'),
              icon: Icon(Icons.analytics_rounded, color: pal.pace, size: 26),
              onPressed: _showLaps,
            ),
          IconButton(
            tooltip: tr('Открыть файл', 'Open file'),
            icon: Icon(Icons.folder_open, color: pal.title),
            onPressed: _openFile,
          ),
          PopupMenuButton<int>(
            icon: Icon(Icons.more_vert, color: pal.title),
            onSelected: (v) {
              if (v == 0) _editZones();
              if (v == 1) _showRecent();
              if (v == 2) SettingsStore.setDark(!dark);
              if (v == 3) _chooseLang();
              if (v == 4) _chooseOrientation();
              if (v == 5) _openGarmin();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 0,
                  child: ListTile(
                      leading: const Icon(Icons.favorite, color: Color(0xFFE53935)),
                      title: Text(tr('Зоны пульса', 'HR zones')))),
              const PopupMenuItem(
                  value: 5,
                  child: ListTile(
                      leading: Icon(Icons.cloud_download_outlined), title: Text('Garmin Connect'))),
              PopupMenuItem(
                  value: 1,
                  child: ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(tr('Последние', 'Recent')))),
              PopupMenuItem(
                  value: 2,
                  child: ListTile(
                      leading: Icon(dark ? Icons.light_mode : Icons.dark_mode),
                      title: Text(dark ? tr('Дневная тема', 'Light theme') : tr('Ночная тема', 'Night theme')))),
              PopupMenuItem(
                  value: 3,
                  child: ListTile(
                      leading: const Icon(Icons.translate),
                      title: Text('${tr('Язык', 'Language')}: ${Lang.names[Lang.code.value]}'))),
              PopupMenuItem(
                  value: 4,
                  child: ListTile(
                      leading: const Icon(Icons.screen_rotation),
                      title: Text(tr('Ориентация экрана', 'Screen orientation')))),
            ],
          ),
        ],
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
                )
              : _body(context, s, pal),
    );
  }

  Widget _body(BuildContext context, ProcessedSeries s, Palette pal) {
    final landscape = MediaQuery.of(context).orientation == Orientation.landscape;

    final chart = WorkoutChart(
      key: _chartKey,
      series: s,
      zones: _zones,
      showCadence: _showCadence && (_data?.hasCadence ?? false),
      cursorT: _cursorT,
      onTapTime: _onTapTime,
      onDoubleTapTime: _onDoubleTapTime,
      viewport: _viewport,
      palette: pal,
      selection: _sel,
      onSelect: _onSelect,
      excluded: _excluded,
      leftOff: _leftOff,
      rightOff: _rightOff,
      onToggleScale: _toggleScale,
    );

    Widget main = chart;
    if (_mapOpen) {
      final map = ValueListenableBuilder<ViewRange>(
        valueListenable: _viewport,
        builder: (_, vr, __) {
          final seg = _sel ?? vr;
          final a = seg.t0.clamp(s.tMin, s.tMax).toDouble();
          final b = seg.t1.clamp(s.tMin, s.tMax).toDouble();
          return TrackMap(
            series: s,
            segT0: a,
            segT1: b,
            cursorT: _cursorT,
            fitToken: _fitToken,
            satellite: _satellite,
            title: '${_sel != null ? tr('Выделено', 'Selected') : tr('Участок', 'Segment')} '
                '${fmtHms(a)}–${fmtHms(b)}',
            onClose: () => setState(() => _mapOpen = false),
            onPickTime: _onPickTime,
            onSelect: (r) => _onSelect(r, refit: false),
            onSelectEnd: _onMapSelectEnd,
            follow: true,
            dark: pal.dark,
            onToggleSatellite: () {
              setState(() => _satellite = !_satellite);
              SettingsStore.saveSatellite(_satellite);
            },
          );
        },
      );
      main = landscape
          ? Row(children: [
              Expanded(flex: 3, child: chart),
              const SizedBox(width: 2),
              Expanded(flex: 2, child: map),
            ])
          : Column(children: [
              Expanded(flex: 3, child: chart),
              const SizedBox(height: 2),
              Expanded(flex: 2, child: map),
            ]);
    }

    if (_full && landscape) {
      return Stack(children: [
        Positioned.fill(
          child: SafeArea(
            child: Column(children: [
              _Readout(series: s, t: _cursorT, pal: pal),
              if (_sel != null)
                _SelectionBar(
                  stats: s.rangeStats(_sel!.t0, _sel!.t1),
                  pal: pal,
                  onClose: () => _onSelect(null),
                ),
              Expanded(child: main),
            ]),
          ),
        ),
        Positioned(
          right: 6,
          top: 70, // below the data line and the overview strip
          child: Material(
            color: pal.surface.withOpacity(0.85),
            shape: const CircleBorder(),
            elevation: 2,
            child: IconButton(
              icon: Icon(Icons.fullscreen_exit, color: pal.text),
              onPressed: () => _setFull(false),
            ),
          ),
        ),
        Positioned(
          right: 6,
          top: 120,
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

    return Column(
      children: [
        _Readout(series: s, t: _cursorT, pal: pal),
        if (_sel != null)
          _SelectionBar(
            stats: s.rangeStats(_sel!.t0, _sel!.t1),
            pal: pal,
            onClose: () => _onSelect(null),
          ),
        Expanded(child: main),
        _Controls(
          data: _data!,
          series: s,
          excluded: _excluded,
          pal: pal,
          showCadence: _showCadence,
          cadenceAvailable: _data?.hasCadence ?? false,
          onCadence: (v) => setState(() => _showCadence = v),
          onZoomIn: () => _chartKey.currentState?.zoomBy(1.6),
          onZoomOut: () => _chartKey.currentState?.zoomBy(1 / 1.6),
          onReset: () => _chartKey.currentState?.resetZoom(),
          onFitAll: () => _chartKey.currentState?.fitAll(),
          onMap: (_data?.hasGps ?? false)
              ? () => setState(() {
                    _mapOpen = !_mapOpen;
                    _fitToken++;
                  })
              : null,
          onFull: landscape ? () => _setFull(true) : null,
          lock: _lock,
          onLock: _toggleLock,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------

Widget _item(String v, Color c, Palette pal, [String? unit]) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Text.rich(TextSpan(children: [
        TextSpan(text: v, style: TextStyle(color: c, fontWeight: FontWeight.w800)),
        if (unit != null)
          TextSpan(text: ' $unit', style: TextStyle(color: pal.muted, fontSize: 10)),
      ])),
    );

/// Values under the cursor.
class _Readout extends StatelessWidget {
  final ProcessedSeries series;
  final double? t;
  final Palette pal;
  const _Readout({required this.series, required this.pal, this.t});

  @override
  Widget build(BuildContext context) {
    final tt = t;
    if (tt == null) {
      return Container(
        height: 30,
        color: pal.surface,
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
    final hr = series.hr[i];
    final pace = series.paceMin[i];
    final cad = series.cad[i];
    return Container(
      height: 30,
      color: pal.surface,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (lap != null) _item('${tr('К', 'L')}${lap.index}', pal.text, pal),
            _item(fmtHms(tt), pal.text, pal),
            _item(fmtKm(series.dist[i]), pal.text, pal, tr('км', 'km')),
            _item(hr.isNaN ? '–' : '${hr.round()}', pal.hr, pal, tr('уд', 'bpm')),
            _item(fmtPace(pace), pal.pace, pal, tr('/км', '/km')),
            if (!cad.isNaN) _item('${cad.round()}', pal.cad, pal, tr('шаг', 'spm')),
            _item('${series.ele[i].round()}', pal.eleText, pal, tr('м', 'm')),
          ],
        ),
      ),
    );
  }
}

/// Figures of the long-press selection.
class _SelectionBar extends StatelessWidget {
  final LapStats stats;
  final Palette pal;
  final VoidCallback onClose;
  const _SelectionBar({required this.stats, required this.pal, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final l = stats;
    return Container(
      height: 32,
      color: pal.selection.withOpacity(0.35),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                const SizedBox(width: 4),
                Icon(Icons.straighten, size: 16, color: pal.pace),
                _item(fmtHms(l.timeSec), pal.text, pal),
                _item(fmtKm(l.distanceM), pal.text, pal, tr('км', 'km')),
                _item(l.pace == null ? '–' : fmtPace(l.pace!), pal.pace, pal, tr('/км', '/km')),
                _item(l.avgHr?.round().toString() ?? '–', pal.hr, pal, tr('ср', 'avg')),
                _item(l.maxHr?.round().toString() ?? '–', pal.hr, pal, tr('макс', 'max')),
                if (l.avgCad != null) _item('${l.avgCad!.round()}', pal.cad, pal, tr('шаг', 'spm')),
                _item('↑${l.ascentM?.round() ?? 0} ↓${l.descentM?.round() ?? 0}', pal.eleText, pal,
                    tr('м', 'm')),
              ]),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close, size: 20, color: pal.text),
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  final WorkoutData data;
  final ProcessedSeries series;
  final Set<int> excluded;
  final Palette pal;
  final bool showCadence;
  final bool cadenceAvailable;
  final ValueChanged<bool> onCadence;
  final VoidCallback onZoomIn, onZoomOut, onReset, onFitAll;
  final VoidCallback? onMap;
  final VoidCallback? onFull;
  final bool lock;
  final VoidCallback? onLock;

  const _Controls({
    required this.data,
    required this.series,
    required this.excluded,
    required this.pal,
    required this.showCadence,
    required this.cadenceAvailable,
    required this.onCadence,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onReset,
    required this.onFitAll,
    this.onMap,
    this.onFull,
    this.lock = false,
    this.onLock,
  });

  @override
  Widget build(BuildContext context) {
    Widget b(IconData i, String tip, VoidCallback? f) => IconButton(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          icon: Icon(i, size: 22, color: f == null ? pal.muted : pal.text),
          onPressed: f,
        );
    return Material(
      elevation: 4,
      color: pal.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 44,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              b(Icons.zoom_out, tr('Отдалить', 'Zoom out'), onZoomOut),
              b(Icons.filter_center_focus, tr('Обычный масштаб', 'Normal scale'), onReset),
              b(Icons.zoom_in, tr('Приблизить', 'Zoom in'), onZoomIn),
              b(Icons.fit_screen, tr('Вся тренировка', 'Whole workout'), onFitAll),
              if (cadenceAvailable)
                b(showCadence ? Icons.directions_run : Icons.directions_walk, tr('Каденс', 'Cadence'),
                    () => onCadence(!showCadence)),
              b(Icons.map_outlined, tr('Карта', 'Map'), onMap),
              IconButton(
                tooltip: tr('Бегун по центру', 'Runner in the middle'),
                visualDensity: VisualDensity.compact,
                icon: Icon(lock ? Icons.my_location : Icons.location_searching,
                    size: 22, color: lock ? pal.pace : pal.text),
                onPressed: onLock,
              ),
              if (onFull != null) b(Icons.fullscreen, tr('График на весь экран', 'Chart full screen'), onFull),
            ],
          ),
        ),
      ),
    );
  }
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
          title: Text(r.title,
              style: TextStyle(fontWeight: FontWeight.w700, color: pal.title, fontSize: 15)),
          subtitle: Text(r.info, style: TextStyle(color: pal.muted)),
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
  const _Empty({
    required this.onOpen,
    required this.recent,
    required this.pal,
    required this.onRecent,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 24),
        Icon(Icons.timeline, size: 56, color: pal.muted),
        const SizedBox(height: 10),
        Text(
          tr(
              'Открой FIT с часов (или GPX / CSV, можно в ZIP).\n'
                  'Можно и через «Поделиться» / «Открыть с помощью» → Runkee.\n'
                  'Готовые PNG тоже открываются.',
              'Open a FIT file from the watch (or GPX / CSV, ZIP is fine).\n'
                  'Or use Share / Open with → Runkee.\n'
                  'Ready-made PNG charts open too.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: pal.text),
        ),
        if (error != null) ...[
          const SizedBox(height: 10),
          Text(error!, style: const TextStyle(color: Colors.redAccent), textAlign: TextAlign.center),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: onOpen,
          icon: const Icon(Icons.folder_open),
          label: Text(tr('Открыть файл', 'Open file')),
        ),
        const SizedBox(height: 16),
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
            title: Text(r.title,
                style: TextStyle(fontWeight: FontWeight.w700, color: pal.title, fontSize: 15)),
            subtitle: Text(r.info, style: TextStyle(color: pal.muted)),
            onTap: () => onRecent(r),
          ),
      ],
    );
  }
}
