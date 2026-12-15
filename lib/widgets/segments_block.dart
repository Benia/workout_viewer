import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/segments.dart';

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

/// "Common stretches" block of the Analysis tab: stretches of route that several workouts
/// of the chosen kind share, found by the GPS tracks. A tap opens the comparison.
class SegmentsBlock extends StatefulWidget {
  final List<FolderFile> files; // workouts of the chosen kind
  final String label; // the kind, for the heading
  final Palette pal;
  const SegmentsBlock({super.key, required this.files, required this.label, required this.pal});

  @override
  State<SegmentsBlock> createState() => _SegmentsBlockState();
}

class _SegmentsBlockState extends State<SegmentsBlock> {
  static final Map<String, (List<String>, List<SegRaw>)> _memo = {};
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
    setState(() {
      _busy = true;
      _done = 0;
      _total = use.length;
    });
    final paths = <String>[];
    for (final f in use) {
      if (!mounted || id != _gen) return;
      final p = await SegService.ensure(f);
      if (p != null) paths.add(p);
      if (!mounted || id != _gen) return;
      setState(() => _done++);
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
      } catch (_) {}
      found = segs;
      _memo[sig] = (paths, segs);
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
    final shown = _all ? _segs : _segs.take(12).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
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
        for (final s in shown)
          InkWell(
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => SegmentScreen(seg: s, paths: _paths, pal: pal))),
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
                        style: TextStyle(fontSize: 12, color: pal.muted)),
                  ]),
                ),
                Icon(Icons.chevron_right, color: pal.muted),
              ]),
            ),
          ),
        if (!_all && _segs.length > shown.length)
          TextButton(
              onPressed: () => setState(() => _all = true),
              child: Text('${tr('Показать все', 'Show all')}: ${_segs.length}')),
      ]),
    );
  }
}

/// One common stretch: the map, the workouts side by side, the parts.
class SegmentScreen extends StatefulWidget {
  final SegRaw seg;
  final List<String> paths;
  final Palette pal;
  const SegmentScreen({super.key, required this.seg, required this.paths, required this.pal});

  @override
  State<SegmentScreen> createState() => _SegmentScreenState();
}

class _Row {
  final SegTrack tr;
  final int a0, a1;
  final bool ref;
  final SegStat stat;
  _Row(this.tr, this.a0, this.a1, this.ref, this.stat);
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
      final t = await SegService.load(widget.paths[s.t[i]]);
      if (t == null || s.a1[i] >= t.n) continue;
      rows.add(_Row(t, s.a0[i], s.a1[i], i == 0, segStat(t, s.a0[i], s.a1[i])));
    }
    rows.sort((a, b) => b.tr.startMs.compareTo(a.tr.startMs));
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _ready = true;
    });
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
          : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 24), children: [
              if (ref.isNotEmpty) _mapCard(ref.first),
              _workoutsCard(),
              _partsCard(),
            ]),
    );
  }

  BoxDecoration get _deco => BoxDecoration(
        color: pal.dark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.muted.withOpacity(0.18)),
      );

  Widget _mapCard(_Row r) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(10),
        decoration: _deco,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            height: 170,
            width: double.infinity,
            child: CustomPaint(painter: _RoutePainter(r.tr, r.a0, r.a1, pal)),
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
              style: TextStyle(fontSize: size, fontWeight: bold ? FontWeight.w800 : FontWeight.w400, color: color ?? pal.text)),
        ),
      );

  Widget _workoutsCard() {
    final refLen = widget.seg.refLen;
    var warn = false;
    final rows = <Widget>[
      Row(children: [
        SizedBox(width: 36),
        _cell(tr('Дата', 'Date'), w: 62, color: pal.muted, bold: true),
        _cell(tr('Длина', 'Length'), w: 58, color: pal.muted, bold: true),
        _cell(tr('Время', 'Time'), w: 52, color: pal.muted, bold: true),
        _cell(tr('Темп', 'Pace'), w: 50, color: pal.muted, bold: true),
        _cell(tr('Пульс', 'HR'), w: 46, color: pal.muted, bold: true),
        _cell(tr('Стоянки', 'Stops'), w: 58, color: pal.muted, bold: true),
      ]),
    ];
    for (final r in _rows) {
      final on = !_off.contains(r.id);
      final diff = (r.stat.dist - refLen).abs() / refLen > 0.03;
      if (diff) warn = true;
      final c = on ? pal.text : pal.muted;
      rows.add(InkWell(
        onTap: r.ref ? null : () => _toggle(r),
        child: Row(children: [
          SizedBox(
            width: 36,
            child: Icon(r.ref || on ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 18, color: r.ref || on ? (pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32)) : pal.muted),
          ),
          _cell(_dm(r.when).substring(0, 5) + '.${r.when.year % 100}', w: 62, bold: r.ref, color: c),
          _cell('${r.stat.dist.round()}${diff ? ' ⚠' : ''}', w: 58, bold: r.ref, color: diff ? const Color(0xFFE08A00) : c),
          _cell(_hms(r.stat.time), w: 52, bold: r.ref, color: c),
          _cell(_hms(r.stat.pace), w: 50, bold: r.ref, color: c),
          _cell(r.stat.hr > 0 ? '${r.stat.hr.round()}' : '—', w: 46, bold: r.ref, color: c),
          _cell(r.stat.stops >= 5 ? '${r.stat.stops.round()} ${tr('с', 's')}' : '—', w: 58, bold: r.ref, color: c),
        ]),
      ));
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      decoration: _deco,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Тренировки на участке', 'Workouts on the stretch'),
            style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
        const SizedBox(height: 4),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Column(children: rows)),
        const SizedBox(height: 6),
        Text(
            tr('● — в сравнении (нажми, чтобы убрать). Жирная строка — эталон. Стоянки — время на месте или шагом медленнее 2,5 км/ч.',
                '● — in the comparison (tap to leave out). The bold row is the reference. Stops — time standing or slower than 2.5 km/h.'),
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
    final head = Row(children: [
      _cell(tr('Часть, м', 'Part, m'), w: 86, color: pal.muted, bold: true, align: TextAlign.left),
      for (final r in on) _cell(_dmShort(r.when), w: 64, color: pal.muted, bold: true),
    ]);
    final body = <Widget>[];
    for (var i = 0; i + 1 < fr.length; i++) {
      body.add(Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: pal.muted.withOpacity(0.18), width: 0.5))),
        child: Row(children: [
          _cell(lab(i), w: 86, align: TextAlign.left),
          for (var k = 0; k < on.length; k++)
            SizedBox(
              width: 64,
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
        _cell(tr('Итого', 'Total'), w: 86, bold: true, align: TextAlign.left),
        for (final r in on)
          SizedBox(
            width: 64,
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

/// The reference stretch on a plain canvas (no map tiles): the route, its start and its end.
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
