import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/folder_store.dart';
import '../services/vo2max.dart';
import '../widgets/change_span.dart';
import '../widgets/zoom_pan.dart';
import '../widgets/vol.dart';
import '../widgets/summary_view.dart' show SummaryCard, blockDeco, blockGap, blockListPad;

String _f1(double v) => Lang.num(v.toStringAsFixed(1));

String _dmy(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year}';
}

/// "Assessment of the VO₂max level": where the figure of the watch stands among
/// people of the same sex and exact age; the history of the figure from the runs of the Tracks folder.
class Vo2maxScreen extends StatefulWidget {
  const Vo2maxScreen({super.key});

  @override
  State<Vo2maxScreen> createState() => _Vo2maxScreenState();
}

class _Vo2maxScreenState extends State<Vo2maxScreen> {
  static const _share = MethodChannel('runkee/share');

  Vo2Profile _p = Vo2Profile();
  List<VoPoint> _hist = [];
  bool _ready = false;
  int? _sel; // the tapped point of the history
  double? _ifAge; // the "what if I were …" slider
  bool _sharing = false, _shareAge = false;
  final _shot = GlobalKey();
  final _valCtl = TextEditingController();

  Palette get pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  double? get _v => _p.value ?? (_hist.isNotEmpty ? _hist.last.v : null);

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    Vo2History.state.removeListener(_onHistory);
    _valCtl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    // everything known is there at once; new workouts are read in the background since the
    // app started (Vo2History.refresh), this screen only listens
    _p = await Vo2Profile.load();
    await Vo2History.showKept();
    if (!mounted) return;
    if (_p.value != null) _valCtl.text = _f1(_p.value!);
    Vo2History.state.addListener(_onHistory);
    _onHistory();
    setState(() => _ready = true);
  }

  void _onHistory() {
    final h = Vo2History.state.value.points;
    if (!mounted || identical(h, _hist)) return;
    setState(() {
      // the tapped point stays the same day when new ones come in before it
      final at = _sel != null && _sel! < _hist.length ? _hist[_sel!].t : null;
      _hist = h;
      final k = at == null ? -1 : h.indexWhere((q) => q.t == at);
      _sel = k < 0 ? null : k;
      // a figure typed by hand is never replaced
      if (_p.value == null && h.isNotEmpty) _valCtl.text = _f1(h.last.v);
    });
  }

  void _changed() {
    setState(() {});
    _p.save();
  }

  /// Exact age today (null while the birth date is not given).
  double? get _age => _p.ageAt(DateTime.now());

  Future<void> _doShare() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        var showAge = _shareAge;
        return StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            title: Text(tr('Поделиться', 'Share')),
            content: VolSwitchTile(
              title: Text(tr('Показать возраст на картинке', 'Show the age on the picture')),
              value: showAge,
              onChanged: (v) => setD(() => showAge = v),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Отмена', 'Cancel'))),
              FilledButton(
                onPressed: () {
                  _shareAge = showAge;
                  Navigator.pop(ctx, true);
                },
                child: Text(tr('Поделиться', 'Share')),
              ),
            ],
          ),
        );
      },
    );
    if (ok != true || !mounted) return;
    setState(() => _sharing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final ro = _shot.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (ro == null) return;
      final img = await ro.toImage(pixelRatio: 3);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bd == null) return;
      final dir = Directory('${(await getTemporaryDirectory()).path}/share');
      await dir.create(recursive: true);
      final f = File('${dir.path}/runkee-vo2max.png');
      await f.writeAsBytes(bd.buffer.asUint8List());
      await _share.invokeMethod('image', {'path': f.path});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Не удалось поделиться.', 'Could not share.'))));
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = this.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar,
        flexibleSpace: const VolBar(),
        iconTheme: IconThemeData(color: pal.barText),
        title: Text(tr('Оценка уровня VO₂max', 'VO₂max level estimate'),
            style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800, fontSize: 18)),
        actions: [
          if (_ready && _p.hasBirth && _v != null)
            IconButton(
              tooltip: tr('Поделиться', 'Share'),
              icon: Icon(Icons.ios_share, color: pal.barText),
              onPressed: _doShare,
            ),
        ],
      ),
      body: !_ready
          ? const SizedBox.shrink() // a moment: only the kept figures are read
          : Column(children: [
              _UpdateStrip(pal: pal),
              Expanded(child: ListView(padding: blockListPad(24), children: _content(pal))),
            ]),
    );
  }

  List<Widget> _content(Palette pal) {
    final v = _v, age = _age;
    if (v == null || age == null || age <= 5) {
      return [
        _inputs(pal),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            tr('Укажи дату рождения и VO₂max — появится оценка. VO₂max берётся с часов, приложение его не измеряет.',
                'Enter your date of birth and VO₂max to see the estimate. The VO₂max comes from your watch; the app does not measure it.'),
            style: TextStyle(color: pal.muted),
          ),
        ),
      ];
    }
    final th = Vo2Calc.thresholds(_p.male, age);
    final sc = Vo2Calc.shown(Vo2Calc.score(v, th));
    return [
      _inputs(pal),
      RepaintBoundary(
        key: _shot,
        child: Container(
          color: pal.bg,
          padding: const EdgeInsets.all(2),
          child: Column(children: [
            _result(pal, v, age, th, sc),
            _history(pal),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('Runkee', style: TextStyle(fontSize: 11, color: pal.muted, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      _fitness(pal, v, age),
      _scale(pal, th),
      _how(pal),
    ];
  }

  Widget _card(Palette pal, {required Widget child}) => Container(
        margin: EdgeInsets.only(bottom: blockGap()),
        decoration: blockDeco(pal),
        child: child,
      );

  Widget _inputs(Palette pal) {
    final years = DateTime.now().year;
    final last = _hist.isNotEmpty ? _hist.last : null;
    return SummaryCard(pal: pal, icon: Icons.person_outline, title: tr('Данные', 'Your data'), children: [
      Row(children: [
        for (final male in [true, false]) ...[
          if (!male) const SizedBox(width: 8),
          Expanded(
            child: VolButton(male ? tr('Мужчина', 'Man') : tr('Женщина', 'Woman'), () {
              _p.male = male;
              _changed();
            }, on: _p.male == male, height: 40),
          ),
        ],
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: Text(tr('Дата рождения (месяц и год)', 'Date of birth (month and year)').replaceFirst(' (', '\n('),
              style: TextStyle(color: pal.text, fontSize: 15, height: 1.3)),
        ),
        SizedBox(
          width: 76,
          child: DropdownButton<int>(
            isExpanded: true,
            style: TextStyle(color: pal.text, fontSize: 15),
            value: _p.birthMonth,
            hint: Text(tr('мес.', 'mo.'), style: TextStyle(color: pal.text, fontSize: 15)),
            items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(m.toString().padLeft(2, '0')))],
            onChanged: (m) {
              _p.birthMonth = m;
              _changed();
            },
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 76,
          child: DropdownButton<int>(
            isExpanded: true,
            style: TextStyle(color: pal.text, fontSize: 15),
            value: _p.birthYear,
            hint: Text(tr('год', 'year'), style: TextStyle(color: pal.text, fontSize: 15)),
            items: [for (var y = years - 12; y >= years - 95; y--) DropdownMenuItem(value: y, child: Text('$y'))],
            onChanged: (y) {
              _p.birthYear = y;
              _changed();
            },
          ),
        ),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: Text(tr('VO₂max с часов', 'VO₂max from your watch'), style: TextStyle(color: pal.text, fontSize: 15, height: 1.3)),
        ),
        SizedBox(
          width: 162,
          child: TextField(
            controller: _valCtl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: TextStyle(color: pal.text, fontSize: 15),
            decoration: InputDecoration(
              suffixText: tr('мл/кг/мин', 'ml/kg/min'),
              suffixStyle: TextStyle(color: pal.muted, fontSize: 15),
              isDense: true,
            ),
            onChanged: (t) {
              final x = double.tryParse(t.replaceAll(',', '.'));
              if (x != null && x >= 10 && x <= 90) {
                _p.value = x;
                _changed();
              }
            },
          ),
        ),
      ]),
      if (last != null && _p.value != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              _p.value = null;
              _valCtl.text = _f1(last.v);
              _changed();
            },
            child: Text('${tr('Брать из последней пробежки', 'Take from the last run')}: ${_f1(last.v)} · ${_dmy(last.t)}', style: const TextStyle(fontSize: 13)),
          ),
        )
      else if (last != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${tr('Из последней пробежки', 'From the last run')}: ${_f1(last.v)} · ${_dmy(last.t)}',
              style: TextStyle(fontSize: 13, color: pal.muted)),
        ),
    ]);
  }

  Widget _result(Palette pal, double v, double age, List<double> th, int sc) {
    final cat = Vo2Calc.catOf(sc);
    final col = Color(cat.color);
    final goal = Vo2Calc.nextGoal(sc, th);
    final who = _p.male ? tr('мужчины', 'men') : tr('женщины', 'women');
    final showAge = !_sharing || _shareAge;
    return _card(
      pal,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(children: [
          SizedBox(
            width: 220,
            height: 210,
            child: Stack(alignment: Alignment.center, children: [
              CustomPaint(size: const Size(220, 210), painter: _GaugePainter(sc.toDouble(), pal)),
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text('$sc', style: TextStyle(fontSize: 52, fontWeight: FontWeight.w800, color: pal.title, height: 1)),
                Text(tr('из 100', 'of 100'), style: TextStyle(fontSize: 13, color: pal.muted)),
              ]),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(20)),
            child: Text(tr(cat.ru, cat.en),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
          ),
          const SizedBox(height: 10),
          Text('VO₂max ${_f1(v)}',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: pal.title)),
          const SizedBox(height: 2),
          Text(
            '${tr('Сверстники', 'Peers')}: $who${showAge ? ', ${tr('возраст', 'age')} ${age.floor()}' : ''}',
            style: TextStyle(fontSize: 13, color: pal.muted),
          ),
          const SizedBox(height: 8),
          if (goal != null)
            Text(
              tr('До «{c}»: VO₂max от {v} (сейчас {n})', 'To reach “{c}”: VO₂max from {v} (now {n})')
                  .replaceAll('{c}', tr(goal.$1.ru, goal.$1.en))
                  .replaceAll('{v}', _f1(goal.$2))
                  .replaceAll('{n}', _f1(v)),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, color: pal.text),
            )
          else
            Text(tr('Это высшая ступень шкалы.', 'This is the top step of the scale.'),
                textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: pal.text)),
        ]),
      ),
    );
  }

  List<_HP> _scored() {
    final out = <_HP>[];
    for (final q in _hist) {
      final a = _p.ageAt(q.t);
      if (a == null) continue;
      out.add(_HP(q.t, q.v, Vo2Calc.shown(Vo2Calc.score(q.v, Vo2Calc.thresholds(_p.male, a)))));
    }
    return out;
  }

  Widget _history(Palette pal) {
    final pts = _scored();
    final dark = pal.dark;
    final cV = pal.pace;
    final cS = dark ? const Color(0xFFE76624) : const Color(0xFFF47230);
    Widget sw(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 5),
          Text(t, style: TextStyle(fontSize: 13, color: pal.muted)),
        ]);
    void pick(Offset at, Size size, ZoomView v) {
      final k = _HistPainter(pts, pal, cV, cS, null, v).nearest(size, at.dx);
      if (k != _sel) setState(() => _sel = k);
    }

    return _card(
      pal,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.show_chart, size: 18, color: pal.pace),
            const SizedBox(width: 8),
            Text(tr('История', 'History'), style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
          ]),
          const SizedBox(height: 2),
          Text(tr('Только пробежки из папки Tracks', 'Runs from the Tracks folder only'),
              style: TextStyle(fontSize: 13, color: pal.muted)),
          const SizedBox(height: 8),
          if (pts.length < 2) ...[
            Text(
              FolderStore.uri == null
                  ? tr('Для истории нужна папка Runkee: значения берутся из пробежек в её папке Tracks.',
                      'The history needs the Runkee folder: the values come from the runs in its Tracks folder.')
                  : tr('Нужно две пробежки или больше, в которых часы записали VO₂max.',
                      'Two runs or more with a VO₂max written by the watch are needed.'),
              style: TextStyle(fontSize: 13, color: pal.muted),
            ),
          ] else ...[
            Wrap(spacing: 16, runSpacing: 4, children: [
              sw(cV, tr('VO₂max из файла', 'VO₂max from the file')),
              sw(cS, tr('Оценка 0–100', 'Score 0–100')),
            ]),
            const SizedBox(height: 6),
            // right above the chart: the hand does not cover it while a held finger goes along
            SizedBox(
              width: double.infinity,
              child: _sel != null && _sel! < pts.length
                  ? Text.rich(
                      TextSpan(style: TextStyle(fontSize: 13, color: pal.muted), children: [
                        TextSpan(text: '${_dmy(pts[_sel!].t)} · '),
                        TextSpan(
                            text: 'VO₂max ${_f1(pts[_sel!].v)}',
                            style: TextStyle(color: cV, fontWeight: FontWeight.w800)),
                        if (_sel! > 0) changeSpan(pts[_sel! - 1].v, pts[_sel!].v, pal),
                        const TextSpan(text: ' · '),
                        TextSpan(
                            text: '${tr('оценка', 'score')} ${pts[_sel!].s}',
                            style: TextStyle(color: cS, fontWeight: FontWeight.w800)),
                      ]),
                      textAlign: TextAlign.center,
                    )
                  : Text(tr('Нажми на точку: дата, значение, оценка.', 'Tap a point: date, value, score.'),
                      textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: pal.muted)),
            ),
            const SizedBox(height: 4),
            ZoomPan(
              height: 210,
              plotLeft: _HistPainter.left,
              plotRight: _HistPainter.right,
              maxZoom: math.max(4.0, pts.length / 6),
              onTap: pick,
              onScrub: pick,
              builder: (_, v) =>
                  CustomPaint(size: Size.infinite, painter: _HistPainter(pts, pal, cV, cS, _sel, v)),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _fitness(Palette pal, double v, double age) {
    final fa = Vo2Calc.fitnessAge(v, _p.male);
    final shown = fa.age.round();
    final String line;
    if (fa.lo) {
      line = tr('Твой VO₂max выше, чем у среднего человека в 20 лет.', 'Your VO₂max is above the average person of 20.');
    } else if (fa.hi) {
      line = tr('Твой VO₂max ниже, чем у среднего человека в 79 лет.', 'Your VO₂max is below the average person of 79.');
    } else {
      line = tr('VO₂max {v} — как у среднего человека в {a}.', 'A VO₂max of {v} is what the average person of {a} has.')
          .replaceAll('{v}', _f1(v))
          .replaceAll('{a}', '$shown');
    }
    final double a0 = (_ifAge ?? age.floorToDouble()).clamp(20, 79).toDouble();
    final sc2 = Vo2Calc.shown(Vo2Calc.score(v, Vo2Calc.thresholds(_p.male, a0)));
    final cat2 = Vo2Calc.catOf(sc2);
    return SummaryCard(pal: pal, icon: Icons.cake_outlined, title: tr('Возраст по форме', 'Age by fitness'), children: [
      Text(line, style: TextStyle(color: pal.text, fontSize: 15)),
      const SizedBox(height: 10),
      Text(tr('Если бы мне было…', 'If I were…'), style: TextStyle(color: pal.text, fontSize: 15)),
      Row(children: [
        SizedBox(width: 34, child: Text('${a0.round()}', style: TextStyle(fontWeight: FontWeight.w800, color: pal.title, fontSize: 15))),
        Expanded(
          child: Slider(
            min: 20,
            max: 79,
            divisions: 59,
            value: a0.clamp(20, 79).toDouble(),
            onChanged: (x) => setState(() => _ifAge = x),
          ),
        ),
      ]),
      Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(color: Color(cat2.color), borderRadius: BorderRadius.circular(12)),
          child: Text(tr(cat2.ru, cat2.en), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
        ),
        const SizedBox(width: 10),
        Text('${tr('оценка', 'score')} $sc2', style: TextStyle(color: pal.text, fontSize: 15)),
      ]),
    ]);
  }

  Widget _scale(Palette pal, List<double> th) {
    final rows = <(Vo2Cat, String)>[
      (Vo2Calc.cats[4], '${_f1(th[3])}+'),
      (Vo2Calc.cats[3], '${_f1(th[2])}-${_f1(th[3] - 0.1)}'),
      (Vo2Calc.cats[2], '${_f1(th[1])}-${_f1(th[2] - 0.1)}'),
      (Vo2Calc.cats[1], '${_f1(th[0])}-${_f1(th[1] - 0.1)}'),
      (Vo2Calc.cats[0], '<${_f1(th[0])}'),
    ];
    return SummaryCard(pal: pal, icon: Icons.stacked_bar_chart, title: tr('Шкала оценок', 'Scale'), children: [
      Text(tr('VO₂max для твоего пола и возраста', 'VO₂max for your sex and age'),
          style: TextStyle(fontSize: 13, color: pal.muted)),
      const SizedBox(height: 6),
      for (final r in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: Color(r.$1.color), shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(child: Text(tr(r.$1.ru, r.$1.en), style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800))),
            SizedBox(width: 72, child: Text('${r.$1.from}-${r.$1.to}', maxLines: 1, softWrap: false, style: TextStyle(color: pal.muted, fontSize: 15))),
            SizedBox(width: 90, child: Text(r.$2, textAlign: TextAlign.right, maxLines: 1, softWrap: false, style: TextStyle(color: pal.text, fontSize: 15))),
          ]),
        ),
    ]);
  }

  /// Scrolls [tile] up as soon as it has unfolded in full: while the page still grows there is
  /// nowhere to scroll to.
  Future<void> _bringUp(BuildContext tile) async {
    var was = -1.0, still = 0;
    for (var i = 0; i < 120 && still < 3; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!tile.mounted) return;
      final now = tile.size?.height ?? 0;
      still = now == was && i > 5 ? still + 1 : 0;
      was = now;
    }
    if (!tile.mounted) return;
    await Scrollable.ensureVisible(tile, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  Widget _tile(Palette pal, IconData icon, String title, List<Widget> children) => _card(
        pal,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: Builder(builder: (tile) => ExpansionTile(
            // it lies at the end of the page: the text that unfolds comes up onto the screen
            onExpansionChanged: (open) {
              if (open) _bringUp(tile);
            },
            tilePadding: const EdgeInsets.symmetric(horizontal: 14),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            leading: Icon(icon, size: 18, color: pal.pace),
            title: Text(title, style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
            children: children,
          )),
        ),
      );

  Widget _how(Palette pal) {
    Widget para(String ru, String en) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(tr(ru, en), style: TextStyle(fontSize: 15, color: pal.text, height: 1.35)),
        );
    return _tile(pal, Icons.help_outline, tr('Как это считается', 'How it is worked out'), [
      para(
          'Приложение не измеряет VO₂max. Оно берёт готовое число, которое посчитали ваши часы (например, Garmin), и показывает, насколько оно хорошо для вашего пола и возраста.',
          'The app does not measure VO₂max. It takes the finished figure your watch worked out (Garmin, for example) and shows how good it is for your sex and age.'),
      para(
          'Обычные таблицы (Cooper Institute, их же используют производители часов) делят возраст на широкие десятилетние полосы. Из-за этого человек в 50 лет и человек в 59 лет получают одну и ту же оценку: для 50-летнего она завышена, для 59-летнего занижена.',
          'The usual tables (Cooper Institute; watch makers use them too) split age into wide ten-year bands. So a person of 50 and a person of 59 get the same rating: too high for the 50-year-old, too low for the 59-year-old.'),
      para(
          'Здесь возраст учитывается плавно: пороги между соседними полосами пересчитываются по вашему точному возрасту. Для мужчины с VO₂max 40 таблица даёт в 50 и в 59 лет одинаковую оценку (64), а здесь: 57 в 50 лет, 72 в 59.',
          'Here age counts smoothly: the thresholds between neighbouring bands are recalculated for your exact age. For a man with a VO₂max of 40 the table gives the same rating (64) at 50 and at 59; here it is 57 at 50 and 72 at 59.'),
      para(
          'Оценка 0–100 показывает место среди сверстников: 50 примерно середина, 80 лучше большинства, 95 и выше топ. Это ориентир, а не медицинский показатель. Сама цифра VO₂max у часов тоже приблизительная.',
          'The score of 0–100 shows the place among peers: 50 is about the middle, 80 is better than most, 95 and above is the top. It is a guide, not a medical figure. The VO₂max figure of a watch is approximate too.'),
      para(
          'Garmin и Cooper Institute — названия их владельцев; приложение с ними не связано.',
          'Garmin and Cooper Institute are names of their owners; the app is not affiliated with them.'),
    ]);
  }
}

/// The line under the bar while new workouts are read: an hourglass, how far it got and a
/// bar; then "Data updated" for two seconds, and it folds away. Nothing is blocked.
class _UpdateStrip extends StatefulWidget {
  final Palette pal;
  const _UpdateStrip({required this.pal});

  @override
  State<_UpdateStrip> createState() => _UpdateStripState();
}

class _UpdateStripState extends State<_UpdateStrip> with SingleTickerProviderStateMixin {
  static const _amber = Color(0xFFFFA726);
  late final AnimationController _turn =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
  Timer? _hide;
  bool _wasBusy = false, _ready = false;

  @override
  void initState() {
    super.initState();
    Vo2History.state.addListener(_on);
    _on();
  }

  @override
  void dispose() {
    Vo2History.state.removeListener(_on);
    _hide?.cancel();
    _turn.dispose();
    super.dispose();
  }

  void _on() {
    final busy = Vo2History.state.value.busy;
    if (busy) {
      _hide?.cancel();
      _ready = false;
      if (!_turn.isAnimating) _turn.repeat();
    } else if (_wasBusy) {
      _turn.stop();
      _ready = true;
      _hide = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _ready = false);
      });
    }
    _wasBusy = busy;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final s = Vo2History.state.value;
    final Widget line;
    if (!s.busy && !_ready) {
      line = const SizedBox(width: double.infinity);
    } else {
      line = Container(
        color: Color.alphaBlend(Colors.black.withOpacity(0.14), pal.appBar),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              SizedBox(
                width: 56,
                child: s.busy
                    ? AnimatedBuilder(
                        animation: _turn,
                        // stands, then turns over
                        builder: (_, child) => Transform.rotate(
                            angle: math.pi * Curves.easeInOut.transform(((_turn.value - 0.6) / 0.4).clamp(0.0, 1.0)),
                            child: child),
                        child: const Icon(Icons.hourglass_top, size: 19, color: _amber),
                      )
                    : const Icon(Icons.check, size: 19, color: Color(0xFF66BB6A)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                    s.busy
                        ? tr('Обновляю данные: {n} из {m}', 'Updating: {n} of {m}')
                            .replaceAll('{n}', '${s.done}')
                            .replaceAll('{m}', '${s.total}')
                        : tr('Данные обновлены', 'Data updated'),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: pal.barText)),
              ),
            ]),
          ),
          SizedBox(
            height: 3,
            child: s.busy
                ? LinearProgressIndicator(
                    value: s.total == 0 ? 0 : s.done / s.total,
                    color: _amber,
                    backgroundColor: pal.barText.withOpacity(0.14))
                : null,
          ),
        ]),
      );
    }
    return AnimatedSize(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeInOut,
        alignment: Alignment.topCenter,
        child: line);
  }
}

class _HP {
  final DateTime t;
  final double v;
  final int s;
  const _HP(this.t, this.v, this.s);
}

/// The scale as an open ring: five coloured steps and a marker at the score.
class _GaugePainter extends CustomPainter {
  final double score;
  final Palette pal;
  _GaugePainter(this.score, this.pal);

  static double _ang(double s) => (-250 + 320 * s / 100) * math.pi / 180;

  @override
  void paint(Canvas c, Size size) {
    final ctr = Offset(size.width / 2, size.height / 2);
    const r = 92.0;
    final rect = Rect.fromCircle(center: ctr, radius: r);
    const bounds = [0.0, 40.0, 60.0, 80.0, 95.0, 100.0];
    const gap = 3 * math.pi / 180;
    for (var i = 0; i < 5; i++) {
      final a0 = _ang(bounds[i]) + gap / 2, a1 = _ang(bounds[i + 1]) - gap / 2;
      c.drawArc(
          rect,
          a0,
          a1 - a0,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 16
            ..color = Color(Vo2Calc.cats[i].color));
    }
    final a = _ang(score.clamp(0, 100).toDouble());
    final m = ctr + Offset(math.cos(a), math.sin(a)) * r;
    final cat = Vo2Calc.catOf(score.round());
    c.drawCircle(m, 12, Paint()..color = Colors.white);
    c.drawCircle(
        m,
        12,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..color = Color(cat.color));
  }

  @override
  bool shouldRepaint(covariant _GaugePainter old) => old.score != score || old.pal != pal;
}

/// Two lines over the dates: VO₂max from the files (left scale) and the score (right scale).
class _HistPainter extends CustomPainter {
  final List<_HP> pts;
  final Palette pal;
  final Color cV, cS;
  final int? sel;
  final ZoomView view;
  _HistPainter(this.pts, this.pal, this.cV, this.cS, this.sel, this.view);

  static const left = 40.0, right = 30.0, top = 8.0, bottom = 24.0;

  Rect _plot(Size s) => Rect.fromLTRB(left, top, s.width - right, s.height - bottom);

  double _x(Rect r, int i) {
    final t0 = pts.first.t.millisecondsSinceEpoch, t1 = pts.last.t.millisecondsSinceEpoch;
    if (t1 <= t0) return r.center.dx;
    return _at(r, (pts[i].t.millisecondsSinceEpoch - t0) / (t1 - t0));
  }

  /// Screen x of a share of the whole time, 8 px kept free at both ends.
  double _at(Rect r, double k) => view.x(r, (8 + (r.width - 16) * k) / r.width);

  int nearest(Size s, double dx) {
    final r = _plot(s);
    var best = 0;
    var bd = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final d = (dx - _x(r, i)).abs();
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    return best;
  }

  void _text(Canvas c, String s, Offset at, {bool right = false, bool centre = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: 12, color: pal.muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = right ? -tp.width : (centre ? -tp.width / 2 : 0.0);
    tp.paint(c, at.translate(dx, -tp.height / 2));
  }

  /// A smooth curve through the points (Catmull-Rom as cubic Béziers).
  static Path _smooth(List<Offset> p) {
    final path = Path();
    if (p.isEmpty) return path;
    path.moveTo(p.first.dx, p.first.dy);
    for (var i = 0; i + 1 < p.length; i++) {
      final p0 = i > 0 ? p[i - 1] : p[i];
      final p1 = p[i], p2 = p[i + 1];
      final p3 = i + 2 < p.length ? p[i + 2] : p2;
      final c1 = p1 + (p2 - p0) / 6;
      final c2 = p2 - (p3 - p1) / 6;
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }
    return path;
  }

  @override
  void paint(Canvas c, Size size) {
    final r = _plot(size);
    var vmin = pts.first.v, vmax = pts.first.v;
    var smin = pts.first.s.toDouble(), smax = pts.first.s.toDouble();
    for (final q in pts) {
      vmin = math.min(vmin, q.v);
      vmax = math.max(vmax, q.v);
      smin = math.min(smin, q.s.toDouble());
      smax = math.max(smax, q.s.toDouble());
    }
    var lo = (vmin - 0.3).floor(), hi = (vmax + 0.3).ceil();
    if (hi - lo < 2) hi = lo + 2;
    var n = hi - lo;
    var stepV = 1;
    if (n > 6) {
      stepV = 2;
      n = ((hi - lo) / 2).ceil();
      hi = lo + n * 2;
    }
    final rStep = math.max(1, ((smax - smin + 2) / n).ceil());
    final rLo = (smin - 1).floor();
    double yV(double v) => r.bottom - (v - lo) / (hi - lo) * r.height;
    double yS(double s) => r.bottom - (s - rLo) / (rStep * n) * r.height;
    final grid = Paint()
      ..color = pal.gridMin
      ..strokeWidth = 1;
    for (var k = 0; k <= n; k++) {
      final y = r.bottom - r.height * k / n;
      c.drawLine(Offset(r.left, y), Offset(r.right, y), grid);
      _text(c, _f1((lo + k * stepV).toDouble()), Offset(r.left - 4, y), right: true);
      _text(c, '${rLo + k * rStep}', Offset(r.right + 4, y));
    }
    // dates: the 1st of every month (thinned if the labels would touch)
    final t0 = pts.first.t.millisecondsSinceEpoch, t1 = pts.last.t.millisecondsSinceEpoch;
    final names = _months[Lang.code.value] ?? _months['en']!;
    final ms = <DateTime>[];
    var mdt = DateTime(pts.first.t.year, pts.first.t.month + 1, 1);
    while (mdt.millisecondsSinceEpoch <= t1) {
      ms.add(mdt);
      mdt = DateTime(mdt.year, mdt.month + 1, 1);
    }
    if (ms.isNotEmpty && t1 > t0) {
      final pxPerMonth = view.zoom * (r.width - 16) * 30.4 * 86400000 / (t1 - t0);
      final every = math.max(1, (36 / pxPerMonth).ceil());
      for (var k = 0; k < ms.length; k += every) {
        final x = _at(r, (ms[k].millisecondsSinceEpoch - t0) / (t1 - t0));
        if (x < r.left || x > r.right) continue;
        c.drawLine(Offset(x, r.bottom), Offset(x, r.bottom + 3), grid);
        _text(c, names[ms[k].month - 1], Offset(x, r.bottom + 13), centre: true);
      }
    }
    // what moves with the window stays inside the plot
    c.save();
    c.clipRect(Rect.fromLTRB(r.left - 1, r.top - 6, r.right + 1, r.bottom + 6));
    if (sel != null && sel! < pts.length) {
      final x = _x(r, sel!);
      c.drawLine(Offset(x, r.top), Offset(x, r.bottom), Paint()..color = pal.muted.withOpacity(0.6)..strokeWidth = 1);
    }
    final pV = _smooth([for (var i = 0; i < pts.length; i++) Offset(_x(r, i), yV(pts[i].v))]);
    final pS = _smooth([for (var i = 0; i < pts.length; i++) Offset(_x(r, i), yS(pts[i].s.toDouble()))]);
    c.drawPath(
        pV,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round
          ..color = cV);
    c.drawPath(
        pS,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round
          ..color = cS);
    for (var i = 0; i < pts.length; i++) {
      final x = _x(r, i);
      final rad = i == sel ? 4.5 : 1.8;
      c.drawCircle(Offset(x, yV(pts[i].v)), rad, Paint()..color = cV);
      c.drawCircle(Offset(x, yS(pts[i].s.toDouble())), rad, Paint()..color = cS);
    }
    c.restore();
  }

  static const _months = {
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

  @override
  bool shouldRepaint(covariant _HistPainter old) => old.pts != pts || old.sel != sel || old.pal != pal || old.view != view;
}
