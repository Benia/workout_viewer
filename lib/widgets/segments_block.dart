import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:shared_preferences/shared_preferences.dart';

import '../flavor.dart';
import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/rival.dart';
import '../services/segments.dart';
import 'night_map.dart';
import 'summary_view.dart' show blockDeco, blockGap, blockListPad;

String _len(double m) => m >= 1000
    ? '${Lang.num((m / 1000).toStringAsFixed(2))} ${tr('км', 'km')}'
    : '${m.round()} ${tr('м', 'm')}';

String _dm(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year}';
}

String _dmShort(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}';
}

String _hms(double s) {
  final t = s.round();
  final h = t ~/ 3600, m = (t % 3600) ~/ 60, x = t % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(x)}' : '$m:${two(x)}';
}

/// A stretch and where its workouts are: enough to open it again.
class SegView {
  final SegRaw seg;
  final List<String> paths;
  final Map<String, FolderFile> files; // by the path of the cached route
  const SegView(this.seg, this.paths, this.files);
}

/// The workout [ref] is to be opened with [rival] beside it; [from] is the stretch it was chosen on.
typedef OnRival = void Function(FolderFile ref, int refStartMs, Rival rival, SegView from);

/// "Common stretches" block of the Analysis tab: stretches of route that several workouts
/// of the chosen kind share, found by the GPS tracks. A tap opens the comparison.
class SegmentsBlock extends StatefulWidget {
  final List<FolderFile> files; // workouts of the chosen kind
  final String label; // the kind, for the heading
  final Palette pal;
  final OnRival? onRival;
  const SegmentsBlock({super.key, required this.files, required this.label, required this.pal, this.onRival});

  @override
  State<SegmentsBlock> createState() => _SegmentsBlockState();
}

class _SegmentsBlockState extends State<SegmentsBlock> {
  static final Map<String, (List<String>, List<SegRaw>)> _memo = {};
  static final Map<String, FolderFile> _byPath = {};

  /// The answer for the files looked through last: the same files need no second look.
  static String? _seen;
  static List<String> _seenPaths = [];
  static List<SegRaw> _seenSegs = [];
  int _gen = 0;
  bool _busy = false;
  int _done = 0, _total = 0;
  List<String> _paths = [];
  List<SegRaw> _segs = [];
  bool _all = false;

  Palette get pal => widget.pal;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void didUpdateWidget(covariant SegmentsBlock old) {
    super.didUpdateWidget(old);
    final a = [for (final f in old.files) SegService.keyOf(f)].join(','), b = [for (final f in widget.files) SegService.keyOf(f)].join(',');
    if (a != b) _run();
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _run() async {
    final id = ++_gen;
    final files = widget.files.where((f) {
      final n = f.name.toLowerCase();
      return n.endsWith('.fit') || n.endsWith('.gpx') || n.endsWith('.tcx');
    }).toList()
      ..sort((a, b) => FolderStore.whenOf(b).compareTo(FolderStore.whenOf(a)));
    final use = files.take(120).toList();
    if (use.length < 2) {
      setState(() {
        _segs = [];
        _paths = [];
        _busy = false;
      });
      return;
    }
    final key = use.map(SegService.keyOf).join('|');
    if (key == _seen) {
      setState(() {
        _paths = _seenPaths;
        _segs = _seenSegs;
        _busy = false;
      });
      return;
    }
    setState(() {
      _busy = true;
      _done = 0;
      _total = use.length;
    });
    final shown = Stopwatch()..start(); // the count on the screen: not oftener than 5 times a second
    var whole = true;
    final paths = <String>[];
    for (final f in use) {
      if (!mounted || id != _gen) return;
      final p = await SegService.ensure(f);
      if (p != null) {
        paths.add(p);
        _byPath[p] = f;
      } else if (!await SegService.known(f)) {
        whole = false; // could not be read: worth another try
      }
      if (!mounted || id != _gen) return;
      _done++;
      if (shown.elapsedMilliseconds >= 200) {
        shown.reset();
        setState(() {});
      }
    }
    final sig = paths.join('|');
    final cached = _memo[sig];
    final List<SegRaw> found;
    if (cached != null) {
      found = cached.$2;
    } else {
      var segs = <SegRaw>[];
      try {
        segs = paths.length < 2 ? <SegRaw>[] : await SegService.find(paths);
      } catch (_) {
        whole = false;
      }
      found = segs;
      _memo[sig] = (paths, segs);
    }
    if (whole) {
      _seen = key;
      _seenPaths = paths;
      _seenSegs = found;
    }
    if (!mounted || id != _gen) return;
    setState(() {
      _paths = paths;
      _segs = found;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown = _all ? _segs.length : math.min(12, _segs.length);
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${tr('Общие участки', 'Common stretches')} · ${widget.label}',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: pal.title)),
            Text(
                tr('Отрезки маршрута от 300 м, которые повторяются в нескольких тренировках. Нажми — сравнение по частям.',
                    'Stretches of 300 m or more that several workouts share. Tap one to compare it part by part.'),
                style: TextStyle(fontSize: 11.5, color: pal.muted)),
            const SizedBox(height: 6),
            if (_busy)
              Row(children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text('${tr('Ищу общие участки', 'Looking for common stretches')}: $_done/$_total',
                    style: TextStyle(fontSize: 12, color: pal.muted)),
              ])
            else if (_segs.isEmpty)
              Text(tr('Общих участков пока нет: нужны две тренировки или больше на одних дорожках.',
                      'No common stretches yet: two workouts or more on the same paths are needed.'),
                  style: TextStyle(fontSize: 13, color: pal.muted)),
          ]),
        ),
      ),
      if (shown > 0)
        // hundreds of them: only the rows on the screen are built, all of one height
        SliverPrototypeExtentList.builder(
          prototypeItem: _row(_segs.first),
          itemCount: shown,
          itemBuilder: (_, k) => _row(_segs[k]),
        ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: !_all && _segs.length > shown
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                      onPressed: () => setState(() => _all = true),
                      child: Text('${tr('Показать все', 'Show all')}: ${_segs.length}')),
                )
              : null,
        ),
      ),
    ]);
  }

  Widget _row(SegRaw s) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: InkWell(
          onTap: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => SegmentScreen(view: SegView(s, _paths, _byPath), pal: pal, onRival: widget.onRival))),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
            decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: pal.muted.withOpacity(0.2), width: 0.5))),
            child: Row(children: [
              Icon(Icons.route, size: 18, color: pal.pace),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_len(s.refLen), style: TextStyle(fontWeight: FontWeight.w700, color: pal.text, fontSize: 14)),
                  Text(
                      '${tr('Тренировок', 'Workouts')}: ${s.t.length} · ${tr('последняя', 'latest')} ${_dm(DateTime.fromMillisecondsSinceEpoch(s.lastMs))}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: pal.muted)),
                ]),
              ),
              Icon(Icons.chevron_right, color: pal.muted),
            ]),
          ),
        ),
      );
}

/// One common stretch: the map, the workouts side by side, the parts.
class SegmentScreen extends StatefulWidget {
  final SegView view;
  final Palette pal;
  final OnRival? onRival;
  const SegmentScreen({super.key, required this.view, required this.pal, this.onRival});

  SegRaw get seg => view.seg;

  @override
  State<SegmentScreen> createState() => _SegmentScreenState();
}

class _Row {
  final SegTrack tr;
  final int a0, a1;
  final bool ref;
  final SegStat stat;
  final FolderFile? file;
  _Row(this.tr, this.a0, this.a1, this.ref, this.stat, this.file);
  DateTime get when => DateTime.fromMillisecondsSinceEpoch(tr.startMs);
  String get id => '${tr.startMs}';
}

class _SegmentScreenState extends State<SegmentScreen> {
  static const _kOff = 'seg_off';
  List<_Row> _rows = [];
  Set<String> _off = {};
  bool _ready = false;

  Palette get pal => widget.pal;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pr = await SharedPreferences.getInstance();
    _off = (pr.getStringList(_kOff) ?? const <String>[]).toSet();
    final rows = <_Row>[];
    final s = widget.seg;
    for (var i = 0; i < s.t.length; i++) {
      final t = await SegService.load(widget.view.paths[s.t[i]]);
      if (t == null || s.a1[i] >= t.n) continue;
      rows.add(_Row(t, s.a0[i], s.a1[i], i == 0, segStat(t, s.a0[i], s.a1[i]), widget.view.files[widget.view.paths[s.t[i]]]));
    }
    rows.sort((a, b) => b.tr.startMs.compareTo(a.tr.startMs));
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _ready = true;
    });
  }

  /// The reference on the chart and the map, with this workout beside it.
  void _show(_Row r) {
    final ref = _rows.where((e) => e.ref).firstOrNull, rival = ref == null ? null : Rival.of(ref.tr, ref.a0, ref.a1, r.tr, r.a0, r.a1);
    if (rival != null) widget.onRival!(ref!.file!, ref.tr.startMs, rival, widget.view);
  }

  Future<void> _toggle(_Row r) async {
    setState(() {
      if (!_off.remove(r.id)) _off.add(r.id);
    });
    final pr = await SharedPreferences.getInstance();
    await pr.setStringList(_kOff, _off.toList());
  }

  @override
  Widget build(BuildContext context) {
    final ref = _rows.where((r) => r.ref).toList();
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar,
        iconTheme: IconThemeData(color: pal.barText),
        title: Text('${tr('Участок', 'Stretch')} ${_len(widget.seg.refLen)}',
            style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800, fontSize: 18)),
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: blockListPad(24), children: [
              if (ref.isNotEmpty) _mapCard(ref.first),
              _workoutsCard(),
              // one part = the whole stretch: the table above already has it
              if (partFractions(widget.seg.refLen).length > 2) _partsCard(),
            ]),
    );
  }

  Decoration get _deco => blockDeco(pal);

  Widget _mapCard(_Row r) => Container(
        margin: EdgeInsets.only(bottom: blockGap()),
        padding: const EdgeInsets.all(10),
        decoration: _deco,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(height: 200, width: double.infinity, child: _SegMap(r: r, pal: pal)),
          ),
          const SizedBox(height: 6),
          Text('${tr('Эталон — последняя тренировка', 'Reference — the latest workout')}: ${_dm(r.when)}',
              style: TextStyle(fontSize: 12, color: pal.muted)),
        ]),
      );

  Widget _cell(String s, {double w = 56, bool bold = false, Color? color, TextAlign align = TextAlign.center, double size = 12.5}) =>
      SizedBox(
        width: w,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
          child: Text(s,
              textAlign: align,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(fontSize: size, fontWeight: bold ? FontWeight.w800 : FontWeight.w400, color: color ?? pal.text)),
        ),
      );

  /// Width of a column: its widest text (bold, as the reference row) plus the cell padding,
  /// so no heading or value ever wraps or has to shrink (also with a large system font).
  double _colW(Iterable<String> texts, {double size = 12.5}) {
    final scaler = MediaQuery.textScalerOf(context); // the phone's font size setting
    var w = 0.0;
    for (final t in texts) {
      final tp = TextPainter(
        text: TextSpan(text: t, style: TextStyle(fontSize: size, fontWeight: FontWeight.w800)),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      w = math.max(w, tp.width);
    }
    return w.ceilToDouble() + 10;
  }

  /// EF of a stretch: speed (m/min) per heart beat.
  static double? _ef(SegStat s) => s.hr > 0 && s.time > 0 ? s.dist / (s.time / 60) / s.hr : null;

  /// Red (the lowest EF in the table) through yellow to green (the highest).
  static Color _efColor(double v, double lo, double hi) {
    if (hi - lo < 1e-9) return const Color(0xFF9E9D24);
    final k = ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
    const red = Color(0xFFD32F2F), yellow = Color(0xFFE0A000), green = Color(0xFF2E7D32);
    return k < 0.5 ? Color.lerp(red, yellow, k * 2)! : Color.lerp(yellow, green, (k - 0.5) * 2)!;
  }

  void _explainEf() => showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('EF — фактор эффективности', 'EF — efficiency factor')),
          content: Text(tr(
              'Средняя скорость на участке (м/мин), делённая на средний пульс, — метры на один удар сердца. '
                  'Чем выше, тем экономичнее бег. Цвет — от красного (ниже всех в таблице) через жёлтый к зелёному (выше всех).',
              'The average speed on the stretch (m/min) divided by the average heart rate — metres per heart beat. '
                  'Higher means more economical running. Colour: from red (the lowest in the table) through yellow to green (the highest).')),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );

  // ---- the table: sorting, the switch for all rows, the note on the reference ----
  _Col _sort = _Col.date;
  bool _asc = false; // newest on top at first
  bool _refNote = false;

  void _sortBy(_Col c) => setState(() {
        if (_sort == c) {
          _asc = !_asc;
        } else {
          _sort = c;
          _asc = c != _Col.date && c != _Col.ef; // newest / most economical first
        }
      });

  /// The rows in the chosen order; a missing figure always goes to the bottom.
  List<_Row> _sorted() {
    double? v(_Row r) => switch (_sort) {
          _Col.date => r.tr.startMs.toDouble(),
          _Col.len => r.stat.dist,
          _Col.time => r.stat.time,
          _Col.pace => r.stat.pace.isFinite ? r.stat.pace : null,
          _Col.hr => r.stat.hr > 0 ? r.stat.hr : null,
          _Col.ef => _ef(r.stat),
        };
    return [..._rows]..sort((a, b) {
        final x = v(a), y = v(b);
        if (x == null || y == null) return x == y ? 0 : (x == null ? 1 : -1);
        return _asc ? x.compareTo(y) : y.compareTo(x);
      });
  }

  /// All rows but the reference (it is always in the comparison).
  Iterable<_Row> get _others => _rows.where((r) => !r.ref);
  bool get _allOn => _others.every((r) => !_off.contains(r.id));

  Future<void> _toggleAll() async {
    setState(() {
      if (_allOn) {
        _off.addAll(_others.map((r) => r.id));
      } else {
        _off.removeAll(_others.map((r) => r.id));
      }
    });
    final pr = await SharedPreferences.getInstance();
    await pr.setStringList(_kOff, _off.toList());
  }

  static const _arrowW = 12.0;

  Widget _headCell(_Col c, String s, double w) {
    final on = _sort == c;
    return InkWell(
      onTap: () => _sortBy(c),
      onLongPress: c == _Col.ef ? _explainEf : null,
      child: SizedBox(
        width: w,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(s,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: pal.muted,
                    decoration: c == _Col.ef ? TextDecoration.underline : null,
                    decorationStyle: TextDecorationStyle.dotted)),
            if (on)
              SizedBox(
                width: _arrowW,
                height: 12,
                child: CustomPaint(painter: _ArrowPainter(up: _asc, color: pal.text)),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _workoutsCard() {
    final refLen = widget.seg.refLen;
    var warn = false;
    String dateOf(_Row r) => _dm(r.when).substring(0, 5) + '.${(r.when.year % 100).toString().padLeft(2, '0')}';
    String lenOf(_Row r) => '${r.stat.dist.round()}${(r.stat.dist - refLen).abs() / refLen > 0.03 ? '⚠' : ''}';
    String hrOf(_Row r) => r.stat.hr > 0 ? '${r.stat.hr.round()}' : '—';
    String efOf(_Row r) => _ef(r.stat) != null ? Lang.num(_ef(r.stat)!.toStringAsFixed(2)) : '—';
    // the heading of the sorted column carries the arrow
    double colW(_Col c, String head, Iterable<String> vals) =>
        math.max(_colW([head]) + (_sort == c ? _arrowW : 0), _colW(vals));
    final hDate = tr('Дата', 'Date'), hLen = tr('Длина', 'Len.'), hTime = tr('Время', 'Time');
    final hPace = tr('Темп', 'Pace'), hHr = tr('Пульс', 'HR');
    final wDate = colW(_Col.date, hDate, [for (final r in _rows) dateOf(r)]);
    final wLen = colW(_Col.len, hLen, [for (final r in _rows) lenOf(r)]);
    final wTime = colW(_Col.time, hTime, [for (final r in _rows) _hms(r.stat.time)]);
    final wPace = colW(_Col.pace, hPace, [for (final r in _rows) _hms(r.stat.pace)]);
    final wHr = colW(_Col.hr, hHr, [for (final r in _rows) hrOf(r)]);
    final wEf = colW(_Col.ef, 'EF', [for (final r in _rows) efOf(r)]);
    final green = pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);
    final allOn = _allOn;
    final rows = <Widget>[
      Row(children: [
        Tooltip(
          message: allOn ? tr('Убрать все', 'Clear all') : tr('Выбрать все', 'Select all'),
          child: InkWell(
            onTap: _toggleAll,
            child: SizedBox(
              width: 32,
              height: 34,
              child: Icon(allOn ? Icons.check_circle_outline : Icons.radio_button_unchecked,
                  size: 18, color: allOn ? green : pal.muted),
            ),
          ),
        ),
        _headCell(_Col.date, hDate, wDate),
        _headCell(_Col.len, hLen, wLen),
        _headCell(_Col.time, hTime, wTime),
        _headCell(_Col.pace, hPace, wPace),
        _headCell(_Col.hr, hHr, wHr),
        _headCell(_Col.ef, 'EF', wEf),
      ]),
    ];
    final efs = [for (final r in _rows) if (_ef(r.stat) != null) _ef(r.stat)!];
    final efLo = efs.isEmpty ? 0.0 : efs.reduce(math.min), efHi = efs.isEmpty ? 0.0 : efs.reduce(math.max);
    final canShow = widget.onRival != null && _rows.any((e) => e.ref && e.file != null);
    final tableW = 32 + wDate + wLen + wTime + wPace + wHr + wEf;
    for (final r in _sorted()) {
      final on = r.ref || !_off.contains(r.id);
      final diff = (r.stat.dist - refLen).abs() / refLen > 0.03;
      if (diff) warn = true;
      final c = on ? pal.text : pal.muted;
      rows.add(InkWell(
        borderRadius: BorderRadius.circular(5),
        // the reference stays in the comparison: a tap says what it is
        onTap: r.ref ? () => setState(() => _refNote = !_refNote) : (canShow ? () => _show(r) : () => _toggle(r)),
        child: Container(
          // painted over the row, so the columns stay in line with the others
          foregroundDecoration: r.ref
              ? BoxDecoration(
                  color: green.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: green.withOpacity(0.7), width: 0.8))
              : null,
          child: Row(children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: r.ref ? null : () => _toggle(r),
              child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(on ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 18, color: on ? green : pal.muted),
              ),
            ),
            // blue: a tap opens it
            _cell(dateOf(r), w: wDate, bold: r.ref || canShow, color: !r.ref && canShow ? pal.pace : c),
            _cell(lenOf(r), w: wLen, bold: r.ref, color: diff ? const Color(0xFFE08A00) : c),
            _cell(_hms(r.stat.time), w: wTime, bold: r.ref, color: c),
            _cell(_hms(r.stat.pace), w: wPace, bold: r.ref, color: c),
            _cell(hrOf(r), w: wHr, bold: r.ref, color: c),
            _cell(efOf(r),
                w: wEf, bold: true, color: _ef(r.stat) != null && on ? _efColor(_ef(r.stat)!, efLo, efHi) : pal.muted),
          ]),
        ),
      ));
      if (r.ref && _refNote) {
        rows.add(GestureDetector(
          onTap: () => setState(() => _refNote = false),
          child: Container(
            width: tableW - 8,
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
            decoration: BoxDecoration(
              color: pal.dark ? const Color(0xFF474747) : const Color(0xFFFFFFFF),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: pal.muted.withOpacity(0.6), width: 0.8),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Эталон', 'Reference'),
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: pal.text)),
              const SizedBox(height: 3),
              Text(tr('Тренировка, с которой сравниваются остальные участки.', 'The workout the other stretches are compared with.'),
                  style: TextStyle(fontSize: 12.5, color: pal.text)),
            ]),
          ),
        ));
      }
    }
    return Container(
      margin: EdgeInsets.only(bottom: blockGap()),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      decoration: _deco,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Тренировки на участке', 'Workouts on the stretch'),
            style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
        const SizedBox(height: 4),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Column(children: rows)),
        const SizedBox(height: 6),
        Text(
            tr('Нажатие на строку — эта тренировка и эталон вместе на графике и карте. Кружок — убрать из сравнения. Зелёная строка — эталон. Нажатие на заголовок — сортировка, долгое на EF — пояснение.',
                'Tap a row: that workout and the reference together on the chart and the map. The circle leaves it out of the comparison. The green row is the reference. Tap a heading to sort; hold EF for what it means.'),
            style: TextStyle(fontSize: 11.5, color: pal.muted)),
        if (warn)
          Text(tr('⚠ — длина отличается от эталона больше чем на 3 %: маршрут шёл иначе.',
                  '⚠ — the length differs from the reference by more than 3 %: the route went differently.'),
              style: const TextStyle(fontSize: 11.5, color: Color(0xFFE08A00))),
      ]),
    );
  }

  Widget _partsCard() {
    final on = _rows.where((r) => r.ref || !_off.contains(r.id)).toList();
    final fr = partFractions(widget.seg.refLen);
    final parts = [for (final r in on) segParts(r.tr, r.a0, r.a1, fr)];
    final len = widget.seg.refLen;
    String lab(int i) => '${(fr[i] * len).round()}–${(fr[i + 1] * len).round()}';
    final wPart = _colW([tr('Часть, м', 'Part, m'), tr('Итого', 'Total'), for (var i = 0; i + 1 < fr.length; i++) lab(i)]);
    final wCol = math.max(64.0, _colW([for (final r in on) _dmShort(r.when)]));
    final head = Row(children: [
      _cell(tr('Часть, м', 'Part, m'), w: wPart, color: pal.muted, bold: true, align: TextAlign.left),
      for (final r in on) _cell(_dmShort(r.when), w: wCol, color: pal.muted, bold: true),
    ]);
    final body = <Widget>[];
    for (var i = 0; i + 1 < fr.length; i++) {
      body.add(Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: pal.muted.withOpacity(0.18), width: 0.5))),
        child: Row(children: [
          _cell(lab(i), w: wPart, align: TextAlign.left),
          for (var k = 0; k < on.length; k++)
            SizedBox(
              width: wCol,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(children: [
                  Text(_hms(parts[k][i].time),
                      style: TextStyle(fontSize: 12.5, fontWeight: on[k].ref ? FontWeight.w800 : FontWeight.w600, color: pal.text)),
                  Text(parts[k][i].hr > 0 ? '${parts[k][i].hr.round()}' : '—',
                      style: TextStyle(fontSize: 11.5, color: pal.hr)),
                ]),
              ),
            ),
        ]),
      ));
    }
    body.add(Container(
      decoration: BoxDecoration(border: Border(top: BorderSide(color: pal.muted.withOpacity(0.5), width: 1))),
      child: Row(children: [
        _cell(tr('Итого', 'Total'), w: wPart, bold: true, align: TextAlign.left),
        for (final r in on)
          SizedBox(
            width: wCol,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(children: [
                Text(_hms(r.stat.time), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: pal.text)),
                Text(r.stat.hr > 0 ? '${r.stat.hr.round()}' : '—', style: TextStyle(fontSize: 11.5, color: pal.hr)),
              ]),
            ),
          ),
      ]),
    ));
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      decoration: _deco,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('По частям', 'Part by part'),
            style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
        Text(tr('Время и средний пульс каждой части. Части равны по расстоянию; в каждой тренировке длина делится в тех же долях.',
                'Time and average heart rate of each part. The parts are equal in distance; every workout\'s length is divided in the same shares.'),
            style: TextStyle(fontSize: 11.5, color: pal.muted)),
        const SizedBox(height: 4),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Column(children: [head, ...body])),
      ]),
    );
  }
}

enum _Col { date, len, time, pace, hr, ef }

/// Sorting direction in a heading.
class _ArrowPainter extends CustomPainter {
  final bool up;
  final Color color;
  const _ArrowPainter({required this.up, required this.color});

  @override
  void paint(Canvas c, Size s) {
    const w = 8.0, h = 6.5;
    final x = s.width - w, y = (s.height - h) / 2;
    final p = up
        ? (Path()..moveTo(x, y + h)..lineTo(x + w, y + h)..lineTo(x + w / 2, y))
        : (Path()..moveTo(x, y)..lineTo(x + w, y)..lineTo(x + w / 2, y + h));
    c.drawPath(p..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter old) => old.up != up || old.color != color;
}

/// The reference stretch on a map (Lab: OpenStreetMap; Play: the licensed Esri map), fitted
/// to the stretch, not movable: the route, its start and its end.
class _SegMap extends StatelessWidget {
  final _Row r;
  final Palette pal;
  const _SegMap({required this.r, required this.pal});

  static const _key = String.fromEnvironment('ARCGIS_KEY');
  static const bool _esri = !isLab && _key != '';
  static const _esriBase =
      'https://static-map-tiles-api.arcgis.com/arcgis/rest/services/static-basemap-tiles-service/v1';

  @override
  Widget build(BuildContext context) {
    final t = r.tr;
    final pts = [for (var i = r.a0; i <= r.a1; i++) LatLng(t.lat[i], t.lon[i])];
    if (pts.length < 2) return CustomPaint(painter: _RoutePainter(t, r.a0, r.a1, pal));
    Widget dot(Color c) => Container(
          decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
        );
    return Stack(children: [
      FlutterMap(
        options: MapOptions(
          backgroundColor: pal.dark ? nightMapGround : const Color(0xFFE0E0E0),
          initialCameraFit: CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(24)),
          interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
        ),
        children: [
          _esri
              ? TileLayer(
                  urlTemplate: '$_esriBase/arcgis/outdoor/static/tile/{z}/{y}/{x}?token=$_key',
                  userAgentPackageName: 'app.runkee',
                  tileSize: 512,
                  zoomOffset: -1,
                  maxNativeZoom: 19,
                  tileBuilder: pal.dark ? nightTile : null,
                )
              : TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.workout.viewer',
                  maxNativeZoom: 19,
                  tileBuilder: pal.dark ? nightTile : null,
                ),
          PolylineLayer(polylines: [
            Polyline(points: pts, strokeWidth: 6, color: Colors.white),
            Polyline(points: pts, strokeWidth: 3.5, color: pal.pace),
          ]),
          MarkerLayer(markers: [
            Marker(point: pts.first, width: 14, height: 14, child: dot(const Color(0xFF2E7D32))),
            Marker(point: pts.last, width: 14, height: 14, child: dot(const Color(0xFFC62828))),
          ]),
        ],
      ),
      Positioned(
        right: 4,
        bottom: 2,
        child: Text(
          _esri ? 'Powered by Esri · Esri, TomTom, Garmin, © OpenStreetMap' : '© OpenStreetMap',
          style: TextStyle(fontSize: 9, color: pal.dark ? Colors.white70 : Colors.black54),
        ),
      ),
    ]);
  }
}

/// The reference stretch on a plain canvas (fallback): the route, its start and its end.
class _RoutePainter extends CustomPainter {
  final SegTrack t;
  final int a0, a1;
  final Palette pal;
  _RoutePainter(this.t, this.a0, this.a1, this.pal);

  @override
  void paint(Canvas c, Size size) {
    var minLa = 1e9, maxLa = -1e9, minLo = 1e9, maxLo = -1e9;
    for (var i = a0; i <= a1; i++) {
      minLa = math.min(minLa, t.lat[i]);
      maxLa = math.max(maxLa, t.lat[i]);
      minLo = math.min(minLo, t.lon[i]);
      maxLo = math.max(maxLo, t.lon[i]);
    }
    final kx = math.cos((minLa + maxLa) / 2 * math.pi / 180);
    final w = math.max(1e-6, (maxLo - minLo) * kx), h = math.max(1e-6, maxLa - minLa);
    const pad = 14.0;
    final sc = math.min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h);
    final ox = (size.width - w * sc) / 2, oy = (size.height - h * sc) / 2;
    Offset pt(int i) => Offset(ox + (t.lon[i] - minLo) * kx * sc, oy + (maxLa - t.lat[i]) * sc);
    final path = Path()..moveTo(pt(a0).dx, pt(a0).dy);
    for (var i = a0 + 1; i <= a1; i++) {
      final p = pt(i);
      path.lineTo(p.dx, p.dy);
    }
    c.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = pal.pace);
    c.drawCircle(pt(a0), 6, Paint()..color = const Color(0xFF2E7D32));
    c.drawCircle(pt(a1), 6, Paint()..color = const Color(0xFFC62828));
    c.drawCircle(
        pt(a0),
        6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white);
    c.drawCircle(
        pt(a1),
        6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _RoutePainter old) => old.t != t || old.a0 != a0 || old.a1 != a1 || old.pal != pal;
}
