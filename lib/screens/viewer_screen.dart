import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/hr_zones.dart';
import '../models/workout_point.dart';
import '../services/series_processor.dart';
import '../services/settings_store.dart';
import '../services/workout_loader.dart';
import '../widgets/laps_table.dart';
import '../widgets/track_map.dart';
import '../widgets/workout_chart.dart';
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

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key});

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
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
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _viewport.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final z = await SettingsStore.loadZones();
    final sat = await SettingsStore.loadSatellite();
    if (!mounted) return;
    setState(() {
      _zones = z;
      _satellite = sat;
    });
  }

  Future<void> _openFile() async {
    setState(() => _error = null);
    final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: false);
    final path = res?.files.single.path;
    if (path == null) return;
    final ext = p.extension(path).toLowerCase();
    if (!mounted) return;
    if (ext == '.png' || ext == '.jpg' || ext == '.jpeg' || ext == '.webp') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ImageScreen(path: path)));
      return;
    }
    setState(() => _loading = true);
    try {
      final r = await _loadInIsolate(path);
      if (!mounted) return;
      setState(() {
        _data = r.data;
        _series = r.series;
        _cursorT = null;
        _selLap = null;
        _mapOpen = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _editZones() async {
    final r = await Navigator.push<HrZones>(
      context,
      MaterialPageRoute(builder: (_) => ZonesScreen(initial: _zones)),
    );
    if (r != null) setState(() => _zones = r);
  }

  void _onTapTime(double t) {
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

  void _showLaps() {
    final s = _series;
    if (s == null) return;
    final h = MediaQuery.of(context).size.height * 0.9;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      constraints: BoxConstraints(maxHeight: h, minHeight: h, maxWidth: double.infinity),
      builder: (_) => LapsTable(
        series: s,
        zones: _zones,
        selected: _selLap,
        onLap: (l) {
          Navigator.pop(context);
          _chartKey.currentState?.showRange(l.startSec, l.endSec);
          setState(() {
            _selLap = l.index;
            _cursorT = l.startSec;
            if (_data?.hasGps ?? false) _mapOpen = true;
          });
          // re-fit after the chart has published its new viewport
          WidgetsBinding.instance.addPostFrameCallback((_) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _fitToken++);
            });
          });
        },
      ),
    );
  }

  static const _wd = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
  static const _mon = [
    'янв', 'фев', 'мар', 'апр', 'май', 'июн',
    'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'
  ];

  String _title() {
    final d = _data;
    if (d == null) return 'Workout Viewer';
    final st = d.startTime?.toLocal();
    if (st == null) return d.sourceName;
    final en = d.points.last.timestamp?.toLocal() ?? st;
    String two(int v) => v.toString().padLeft(2, '0');
    String hm(DateTime x) => '${two(x.hour)}:${two(x.minute)}';
    return '${_wd[st.weekday - 1]} ${two(st.day)} ${_mon[st.month - 1]} ${st.year} '
        '${hm(st)}-${hm(en)}';
  }

  @override
  Widget build(BuildContext context) {
    final s = _series;
    return Scaffold(
      backgroundColor: const Color(0xFFE8E6E3),
      appBar: AppBar(
        toolbarHeight: 46,
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(_title(),
              style: const TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w800, color: Color(0xFF0D2A5C))),
        ),
        actions: [
          if (s != null)
            IconButton(
              tooltip: 'Круги',
              icon: const Icon(Icons.table_rows_outlined),
              onPressed: _showLaps,
            ),
          IconButton(
            tooltip: 'Зоны пульса',
            icon: const Icon(Icons.favorite, color: Color(0xFFE53935)),
            onPressed: _editZones,
          ),
          IconButton(
            tooltip: 'Открыть файл',
            icon: const Icon(Icons.folder_open),
            onPressed: _openFile,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : s == null
              ? _Empty(onOpen: _openFile, error: _error)
              : _body(context, s),
    );
  }

  Widget _body(BuildContext context, ProcessedSeries s) {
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
    );

    Widget main = chart;
    if (_mapOpen) {
      final map = ValueListenableBuilder<ViewRange>(
        valueListenable: _viewport,
        builder: (_, vr, __) => TrackMap(
          series: s,
          segT0: vr.t0,
          segT1: vr.t1,
          cursorT: _cursorT,
          fitToken: _fitToken,
          satellite: _satellite,
          title: 'Участок ${fmtHms(vr.t0.clamp(s.tMin, s.tMax).toDouble())}–'
              '${fmtHms(vr.t1.clamp(s.tMin, s.tMax).toDouble())}',
          onClose: () => setState(() => _mapOpen = false),
          onPickTime: _onPickTime,
          onToggleSatellite: () {
            setState(() => _satellite = !_satellite);
            SettingsStore.saveSatellite(_satellite);
          },
        ),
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

    return Column(
      children: [
        _Readout(series: s, t: _cursorT),
        Expanded(child: main),
        _Controls(
          data: _data!,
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
        ),
      ],
    );
  }
}

/// Values under the cursor.
class _Readout extends StatelessWidget {
  final ProcessedSeries series;
  final double? t;
  const _Readout({required this.series, this.t});

  @override
  Widget build(BuildContext context) {
    final tt = t;
    if (tt == null) {
      return Container(
        height: 30,
        color: Colors.white,
        alignment: Alignment.center,
        child: const Text(
          'Прокрутка — пальцем, зум — щипком, двойное нажатие — карта',
          style: TextStyle(fontSize: 11.5, color: Colors.black54),
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    final i = series.indexNearTime(tt);
    final lap = series.lapAt(tt);
    Widget item(String v, Color c, [String? unit]) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: Text.rich(TextSpan(children: [
            TextSpan(text: v, style: TextStyle(color: c, fontWeight: FontWeight.w800)),
            if (unit != null)
              TextSpan(text: ' $unit', style: const TextStyle(color: Colors.black45, fontSize: 10)),
          ])),
        );
    final hr = series.hr[i];
    final pace = series.paceMin[i];
    final cad = series.cad[i];
    return Container(
      height: 30,
      color: Colors.white,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (lap != null) item('К${lap.index}', Colors.black87),
            item(fmtHms(tt), Colors.black87),
            item((series.dist[i] / 1000).toStringAsFixed(2).replaceAll('.', ','), Colors.black87, 'км'),
            item(hr.isNaN ? '–' : '${hr.round()}', const Color(0xFFC62828), 'уд'),
            item(fmtPace(pace), const Color(0xFF1565C0), '/км'),
            if (!cad.isNaN) item('${cad.round()}', const Color(0xFF2E7D32), 'шаг'),
            item('${series.ele[i].round()}', const Color(0xFF8D6E4F), 'м'),
          ],
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  final WorkoutData data;
  final bool showCadence;
  final bool cadenceAvailable;
  final ValueChanged<bool> onCadence;
  final VoidCallback onZoomIn, onZoomOut, onReset, onFitAll;
  final VoidCallback? onMap;

  const _Controls({
    required this.data,
    required this.showCadence,
    required this.cadenceAvailable,
    required this.onCadence,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onReset,
    required this.onFitAll,
    this.onMap,
  });

  @override
  Widget build(BuildContext context) {
    final km = (data.totalDistanceM / 1000).toStringAsFixed(2).replaceAll('.', ',');
    final dur = fmtHms(data.durationSec);
    Widget b(IconData i, String tip, VoidCallback? f) => IconButton(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          icon: Icon(i, size: 22),
          onPressed: f,
        );
    return Material(
      elevation: 4,
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: Text('$km км · $dur',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    overflow: TextOverflow.ellipsis),
              ),
              b(Icons.zoom_out, 'Отдалить', onZoomOut),
              b(Icons.filter_center_focus, 'Обычный масштаб (10 с = 20 px)', onReset),
              b(Icons.zoom_in, 'Приблизить', onZoomIn),
              b(Icons.fit_screen, 'Вся тренировка', onFitAll),
              if (cadenceAvailable)
                b(showCadence ? Icons.directions_run : Icons.directions_walk, 'Каденс',
                    () => onCadence(!showCadence)),
              b(Icons.map_outlined, 'Карта', onMap),
            ],
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onOpen;
  final String? error;
  const _Empty({required this.onOpen, this.error});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.timeline, size: 64, color: Colors.black38),
            const SizedBox(height: 12),
            const Text(
              'Открой FIT с часов (или GPX / CSV, можно в ZIP).\n'
              'Готовые PNG тоже открываются — с прокруткой и зумом.',
              textAlign: TextAlign.center,
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(error!,
                  style: const TextStyle(color: Colors.redAccent), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onOpen,
              icon: const Icon(Icons.folder_open),
              label: const Text('Открыть файл'),
            ),
          ],
        ),
      ),
    );
  }
}
