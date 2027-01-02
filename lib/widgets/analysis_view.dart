import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/faults.dart';
import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/folder_store.dart';
import '../services/segments.dart' show sameWay;
import '../services/series_processor.dart';
import '../services/workout_loader.dart';
import '../services/workout_naming.dart';
import '../services/workout_stats.dart';
import 'change_span.dart';
import 'segments_block.dart';
import 'workout_chart.dart' show fmtHms;
import 'zoom_pan.dart';
import 'vol.dart';

/// Figures of one workout for the comparison.
class AnItem {
  final int? start; // ms since epoch
  final int? sport;
  final double km;
  final double? drift; // %
  final List<double> zonePct; // share of the working time per HR zone, 0..1
  final double? eff; // metres per heart beat while running
  // for the card of a tapped workout
  final double? sec; // whole duration
  final double? hr, pace; // of the working laps: bpm, min/km
  final bool part; // some laps are left out of hr and pace
  final double? vo2, te, ate; // written by the watch
  final String? kind; // WorkoutNaming.kindCode
  final int v; // version of the figures: older ones are worked out again, quietly
  static const version = 2;
  const AnItem(
      {this.start,
      this.sport,
      this.km = 0,
      this.drift,
      this.zonePct = const [],
      this.eff,
      this.sec,
      this.hr,
      this.pace,
      this.part = false,
      this.vo2,
      this.te,
      this.ate,
      this.kind,
      this.v = version});

  Map<String, dynamic> toJson() => {
        if (start != null) 's': start,
        if (sport != null) 'sp': sport,
        'km': km,
        if (drift != null) 'dr': drift,
        'z': zonePct,
        if (eff != null) 'e': eff,
        if (sec != null) 't': sec,
        if (hr != null) 'h': hr,
        if (pace != null) 'p': pace,
        if (part) 'pt': 1,
        if (vo2 != null) 'vo': vo2,
        if (te != null) 'te': te,
        if (ate != null) 'at': ate,
        if (kind != null) 'k': kind,
        'v': v,
      };

  static AnItem fromJson(Map<String, dynamic> j) => AnItem(
        start: (j['s'] as num?)?.toInt(),
        sport: (j['sp'] as num?)?.toInt(),
        km: (j['km'] as num?)?.toDouble() ?? 0,
        drift: (j['dr'] as num?)?.toDouble(),
        zonePct: [for (final v in (j['z'] as List? ?? const [])) (v as num).toDouble()],
        eff: (j['e'] as num?)?.toDouble(),
        sec: (j['t'] as num?)?.toDouble(),
        hr: (j['h'] as num?)?.toDouble(),
        pace: (j['p'] as num?)?.toDouble(),
        part: j['pt'] == 1,
        vo2: (j['vo'] as num?)?.toDouble(),
        te: (j['te'] as num?)?.toDouble(),
        ate: (j['at'] as num?)?.toDouble(),
        kind: j['k'] as String?,
        v: (j['v'] as num?)?.toInt() ?? 1,
      );
}

/// The figures of all the workouts, by uri|modified, as they are kept.
const kAnalysisCache = 'an_cache';

/// Parses one file and works out its figures. Top-level: runs in an isolate.
Future<AnItem> _analyse(String path, HrZones zones, Map<String, List<int>> excl) =>
    Isolate.run(() async => analyseWorkout(await WorkoutLoader.load(path), zones, excl));

AnItem analyseWorkout(WorkoutData d, HrZones zones, Map<String, List<int>> excl) {
  final s = SeriesProcessor.process(d, smoothing: 0);
  final key = d.startTime?.millisecondsSinceEpoch.toString() ?? d.sourceName;
  final ex = (excl[key] ?? const <int>[]).toSet();
  final z = zones.useWatch && d.watchZones.length >= 4
      ? zones.fromWatch(d.watchZones, max: d.watchMax, lthr: d.watchLthr, rest: d.watchRest)
      : zones;
  final w = WorkStats.of(s, ex, z);
  final tot = w.zoneSec.fold(0.0, (a, x) => a + x);
  var dist = 0.0, beats = 0.0;
  for (final l in s.laps) {
    if (ex.contains(l.index)) continue;
    final hr = l.avgHr, pace = l.pace;
    if (hr == null || hr <= 0 || pace == null || pace >= 10 || l.timeSec <= 30) continue;
    dist += l.distanceM;
    beats += hr * l.timeSec / 60;
  }
  final st = d.startTime ?? WorkoutNaming.firstTime(d);
  // pulse and pace of the working laps
  var lapSec = 0.0, lapM = 0.0, hrSec = 0.0, hrSum = 0.0;
  for (final l in s.laps) {
    if (ex.contains(l.index)) continue;
    lapSec += l.timeSec;
    lapM += l.distanceM;
    final h = l.avgHr;
    if (h != null && h > 0) {
      hrSec += l.timeSec;
      hrSum += h * l.timeSec;
    }
  }
  return AnItem(
    start: st?.millisecondsSinceEpoch,
    sport: d.sport,
    km: d.totalDistanceM / 1000,
    drift: w.driftPct,
    zonePct: tot > 0 ? [for (final x in w.zoneSec) x / tot] : const [],
    eff: beats > 100 ? dist / beats : null,
    sec: d.durationSec,
    hr: hrSec > 0 ? hrSum / hrSec : null,
    pace: lapM > 50 && lapSec > 0 ? lapSec / 60 / (lapM / 1000) : null,
    part: s.laps.any((l) => ex.contains(l.index)),
    vo2: d.garmin['vo2max'],
    te: d.garmin['te'],
    ate: d.garmin['anaerobicTe'],
    kind: WorkoutNaming.kindCode(s, z, ex),
  );
}

/// "Analysis" tab: the chosen workouts of the folder side by side —
/// heart-rate drift, time in zones and pace on the pulse (metres per beat).
class AnalysisView extends StatefulWidget {
  final List<FolderFile> files;
  final HrZones zones;
  final Palette pal;
  final ValueChanged<FolderFile> onOpen;
  final VoidCallback onPickFolder;
  final OnRival? onRival;
  const AnalysisView(
      {super.key,
      required this.files,
      required this.zones,
      required this.pal,
      this.onRival,
      required this.onOpen,
      required this.onPickFolder});

  @override
  State<AnalysisView> createState() => _AnalysisViewState();
}

class _AnalysisViewState extends State<AnalysisView> {
  static const _kSel = 'an_sel', _kSport = 'an_sport', _kCache = kAnalysisCache;
  static const _cats = ['run', 'bike', 'hike', 'walk', 'swim', 'other'];

  final Map<String, AnItem> _cache = {}; // by uri|modified

  /// The saved figures as read last: opening the page again does not take them apart anew.
  static String? _rawRead;
  static Map<String, AnItem> _read = {};
  final Set<String> _failed = {};
  Set<String> _sel = {}; // uris
  String _sport = 'all';
  bool _ready = false;
  String? _busy; // uri being worked out
  Map<String, List<int>> _excl = {};

  Palette get pal => widget.pal;

  // the list of workouts stays where it is on the screen when the charts above it come or go
  final _listTop = GlobalKey();
  late final _scroll = KeepPlaceController(_listTop);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Workouts of the Tracks folder (inside the Runkee folder), read afresh on opening;
  /// without a Runkee folder, the workouts folder chosen on its own.
  late List<FolderFile> _folder = widget.files;
  bool _listed = false; // the folder answered: only then forget the files it no longer has

  String _key(FolderFile f) => '${f.uri}|${f.modified.millisecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      _folder = await FolderStore.list(dir: FolderStore.uri);
      _listed = true;
    } catch (e) {
      Faults.add('folder', e);
    }
    final pr = await SharedPreferences.getInstance();
    try {
      final raw = pr.getString(_kCache);
      if (raw != null) {
        if (raw != _rawRead) {
          final m = jsonDecode(raw) as Map<String, dynamic>;
          _read = {for (final e in m.entries) e.key: AnItem.fromJson(Map<String, dynamic>.from(e.value as Map))};
          _rawRead = raw;
        }
        _cache.addAll(_read);
      }
    } catch (e) {
      Faults.add('analysis', e);
    }
    _sport = pr.getString(_kSport) ?? 'all';
    final saved = pr.getStringList(_kSel);
    for (final k in pr.getKeys().where((k) => k.startsWith('excl_'))) {
      try {
        _excl[k.substring(5)] = [for (final v in pr.getStringList(k) ?? const <String>[]) int.tryParse(v) ?? -1];
      } catch (_) {}
    }
    // a kind saved earlier that the folder no longer has: all
    if (_sport != 'all' && !_files.any((f) => _catOf(f) == _sport)) _sport = 'all';
    if (saved != null) {
      _sel = saved.toSet();
    } else {
      // first time: the ten latest of the chosen kind
      _sel = _shown.take(10).map((f) => f.uri).toSet();
    }
    if (!mounted) return;
    setState(() => _ready = true);
    _work();
  }

  /// Kind of the workout: from its figures once known, else from the file name.
  String _catOf(FolderFile f) {
    final it = _cache[_key(f)];
    // a file that does not name its sport (0 = "other"): the name may
    if (it != null && (it.sport ?? 0) != 0) return WorkoutNaming.categoryOf(it.sport);
    final n = f.name.toLowerCase();
    bool has(String ru, String en) =>
        n.contains(ru.toLowerCase()) || n.contains(en.toLowerCase()) || n.contains(tr(ru, en).toLowerCase());
    if (has('Велосипед', 'Ride')) return 'bike';
    if (has('Поход', 'Hike')) return 'hike';
    if (has('Ходьба', 'Walk')) return 'walk';
    if (has('Плавание', 'Swim')) return 'swim';
    if (has('Бег', 'Run')) return 'run';
    return 'other';
  }

  String _catName(String c) => switch (c) {
        'all' => tr('Все', 'All'),
        'run' => tr('Бег', 'Run'),
        'bike' => tr('Велосипед', 'Ride'),
        'hike' => tr('Поход', 'Hike'),
        'walk' => tr('Ходьба', 'Walk'),
        'swim' => tr('Плавание', 'Swim'),
        _ => tr('Другое', 'Other'),
      };

  /// Workout files of the folder (archives and tables left out); several files of one workout
  /// count as one.
  List<FolderFile> get _files {
    final groups = groupCopies(
        _folder.where((f) {
          final e = p.extension(f.name).toLowerCase();
          return e == '.fit' || e == '.gpx' || e == '.tcx' || e == '.gz';
        }),
        (f) => _cache[_key(f)]?.start,
        (f) => _cache[_key(f)]?.km);
    for (final g in groups) {
      // a copy that cannot be read does not stand for the good one
      final ok = _failed.isEmpty ? 0 : g.indexWhere((f) => !_failed.contains(_key(f)));
      if (ok > 0) g.insert(0, g.removeAt(ok));
    }
    _copies = {for (final g in groups) g.first.uri: [for (final f in g) f.uri]};
    return [for (final g in groups) g.first];
  }

  Map<String, double> _before = {}; // by uri: VO₂max of the workout before, ticked or not

  Map<String, List<String>> _copies = {}; // file shown -> all the files of that workout

  bool _picked(FolderFile f) => (_copies[f.uri] ?? [f.uri]).any(_sel.contains);

  List<FolderFile> get _shown => _sport == 'all' ? _files : _files.where((f) => _catOf(f) == _sport).toList();

  Future<void> _save() async {
    final keep = _listed;
    final pr = await SharedPreferences.getInstance();
    await pr.setStringList(_kSel, _sel.toList());
    await pr.setString(_kSport, _sport);
    // keep only what belongs to files still in the folder
    final live = {for (final f in _folder) _key(f)};
    await pr.setString(_kCache, jsonEncode({
      for (final e in _cache.entries)
        if (!keep || live.contains(e.key)) e.key: e.value.toJson(),
    }));
  }

  /// Not worked out yet.
  bool _missing(FolderFile f) => !_cache.containsKey(_key(f)) && !_failed.contains(_key(f));

  /// Not worked out yet, or by an older version (its figures stay on screen meanwhile).
  bool _todo(FolderFile f) =>
      _missing(f) || ((_cache[_key(f)]?.v ?? AnItem.version) < AnItem.version && !_failed.contains(_key(f)));

  /// Works out the chosen workouts that have no figures yet, one by one; then,
  /// quietly, the rest of the folder, so that the kind filter knows every file
  /// (names from other apps do not tell the sport). Done once: kept in a cache.
  Future<void> _work() async {
    if (_busy != null) return;
    var n = 0;
    while (mounted) {
      FolderFile? next;
      for (final f in _shown) {
        if (_picked(f) && _todo(f)) {
          next = f;
          break;
        }
      }
      if (next == null) {
        for (final f in _files) {
          if (_todo(f)) {
            next = f;
            break;
          }
        }
      }
      if (next == null) break;
      if (++n % 10 == 0) _save();
      final f = next;
      setState(() => _busy = f.uri);
      String? path;
      try {
        path = await FolderStore.read(f, own: true);
        if (path == null) throw 'no copy';
        final it = await _analyse(path, widget.zones, _excl);
        _cache[_key(f)] = it;
      } catch (e) {
        Faults.add('analysis', e);
        _failed.add(_key(f));
      }
      if (path != null) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
    if (!mounted) return;
    setState(() => _busy = null);
    _save();
  }

  void _toggle(FolderFile f) {
    _scroll.hold();
    setState(() => _picked(f) ? _sel.removeAll(_copies[f.uri] ?? [f.uri]) : _sel.add(f.uri));
    _save();
    _work();
  }

  void _toggleAll() {
    final shown = _shown;
    final allOn = shown.isNotEmpty && shown.every(_picked);
    _scroll.hold();
    setState(() {
      if (allOn) {
        _sel.removeAll(shown.expand((f) => _copies[f.uri] ?? [f.uri]));
      } else {
        _sel.addAll(shown.map((f) => f.uri));
      }
    });
    _save();
    _work();
  }

  void _setSport(String c) {
    setState(() => _sport = c);
    _save();
    _work();
  }

  @override
  Widget build(BuildContext context) {
    if ((_ready && _folder.isEmpty) || FolderStore.uri == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
              tr('Для сравнения нужна папка Runkee: тренировки берутся из её папки Tracks.',
                  'Comparing needs the Runkee folder: the workouts come from its Tracks folder.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: pal.text),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.folder_open),
              label: Text(tr('Выбрать папку', 'Choose a folder')),
              onPressed: widget.onPickFolder,
            ),
          ]),
        ),
      );
    }
    if (!_ready) return const Center(child: CircularProgressIndicator());
    final shown = _shown;
    // chosen and worked out, oldest first (left to right)
    final items = <(FolderFile, AnItem)>[
      for (final f in shown)
        if (_picked(f) && _cache[_key(f)] != null) (f, _cache[_key(f)]!),
    ]..sort((a, b) => (a.$2.start ?? FolderStore.whenOf(a.$1).millisecondsSinceEpoch)
        .compareTo(b.$2.start ?? FolderStore.whenOf(b.$1).millisecondsSinceEpoch));
    _before = vo2Before([
      for (final f in _files)
        if (_cache[_key(f)] case final it?) (f.uri, _catOf(f), it.start ?? FolderStore.whenOf(f).millisecondsSinceEpoch, it.vo2),
    ]);
    final present = {for (final f in _files) _catOf(f)};
    final cats = ['all', ..._cats.where(present.contains)];
    final waiting = shown.where((f) => _picked(f) && _missing(f)).length;
    final unknown = _files.where(_missing).length;
    final allOn = shown.isNotEmpty && shown.every(_picked);
    final ts = TextStyle(fontSize: 12.5, color: pal.text);
    // common stretches: workouts of one kind with a track (all kinds: runs, else the first with GPS)
    final segCat = _sport != 'all'
        ? _sport
        : (present.contains('run') ? 'run' : _cats.firstWhere((c) => present.contains(c) && c != 'swim', orElse: () => 'other'));
    final segFiles = segCat == 'swim' || segCat == 'other' ? <FolderFile>[] : _files.where((f) => _catOf(f) == segCat).toList();

    return Listener(
      onPointerDown: (_) => _scroll.release(),
      child: CustomScrollView(controller: _scroll, slivers: [
      SliverToBoxAdapter(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Row(children: [
            for (final c in cats)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: VolButton.chip(_catName(c), () => _setSport(c), on: _sport == c)),
              ),
          ]),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
          child: Text(
            '${tr('Тренировок в папке', 'Workouts in the folder')} ${FolderStore.name ?? ''}: ${_files.length}'
            '${waiting == 0 && unknown > 0 ? ' · ${tr('разбираю', 'reading')} ${_files.length - unknown}/${_files.length}' : ''}',
            style: TextStyle(fontSize: 11.5, color: pal.muted),
          ),
        ),
      ),
      if (waiting > 0)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Text('${tr('Считаю', 'Working out')}: $waiting', style: TextStyle(fontSize: 12, color: pal.muted)),
            ]),
          ),
        ),
      if (items.length < 2)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Text(
              tr('Отметь ● две тренировки или больше — графики появятся здесь.',
                  'Mark ● two workouts or more — the charts appear here.'),
              style: TextStyle(color: pal.muted, fontSize: 13),
            ),
          ),
        )
      else ...[
        _card('drift',
            tr('Дрейф пульса, %', 'Heart-rate drift, %'),
            tr('Насколько упала скорость на удар сердца во второй половине. До 5 % — хорошо.',
                'How much speed per heart beat fell in the second half. Up to 5 % is good.'),
            _chart(items, (v, sel) => _DriftPainter(items, pal, v, sel))),
        _card('zones',
            tr('Время в зонах пульса', 'Time in heart-rate zones'),
            tr('Доля рабочего времени в каждой зоне.', 'Share of the working time in each zone.'),
            _chart(items, (v, sel) => _ZonesPainter(items, pal, v, sel))),
        _card('eff',
            tr('Темп на пульсе, м/уд', 'Pace on the pulse, m/beat'),
            tr('Метров за один удар сердца на бегу. Выше — экономичнее.',
                'Metres per heart beat while running. Higher is more economical.'),
            _chart(items, (v, sel) => _EffPainter(items, pal, v, sel))),
      ],
      if (segFiles.isNotEmpty)
        // a key: the search does not start over when the charts above come or go
        SegmentsBlock(key: const ValueKey('segments'), files: segFiles, label: _catName(segCat), pal: pal, onRival: widget.onRival),
      SliverToBoxAdapter(
        key: _listTop,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 10, 10, 0),
          child: Row(children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleAll,
              child: SizedBox(
                width: 40,
                height: 32,
                child: Icon(allOn ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 20, color: allOn ? _on : pal.muted),
              ),
            ),
            Expanded(
              child: Text(
                tr('● — в сравнении; нажатие на строку — открыть тренировку.',
                    '● — in the comparison; tap a row to open the workout.'),
                style: TextStyle(fontSize: 11.5, color: pal.muted),
              ),
            ),
          ]),
        ),
      ),
      SliverList.builder(
        itemCount: shown.length,
        itemBuilder: (_, k) {
          final f = shown[k];
          final on = _picked(f);
          final it = _cache[_key(f)];
          final name = p.basenameWithoutExtension(f.name);
          return InkWell(
            onTap: () => widget.onOpen(f),
            child: Container(
              decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: pal.muted.withOpacity(0.2), width: 0.5))),
              padding: const EdgeInsets.only(left: 6, right: 10),
              height: 40,
              child: Row(children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _toggle(f),
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(on ? Icons.check_circle : Icons.radio_button_unchecked,
                        size: 20, color: on ? _on : pal.muted),
                  ),
                ),
                Expanded(
                  child: Text(name, style: ts, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: 12),
                if (_busy == f.uri)
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                else if (_failed.contains(_key(f)))
                  Text('—', style: TextStyle(color: pal.muted))
                else if (it?.drift != null)
                  SizedBox(
                    width: 62,
                    child: Text('${it!.drift! >= 0 ? '' : '−'}${Lang.num(it.drift!.abs().toStringAsFixed(1))} %',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        style: ts.copyWith(color: _driftColor(it.drift!, pal), fontWeight: FontWeight.w700)),
                  ),
              ]),
            ),
          );
        },
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 16)),
    ]));
  }

  Color get _on => pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);

  /// A chart on a plate of its own, under its name and a line about it.
  Widget _card(String key, String title, String note, Widget chart) => SliverToBoxAdapter(
        key: ValueKey(key),
        // painted once, then only moved while the page scrolls
        child: RepaintBoundary(child: Container(
          margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          padding: const EdgeInsets.only(bottom: 6),
          decoration: VolDeco.card(pal.dark),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: pal.title)),
                Text(note, style: TextStyle(fontSize: 11.5, color: pal.muted)),
              ]),
            ),
            chart,
          ]),
        )),
      );

  Widget _chart(List<(FolderFile, AnItem)> items, _AnPainter Function(ZoomView, int?) painter) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: _AnChart(items: items, before: _before, pal: pal, painter: painter, onOpen: widget.onOpen),
      );
}

/// Files of one workout together: the same start to the minute, by the figures ([startOf], ms)
/// or by the date in the file name, and the same way ([kmOf], where it is known). The newest file goes
/// first in its group; the groups keep the order of [files]. A file with neither stands alone.
List<List<FolderFile>> groupCopies(Iterable<FolderFile> files, int? Function(FolderFile) startOf,
    [double? Function(FolderFile)? kmOf]) {
  final at = <Object, List<List<FolderFile>>>{}; // by the minute
  final groups = <List<FolderFile>>[];
  for (final f in files) {
    final ms = startOf(f), km = kmOf?.call(f);
    final there = at[ms != null ? ms ~/ 60000 : FolderStore.minuteOf(f) ?? f.uri] ??= [];
    var g = there.where((g) => g.every((o) => sameWay(km, kmOf?.call(o)))).firstOrNull;
    if (g == null) {
      there.add(g = []);
      groups.add(g);
    }
    g.add(f);
  }
  for (final g in groups) {
    if (g.length > 1) g.sort((a, b) => b.modified.compareTo(a.modified));
  }
  return groups;
}

/// VO₂max of the workout before, by key, from (key, kind, start in ms, VO₂max): of the same kind
/// (the watch keeps running and cycling apart), the ones without a value passed over.
Map<String, double> vo2Before(List<(String, String, int, double?)> all) {
  final last = <String, double>{};
  final out = <String, double>{};
  for (final (key, kind, _, v) in [...all]..sort((a, b) => a.$3.compareTo(b.$3))) {
    if (v == null) continue;
    final b = last[kind];
    if (b != null) out[key] = b;
    last[kind] = v;
  }
  return out;
}

/// Scrolls as usual, but keeps the sliver under [mark] in its place on the screen when the
/// slivers above it grow or shrink: always once it is scrolled past the top, and after [hold]
/// also while it is in view, until the next touch.
class KeepPlaceController extends ScrollController {
  final GlobalKey mark;
  bool _held = false;
  KeepPlaceController(this.mark);

  void hold() => _held = true;
  void release() => _held = false;

  /// Distance from the start of the page to the marked sliver.
  double? _offset() {
    final r = mark.currentContext?.findRenderObject();
    if (r is! RenderSliver) return null;
    var sum = 0.0;
    RenderSliver? s = r;
    while (s != null) {
      final d = s.parentData;
      if (d is! SliverPhysicalContainerParentData) return null;
      s = d.previousSibling;
      if (s != null) sum += s.geometry?.scrollExtent ?? 0;
    }
    return sum;
  }

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _KeepPlacePosition(this, physics: physics, context: context, oldPosition: oldPosition);
}

class _KeepPlacePosition extends ScrollPositionWithSingleContext {
  final KeepPlaceController owner;
  double? _last;
  _KeepPlacePosition(this.owner, {required super.physics, required super.context, super.oldPosition});

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final now = owner._offset(), was = _last;
    _last = now;
    if (now != null && was != null && hasPixels && (now - was).abs() > 0.5 && (owner._held || was <= pixels)) {
      final to = (pixels + now - was).clamp(minScrollExtent, maxScrollExtent).toDouble();
      if ((to - pixels).abs() > 0.5) {
        correctPixels(to);
        return false; // lay the page out again from there
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// One chart with a window of its own; a tap opens the card of the nearest workout, a held
/// finger then goes from workout to workout.
class _AnChart extends StatefulWidget {
  final List<(FolderFile, AnItem)> items;
  final Map<String, double> before;
  final Palette pal;
  final _AnPainter Function(ZoomView, int?) painter;
  final ValueChanged<FolderFile> onOpen;
  const _AnChart(
      {required this.items, required this.before, required this.pal, required this.painter, required this.onOpen});

  @override
  State<_AnChart> createState() => _AnChartState();
}

class _AnChartState extends State<_AnChart> {
  static const _h = 130.0, _gap = 4.0;
  final _link = LayerLink();
  final _card = OverlayPortalController();
  String? _sel; // uri
  bool _left = false; // the card lies on the chart: away from the finger
  double? _dy; // no room for the card above the chart: its top, from the top of the chart

  int? get _k {
    final k = widget.items.indexWhere((e) => e.$1.uri == _sel);
    return k < 0 ? null : k;
  }

  void _close() {
    if (_sel == null) return;
    _card.hide();
    setState(() => _sel = null);
  }

  void _tap(Offset at, Size size, ZoomView v) {
    final k = widget.painter(v, null).nearest(size, at.dx);
    final uri = widget.items[k].$1.uri;
    uri == _sel ? _close() : _show(uri, at.dx > size.width / 2);
  }

  void _scrub(Offset at, Size size, ZoomView v) {
    final uri = widget.items[widget.painter(v, null).nearest(size, at.dx)].$1.uri;
    if (uri != _sel) _show(uri, at.dx > size.width / 2);
  }

  /// The card stands right above the chart, so that neither it nor the hand hides the bars;
  /// under the chart when there is no room above; on a low screen (landscape) as it fits.
  void _show(String uri, bool fingerRight) {
    final box = context.findRenderObject() as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    final view = View.of(context);
    final k = widget.items.indexWhere((e) => e.$1.uri == uri);
    final scale = MediaQuery.textScalerOf(context);
    final cardH = 8 * scale.scale(12.5) * 1.5 + 40 + (k >= 0 && widget.items[k].$2.part ? scale.scale(11) * 1.5 : 0);
    final r = view.devicePixelRatio;
    final hi = view.padding.top / r, lo = (view.physicalSize.height - view.padding.bottom) / r;
    setState(() {
      _sel = uri;
      final over = top - _gap - cardH < hi && top + _h + _gap + cardH > lo;
      _left = over && fingerRight;
      _dy = over
          ? math.max(hi, lo - _gap - cardH) - top
          : top - _gap - cardH >= hi
              ? null
              : _h + _gap;
    });
    _card.show();
  }

  @override
  Widget build(BuildContext context) => TapRegion(
        groupId: this,
        onTapOutside: (_) => _close(),
        child: CompositedTransformTarget(
          link: _link,
          child: OverlayPortal(
            controller: _card,
            overlayChildBuilder: (_) {
              final k = _k;
              if (k == null) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.topLeft,
                child: CompositedTransformFollower(
                  link: _link,
                  showWhenUnlinked: false, // the chart is scrolled away
                  targetAnchor: _left ? Alignment.topLeft : Alignment.topRight,
                  followerAnchor: _left
                      ? Alignment.topLeft
                      : _dy != null
                          ? Alignment.topRight
                          : Alignment.bottomRight,
                  offset: Offset(_left ? _AnPainter.left : -_AnPainter.right, _dy ?? -_gap),
                  child: TapRegion(
                    groupId: this,
                    child: GestureDetector(
                      onTap: _close,
                      child: _WorkoutCard(widget.items[k], widget.before[widget.items[k].$1.uri], widget.pal, () {
                        final f = widget.items[k].$1;
                        _close();
                        widget.onOpen(f);
                      }),
                    ),
                  ),
                ),
              );
            },
            child: ZoomPan(
              height: _h,
              plotLeft: _AnPainter.left,
              plotRight: _AnPainter.right,
              maxZoom: math.max(4.0, widget.items.length / 4),
              onTap: _tap,
              onScrub: _scrub,
              onMove: _close,
              builder: (_, v) => CustomPaint(painter: widget.painter(v, _k), size: Size.infinite),
            ),
          ),
        ),
      );
}

/// What a tapped workout was: date, distance, time, pulse, pace, VO₂max, kind, effect; and a
/// button that opens it.
class _WorkoutCard extends StatelessWidget {
  final (FolderFile, AnItem) item;
  final double? before; // VO₂max of the workout before
  final Palette pal;
  final VoidCallback onOpen;
  const _WorkoutCard(this.item, this.before, this.pal, this.onOpen);

  @override
  Widget build(BuildContext context) {
    final it = item.$2;
    final ride = it.sport == 2;
    final ms = it.start;
    final d = ms == null ? FolderStore.whenOf(item.$1) : DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    String n1(double v) => Lang.num(v.toStringAsFixed(1));
    String pace(double p) {
      if (ride) return '${n1(60 / p)} ${tr('км/ч', 'km/h')}';
      final s = (p * 60).round();
      return '${s ~/ 60}:${two(s % 60)}';
    }

    final effect = [
      if (it.te != null) '${n1(it.te!)} ${tr('аэроб', 'aerobic')}',
      if (it.ate != null) '${n1(it.ate!)} ${tr('анаэроб', 'anaerobic')}',
    ].join(' · ');
    final rows = <(String, String)>[
      (tr('Дата', 'Date'), '${two(d.day)}.${two(d.month)}.${two(d.year % 100)}'),
      (tr('Дистанция', 'Distance'), '${Lang.num(it.km.toStringAsFixed(2))} ${tr('км', 'km')}'),
      (tr('Время', 'Time'), it.sec == null ? '—' : fmtHms(it.sec!)),
      (tr('Пульс', 'HR'), it.hr == null ? '—' : '${it.hr!.round()}'),
      (ride ? tr('Скорость', 'Speed') : tr('Темп', 'Pace'), it.pace == null ? '—' : pace(it.pace!)),
      ('VO₂max', it.vo2 == null ? '—' : n1(it.vo2!)),
      (tr('Нагрузка', 'Type'), it.kind == null ? '—' : WorkoutNaming.kindName(it.kind)),
      (tr('Эффект', 'Effect'), effect.isEmpty ? '—' : effect),
    ];
    final go = tr('Перейти к\nтренировке', 'Go to\nworkout');
    final gs = TextStyle(fontSize: 11, height: 1.2, color: pal.pace, fontWeight: FontWeight.w700);
    final tp = TextPainter(
        text: TextSpan(text: go, style: DefaultTextStyle.of(context).style.merge(gs)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context))
      ..layout();
    final room = tp.width + 14 + 12; // the button and a gap before it
    tp.dispose();
    return Material(
      color: pal.dark ? const Color(0xFF303030) : Colors.white,
      elevation: 6,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8), side: BorderSide(color: pal.muted.withOpacity(0.6), width: 0.8)),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 7, 12, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              children: [
                for (final (n, r) in rows.indexed)
                  TableRow(children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5, bottom: 1.5, right: 12),
                      child: Text(r.$1, maxLines: 1, softWrap: false, style: TextStyle(fontSize: 12.5, color: pal.muted)),
                    ),
                    Padding(
                      // the button stands beside the first two lines
                      padding: EdgeInsets.only(top: 1.5, bottom: 1.5, right: n < 2 ? room : 0),
                      child: Text.rich(
                          TextSpan(text: r.$2, children: [
                            if (r.$1 == 'VO₂max' && it.vo2 != null && before != null) changeSpan(before!, it.vo2!, pal),
                          ]),
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: pal.text)),
                    ),
                  ]),
              ],
            ),
            if (it.part)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(tr('Пульс и темп — по рабочим кругам', 'HR and pace: working laps only'),
                    style: TextStyle(fontSize: 11, color: pal.muted)),
              ),
          ]),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpen,
            child: Padding(
              // a finger may land beside the frame
              padding: const EdgeInsets.fromLTRB(10, 9, 12, 14),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                    color: pal.pace.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: pal.pace)),
                child: Text(go, textAlign: TextAlign.center, style: gs),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

Color _driftColor(double v, Palette pal) => v <= 5
    ? (pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32))
    : v <= 10
        ? (pal.dark ? const Color(0xFFFFB74D) : const Color(0xFFE08A00))
        : (pal.dark ? const Color(0xFFFF6B6B) : const Color(0xFFC62828));

/// Common frame: plot area, date labels under the bars, value labels on the left.
abstract class _AnPainter extends CustomPainter {
  final List<(FolderFile, AnItem)> items;
  final Palette pal;
  final ZoomView view;
  final int? sel; // the workout whose card is open
  _AnPainter(this.items, this.pal, this.view, this.sel);

  static const left = 34.0, right = 4.0, bottom = 16.0, top = 6.0;

  Rect plotOf(Size size) => Rect.fromLTRB(left, top, size.width - right, size.height - bottom);

  double xOf(Rect r, int k) => view.x(r, (k + 0.5) / items.length);
  double barW(Rect r) => math.min(26, r.width * view.zoom / items.length * 0.7);

  /// The workout nearest to a tapped place.
  int nearest(Size size, double dx) =>
      (view.share(plotOf(size), dx) * items.length).floor().clamp(0, items.length - 1).toInt();

  /// Everything that moves with the window: kept inside the plot.
  void inPlot(Canvas c, Rect r, VoidCallback draw) {
    c.save();
    c.clipRect(Rect.fromLTRB(r.left, r.top - 5, r.right + right, r.bottom + 1));
    if (sel != null) {
      final x = xOf(r, sel!);
      c.drawLine(
          Offset(x, r.top),
          Offset(x, r.bottom),
          Paint()
            ..color = pal.text.withOpacity(0.8)
            ..strokeWidth = 1);
    }
    draw();
    c.restore();
  }

  void text(Canvas c, String s, Offset at, {Color? color, double size = 10, bool right = false, bool centre = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: size, color: color ?? pal.muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    final double dx = right ? -tp.width : (centre ? -tp.width / 2 : 0.0);
    tp.paint(c, at.translate(dx, -tp.height / 2));
  }

  /// Dates under the bars, as many as fit.
  void dates(Canvas c, Rect r) {
    final step = math.max(1, (items.length * 34 / (r.width * view.zoom)).ceil());
    for (var k = 0; k < items.length; k += step) {
      final x = xOf(r, k);
      if (view.zoom > 1 && (x < r.left + 8 || x > r.right - 12)) continue;
      final ms = items[k].$2.start;
      final d = ms == null ? FolderStore.whenOf(items[k].$1) : DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int v) => v.toString().padLeft(2, '0');
      text(c, '${two(d.day)}.${two(d.month)}', Offset(x, r.bottom + 8), centre: true);
    }
  }

  void hLine(Canvas c, Rect r, double y, {bool dashed = false}) {
    final paint = Paint()
      ..color = pal.gridMin
      ..strokeWidth = 1;
    if (!dashed) {
      c.drawLine(Offset(r.left, y), Offset(r.right, y), paint);
      return;
    }
    for (var x = r.left; x < r.right; x += 8) {
      c.drawLine(Offset(x, y), Offset(math.min(x + 4, r.right), y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _AnPainter old) =>
      old.items != items || old.pal != pal || old.view != view || old.sel != sel;
}

/// All the bars of a chart in one go: hundreds of them one by one held the page back while it scrolled.
class _Bars {
  final _at = <double>[];
  final _col = <int>[];

  void add(Rect r, Color c) {
    _at.addAll([r.left, r.top, r.right, r.top, r.left, r.bottom, r.right, r.top, r.right, r.bottom, r.left, r.bottom]);
    final v = c.toARGB32();
    for (var k = 0; k < 6; k++) {
      _col.add(v);
    }
  }

  void draw(Canvas c) {
    if (_at.isEmpty) return;
    final v = ui.Vertices.raw(ui.VertexMode.triangles, Float32List.fromList(_at), colors: Int32List.fromList(_col));
    c.drawVertices(v, BlendMode.dst, Paint());
    v.dispose();
  }
}

class _DriftPainter extends _AnPainter {
  _DriftPainter(super.items, super.pal, super.view, super.sel);

  @override
  void paint(Canvas c, Size size) {
    final r = plotOf(size);
    final vals = [for (final it in items) it.$2.drift];
    final known = vals.whereType<double>();
    var hi = math.max(10.0, known.isEmpty ? 10.0 : known.reduce(math.max));
    var lo = math.min(0.0, known.isEmpty ? 0.0 : known.reduce(math.min));
    hi = (hi / 5).ceil() * 5.0;
    lo = (lo / 5).floor() * 5.0;
    double y(double v) => r.bottom - (v - lo) / (hi - lo) * r.height;
    for (var v = lo; v <= hi + 0.01; v += 5) {
      hLine(c, r, y(v), dashed: v == 5);
      text(c, '${v.round()}', Offset(r.left - 4, y(v)), right: true);
    }
    final w = barW(r);
    final bars = _Bars();
    inPlot(c, r, () {
      for (var k = 0; k < items.length; k++) {
        final v = vals[k];
        if (v == null) continue;
        final x = xOf(r, k);
        bars.add(Rect.fromLTRB(x - w / 2, math.min(y(v), y(0)), x + w / 2, math.max(y(v), y(0))), _driftColor(v, pal));
      }
      bars.draw(c);
    });
    dates(c, r);
  }
}

class _ZonesPainter extends _AnPainter {
  _ZonesPainter(super.items, super.pal, super.view, super.sel);

  // full colours (no pastel haze), the same by day and at night
  static const _solidZones = [
    Color(0xFF3D72C4),
    Color(0xFF3E9E3A),
    Color(0xFFC99A00),
    Color(0xFFDB6A0C),
    Color(0xFFDE3A3A),
  ];

  @override
  void paint(Canvas c, Size size) {
    final r = plotOf(size);
    for (final v in [0, 50, 100]) {
      final y = r.bottom - v / 100 * r.height;
      hLine(c, r, y);
      text(c, '$v%', Offset(r.left - 4, y), right: true);
    }
    final w = barW(r);
    final bars = _Bars();
    inPlot(c, r, () {
      for (var k = 0; k < items.length; k++) {
        final z = items[k].$2.zonePct;
        if (z.isEmpty) continue;
        final x = xOf(r, k);
        var y = r.bottom;
        for (var i = 0; i < z.length; i++) {
          final h = z[i] * r.height;
          if (h <= 0) continue;
          bars.add(Rect.fromLTRB(x - w / 2, y - h, x + w / 2, y), zoneColorOf(_solidZones, i, z.length));
          y -= h;
        }
      }
      bars.draw(c);
      // the bars fill the whole height and hide the line of the chosen workout: a frame instead
      if (sel != null) {
        final x = xOf(r, sel!);
        c.drawRect(
            Rect.fromLTRB(x - w / 2 - 0.5, r.top - 0.5, x + w / 2 + 0.5, r.bottom),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5
              ..color = pal.text);
      }
    });
    dates(c, r);
  }
}

class _EffPainter extends _AnPainter {
  _EffPainter(super.items, super.pal, super.view, super.sel);

  @override
  void paint(Canvas c, Size size) {
    final r = plotOf(size);
    final pts = <Offset>[];
    final known = [for (final it in items) if (it.$2.eff != null) it.$2.eff!];
    if (known.isNotEmpty) {
      var lo = known.reduce(math.min), hi = known.reduce(math.max);
      final pad = math.max(0.02, (hi - lo) * 0.15);
      lo = ((lo - pad) * 20).floor() / 20;
      hi = ((hi + pad) * 20).ceil() / 20;
      double y(double v) => r.bottom - (v - lo) / (hi - lo) * r.height;
      final step = (hi - lo) / 3;
      for (var k = 0; k <= 3; k++) {
        final v = lo + step * k;
        hLine(c, r, y(v));
        text(c, Lang.num(v.toStringAsFixed(2)), Offset(r.left - 4, y(v)), right: true);
      }
      for (var k = 0; k < items.length; k++) {
        final v = items[k].$2.eff;
        if (v != null) pts.add(Offset(xOf(r, k), y(v)));
      }
    }
    final col = pal.dark ? const Color(0xFFFFA726) : const Color(0xFFE0A800);
    inPlot(c, r, () {
      if (pts.length >= 2) {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (final q in pts.skip(1)) {
          path.lineTo(q.dx, q.dy);
        }
        c.drawPath(
            path,
            Paint()
              ..color = col
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
      }
      c.drawPoints(
          ui.PointMode.points,
          pts,
          Paint()
            ..color = col
            ..strokeWidth = 7
            ..strokeCap = StrokeCap.round);
    });
    dates(c, r);
  }
}
