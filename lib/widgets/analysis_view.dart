import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../services/archive_import.dart';
import '../services/folder_store.dart';
import '../services/series_processor.dart';
import '../services/workout_loader.dart';
import '../services/workout_naming.dart';
import '../services/workout_stats.dart';

/// Figures of one workout for the comparison.
class AnItem {
  final int? start; // ms since epoch
  final int? sport;
  final double km;
  final double? drift; // %
  final List<double> zonePct; // share of the working time per HR zone, 0..1
  final double? eff; // metres per heart beat while running
  const AnItem({this.start, this.sport, this.km = 0, this.drift, this.zonePct = const [], this.eff});

  Map<String, dynamic> toJson() => {
        if (start != null) 's': start,
        if (sport != null) 'sp': sport,
        'km': km,
        if (drift != null) 'dr': drift,
        'z': zonePct,
        if (eff != null) 'e': eff,
      };

  static AnItem fromJson(Map<String, dynamic> j) => AnItem(
        start: (j['s'] as num?)?.toInt(),
        sport: (j['sp'] as num?)?.toInt(),
        km: (j['km'] as num?)?.toDouble() ?? 0,
        drift: (j['dr'] as num?)?.toDouble(),
        zonePct: [for (final v in (j['z'] as List? ?? const [])) (v as num).toDouble()],
        eff: (j['e'] as num?)?.toDouble(),
      );
}

/// Parses one file and works out its figures. Top-level: runs in an isolate.
Future<AnItem> _analyse(String path, HrZones zones, Map<String, List<int>> excl) => Isolate.run(() async {
      final d = await WorkoutLoader.load(path);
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
      return AnItem(
        start: st?.millisecondsSinceEpoch,
        sport: d.sport,
        km: d.totalDistanceM / 1000,
        drift: w.driftPct,
        zonePct: tot > 0 ? [for (final x in w.zoneSec) x / tot] : const [],
        eff: beats > 100 ? dist / beats : null,
      );
    });

/// "Analysis" tab: the chosen workouts of the folder side by side —
/// heart-rate drift, time in zones and pace on the pulse (metres per beat).
class AnalysisView extends StatefulWidget {
  final List<FolderFile> files;
  final HrZones zones;
  final Palette pal;
  final ValueChanged<FolderFile> onOpen;
  final VoidCallback onPickFolder;
  const AnalysisView(
      {super.key,
      required this.files,
      required this.zones,
      required this.pal,
      required this.onOpen,
      required this.onPickFolder});

  @override
  State<AnalysisView> createState() => _AnalysisViewState();
}

class _AnalysisViewState extends State<AnalysisView> {
  static const _kSel = 'an_sel', _kSport = 'an_sport', _kCache = 'an_cache';
  static const _cats = ['run', 'bike', 'hike', 'walk', 'swim', 'other'];

  final Map<String, AnItem> _cache = {}; // by uri|modified
  final Set<String> _failed = {};
  Set<String> _sel = {}; // uris
  String _sport = 'all';
  bool _ready = false;
  String? _busy; // uri being worked out
  Map<String, List<int>> _excl = {};

  Palette get pal => widget.pal;

  // ---- unpacking the archives of the folder into Tracks --------------------
  ArchiveImport? _job;
  bool _stop = false;
  String _unpackNote = '';

  List<FolderFile> get _zips => _folder.where((f) => p.extension(f.name).toLowerCase() == '.zip').toList();

  Future<void> _unpack() async {
    final zips = _zips;
    if (zips.isEmpty || _job != null) return;
    _stop = false;
    var saved = 0, dup = 0;
    final used = <FolderFile>[]; // archives that held workouts
    for (var k = 0; k < zips.length && mounted && !_stop; k++) {
      final job = ArchiveImport(
        cats: const {}, // every sport
        onProgress: (st) {
          if (mounted) {
            setState(() => _unpackNote =
                '${tr('Архив', 'Archive')} ${k + 1}/${zips.length}: ${tr('сохранено', 'saved')} ${saved + st.saved}');
          }
        },
      );
      setState(() => _job = job);
      await job.fromZip(zips[k].uri);
      saved += job.stats.saved;
      dup += job.stats.duplicate;
      // only an archive read to its end may be offered for deleting
      if (job.stats.seen > 0 && job.stats.error == null && !_stop) used.add(zips[k]);
    }
    if (!mounted) return;
    try {
      _folder = await FolderStore.list(dir: FolderStore.uri);
    } catch (_) {}
    // the new workouts: the latest ten in the comparison when there was next to nothing
    final live = {for (final f in _files) f.uri};
    if (_sel.where(live.contains).length < 2) _sel = _shown.take(10).map((f) => f.uri).toSet();
    setState(() {
      _job = null;
      _unpackNote = '${tr('Распаковано в Tracks', 'Unpacked into Tracks')}: $saved'
          '${dup > 0 ? ' · ${tr('уже были', 'already there')}: $dup' : ''}';
    });
    _save();
    _work();
    if (used.isEmpty) return;
    final del = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.surface,
        title: Text(tr('Тренировки распакованы в Tracks', 'Workouts unpacked into Tracks'),
            style: TextStyle(color: pal.title)),
        content: Text(
            '${tr('Удалить архивы', 'Delete the archives')} (${used.length})? '
            '${tr('Это нельзя отменить; тренировки останутся в Tracks.', 'This cannot be undone; the workouts stay in Tracks.')}',
            style: TextStyle(color: pal.text)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Оставить', 'Keep'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Удалить', 'Delete'))),
        ],
      ),
    );
    if (del != true) return;
    for (final z in used) {
      try {
        await FolderStore.delete(z);
      } catch (_) {}
    }
    try {
      _folder = await FolderStore.list(dir: FolderStore.uri);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Workouts of the Tracks folder (inside the Runkee folder), read afresh on opening;
  /// without a Runkee folder, the workouts folder chosen on its own.
  late List<FolderFile> _folder = widget.files;

  String _key(FolderFile f) => '${f.uri}|${f.modified.millisecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      _folder = await FolderStore.list(dir: FolderStore.uri);
    } catch (_) {}
    final pr = await SharedPreferences.getInstance();
    try {
      final raw = pr.getString(_kCache);
      if (raw != null) {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        m.forEach((k, v) => _cache[k] = AnItem.fromJson(Map<String, dynamic>.from(v as Map)));
      }
    } catch (_) {}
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
    if (it != null) return WorkoutNaming.categoryOf(it.sport);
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

  /// Workout files of the chosen kind (archives and tables left out).
  List<FolderFile> get _files => _folder.where((f) {
        final e = p.extension(f.name).toLowerCase();
        return e == '.fit' || e == '.gpx' || e == '.tcx' || e == '.gz';
      }).toList();

  List<FolderFile> get _shown => _sport == 'all' ? _files : _files.where((f) => _catOf(f) == _sport).toList();

  Future<void> _save() async {
    final pr = await SharedPreferences.getInstance();
    await pr.setStringList(_kSel, _sel.toList());
    await pr.setString(_kSport, _sport);
    // keep only what belongs to files still in the folder
    final live = {for (final f in _folder) _key(f)};
    await pr.setString(_kCache, jsonEncode({
      for (final e in _cache.entries)
        if (live.contains(e.key)) e.key: e.value.toJson(),
    }));
  }

  bool _todo(FolderFile f) => !_cache.containsKey(_key(f)) && !_failed.contains(_key(f));

  /// Works out the chosen workouts that have no figures yet, one by one; then,
  /// quietly, the rest of the folder, so that the kind filter knows every file
  /// (names from other apps do not tell the sport). Done once: kept in a cache.
  Future<void> _work() async {
    if (_busy != null) return;
    var n = 0;
    while (mounted) {
      FolderFile? next;
      for (final f in _shown) {
        if (_sel.contains(f.uri) && _todo(f)) {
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
        path = await FolderStore.read(f);
        if (path == null) throw 'no copy';
        final it = await _analyse(path, widget.zones, _excl);
        _cache[_key(f)] = it;
      } catch (_) {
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
    setState(() {
      if (!_sel.remove(f.uri)) _sel.add(f.uri);
    });
    _save();
    _work();
  }

  void _toggleAll() {
    final shown = _shown;
    final allOn = shown.isNotEmpty && shown.every((f) => _sel.contains(f.uri));
    setState(() {
      if (allOn) {
        _sel.removeAll(shown.map((f) => f.uri));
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
        if (_sel.contains(f.uri) && _cache[_key(f)] != null) (f, _cache[_key(f)]!),
    ]..sort((a, b) => (a.$2.start ?? FolderStore.whenOf(a.$1).millisecondsSinceEpoch)
        .compareTo(b.$2.start ?? FolderStore.whenOf(b.$1).millisecondsSinceEpoch));
    final present = {for (final f in _files) _catOf(f)};
    final cats = ['all', ..._cats.where(present.contains)];
    final waiting = shown.where((f) => _sel.contains(f.uri) && _todo(f)).length;
    final unknown = _files.where(_todo).length;
    final allOn = shown.isNotEmpty && shown.every((f) => _sel.contains(f.uri));
    final ts = TextStyle(fontSize: 12.5, color: pal.text);

    return CustomScrollView(slivers: [
      SliverToBoxAdapter(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Row(children: [
            for (final c in cats)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(_catName(c)),
                  selected: _sport == c,
                  onSelected: (_) => _setSport(c),
                  visualDensity: VisualDensity.compact,
                ),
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
      if (_zips.isNotEmpty || _job != null || _unpackNote.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (_zips.isNotEmpty && _job == null)
                Text(
                  '${tr('Архивов в папке', 'Archives in the folder')}: ${_zips.length}. '
                  '${tr('Тренировки в них «Анализ» не видит, пока их не распаковать.', 'The Analysis does not see the workouts in them until they are unpacked.')}',
                  style: TextStyle(fontSize: 12.5, color: pal.text),
                ),
              if (_unpackNote.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(_unpackNote, style: TextStyle(fontSize: 12.5, color: pal.pace, fontWeight: FontWeight.w600)),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _job != null
                    ? Row(children: [
                        const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 10),
                        TextButton(
                            onPressed: () {
                              _stop = true;
                              _job?.cancel();
                            },
                            child: Text(tr('Остановить', 'Stop'))),
                      ])
                    : _zips.isEmpty
                        ? const SizedBox.shrink()
                        : FilledButton.tonalIcon(
                            icon: const Icon(Icons.unarchive_outlined),
                            label: Text(tr('Распаковать архивы', 'Unpack the archives')),
                            onPressed: _unpack,
                          ),
              ),
            ]),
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
        _title(tr('Дрейф пульса, %', 'Heart-rate drift, %'),
            tr('Насколько упала скорость на удар сердца во второй половине. До 5 % — хорошо.',
                'How much speed per heart beat fell in the second half. Up to 5 % is good.')),
        SliverToBoxAdapter(child: _chart(_DriftPainter(items, pal))),
        _title(tr('Время в зонах пульса', 'Time in heart-rate zones'),
            tr('Доля рабочего времени в каждой зоне.', 'Share of the working time in each zone.')),
        SliverToBoxAdapter(child: _chart(_ZonesPainter(items, pal))),
        _title(tr('Темп на пульсе, м/уд', 'Pace on the pulse, m/beat'),
            tr('Метров за один удар сердца на бегу. Выше — экономичнее.',
                'Metres per heart beat while running. Higher is more economical.')),
        SliverToBoxAdapter(child: _chart(_EffPainter(items, pal))),
      ],
      SliverToBoxAdapter(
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
          final on = _sel.contains(f.uri);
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
                if (_busy == f.uri)
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                else if (_failed.contains(_key(f)))
                  Text('—', style: TextStyle(color: pal.muted))
                else if (it?.drift != null)
                  Text('${it!.drift! >= 0 ? '' : '−'}${Lang.num(it.drift!.abs().toStringAsFixed(1))} %',
                      style: ts.copyWith(color: _driftColor(it.drift!, pal), fontWeight: FontWeight.w700)),
              ]),
            ),
          );
        },
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 16)),
    ]);
  }

  Color get _on => pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);

  Widget _title(String t, String note) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: pal.title)),
            Text(note, style: TextStyle(fontSize: 11.5, color: pal.muted)),
          ]),
        ),
      );

  Widget _chart(CustomPainter painter) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(height: 130, child: CustomPaint(painter: painter, size: Size.infinite)),
      );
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
  _AnPainter(this.items, this.pal);

  static const left = 34.0, bottom = 16.0, top = 6.0;

  Rect plotOf(Size size) => Rect.fromLTRB(left, top, size.width - 4, size.height - bottom);

  double xOf(Rect r, int k) => r.left + r.width * (k + 0.5) / items.length;
  double barW(Rect r) => math.min(26, r.width / items.length * 0.7);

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
    final step = math.max(1, (items.length * 34 / r.width).ceil());
    for (var k = 0; k < items.length; k += step) {
      final ms = items[k].$2.start;
      final d = ms == null ? FolderStore.whenOf(items[k].$1) : DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int v) => v.toString().padLeft(2, '0');
      text(c, '${two(d.day)}.${two(d.month)}', Offset(xOf(r, k), r.bottom + 8), centre: true);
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
  bool shouldRepaint(covariant _AnPainter old) => old.items != items || old.pal != pal;
}

class _DriftPainter extends _AnPainter {
  _DriftPainter(super.items, super.pal);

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
    for (var k = 0; k < items.length; k++) {
      final v = vals[k];
      if (v == null) continue;
      final x = xOf(r, k);
      c.drawRect(Rect.fromLTRB(x - w / 2, math.min(y(v), y(0)), x + w / 2, math.max(y(v), y(0))),
          Paint()..color = _driftColor(v, pal));
    }
    dates(c, r);
  }
}

class _ZonesPainter extends _AnPainter {
  _ZonesPainter(super.items, super.pal);

  @override
  void paint(Canvas c, Size size) {
    final r = plotOf(size);
    for (final v in [0, 50, 100]) {
      final y = r.bottom - v / 100 * r.height;
      hLine(c, r, y);
      text(c, '$v%', Offset(r.left - 4, y), right: true);
    }
    final w = barW(r);
    for (var k = 0; k < items.length; k++) {
      final z = items[k].$2.zonePct;
      if (z.isEmpty) continue;
      final x = xOf(r, k);
      var y = r.bottom;
      for (var i = 0; i < z.length; i++) {
        final h = z[i] * r.height;
        if (h <= 0) continue;
        c.drawRect(Rect.fromLTRB(x - w / 2, y - h, x + w / 2, y), Paint()..color = zoneColorOf(pal.pillZones, i, z.length));
        y -= h;
      }
    }
    dates(c, r);
  }
}

class _EffPainter extends _AnPainter {
  _EffPainter(super.items, super.pal);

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
    for (final q in pts) {
      c.drawCircle(q, 3.5, Paint()..color = col);
    }
    dates(c, r);
  }
}
