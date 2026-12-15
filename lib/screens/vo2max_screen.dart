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
import '../widgets/summary_view.dart' show SummaryCard;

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
  bool _scanning = false;
  int _done = 0, _total = 0;
  bool _stop = false;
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
    _stop = true;
    _valCtl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    _p = await Vo2Profile.load();
    if (_p.value != null) _valCtl.text = _f1(_p.value!);
    if (!mounted) return;
    setState(() => _ready = true);
    _scan();
  }

  Future<void> _scan() async {
    if (FolderStore.uri == null) return;
    setState(() {
      _scanning = true;
      _done = 0;
      _total = 0;
    });
    List<VoPoint> h = [];
    try {
      h = await Vo2History.scan(
        onProgress: (d, t) {
          if (!mounted) return;
          if (d == t || d % 5 == 0) {
            setState(() {
              _done = d;
              _total = t;
            });
          }
        },
        stop: () => _stop,
      );
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hist = h;
      _scanning = false;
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
            content: SwitchListTile(
              contentPadding: EdgeInsets.zero,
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
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 24), children: _content(pal)),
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
      _norms(pal, age),
    ];
  }

  Widget _card(Palette pal, {required Widget child}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: pal.dark ? const Color(0xFF262626) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: pal.muted.withOpacity(0.18)),
        ),
        child: child,
      );

  Widget _inputs(Palette pal) {
    final years = DateTime.now().year;
    final last = _hist.isNotEmpty ? _hist.last : null;
    return SummaryCard(pal: pal, icon: Icons.person_outline, title: tr('Данные', 'Your data'), children: [
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: true, label: Text(tr('Мужчина', 'Man'))),
            ButtonSegment(value: false, label: Text(tr('Женщина', 'Woman'))),
          ],
          selected: {_p.male},
          onSelectionChanged: (s) {
            _p.male = s.first;
            _changed();
          },
        ),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: Text(tr('Дата рождения (месяц и год)', 'Date of birth (month and year)'),
              style: TextStyle(color: pal.text, fontSize: 13.5)),
        ),
        DropdownButton<int>(
          value: _p.birthMonth,
          hint: Text(tr('мес.', 'mo.')),
          items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(m.toString().padLeft(2, '0')))],
          onChanged: (m) {
            _p.birthMonth = m;
            _changed();
          },
        ),
        const SizedBox(width: 8),
        DropdownButton<int>(
          value: _p.birthYear,
          hint: Text(tr('год', 'year')),
          items: [for (var y = years - 12; y >= years - 95; y--) DropdownMenuItem(value: y, child: Text('$y'))],
          onChanged: (y) {
            _p.birthYear = y;
            _changed();
          },
        ),
      ]),
      const SizedBox(height: 6),
      TextField(
        controller: _valCtl,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: tr('VO₂max с часов', 'VO₂max from your watch'),
          suffixText: tr('мл/кг/мин', 'ml/kg/min'),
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
      if (last != null && _p.value != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              _p.value = null;
              _valCtl.text = _f1(last.v);
              _changed();
            },
            child: Text('${tr('Брать из последней пробежки', 'Take from the last run')}: ${_f1(last.v)} · ${_dmy(last.t)}'),
          ),
        )
      else if (last != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${tr('Из последней пробежки', 'From the last run')}: ${_f1(last.v)} · ${_dmy(last.t)}',
              style: TextStyle(fontSize: 12, color: pal.muted)),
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
                Text(tr('из 100', 'of 100'), style: TextStyle(fontSize: 12, color: pal.muted)),
              ]),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(20)),
            child: Text(tr(cat.ru, cat.en),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
          ),
          const SizedBox(height: 10),
          Text('VO₂max ${_f1(v)}',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: pal.title)),
          const SizedBox(height: 2),
          Text(
            '${tr('Сверстники', 'Peers')}: $who${showAge ? ', ${tr('возраст', 'age')} ${age.floor()}' : ''}',
            style: TextStyle(fontSize: 12.5, color: pal.muted),
          ),
          const SizedBox(height: 8),
          if (goal != null)
            Text(
              tr('До «{c}»: VO₂max от {v} (сейчас {n})', 'To reach “{c}”: VO₂max from {v} (now {n})')
                  .replaceAll('{c}', tr(goal.$1.ru, goal.$1.en))
                  .replaceAll('{v}', _f1(goal.$2))
                  .replaceAll('{n}', _f1(v)),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: pal.text),
            )
          else
            Text(tr('Это высшая ступень шкалы.', 'This is the top step of the scale.'),
                textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: pal.text)),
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
          Text(t, style: TextStyle(fontSize: 12, color: pal.muted)),
        ]);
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
              style: TextStyle(fontSize: 12, color: pal.muted)),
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
            LayoutBuilder(builder: (ctx, bc) {
              final size = Size(bc.maxWidth, 210);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) {
                  final g = _HistPainter(pts, pal, cV, cS, null);
                  setState(() => _sel = g.nearest(size, d.localPosition.dx));
                },
                child: CustomPaint(size: size, painter: _HistPainter(pts, pal, cV, cS, _sel)),
              );
            }),
            const SizedBox(height: 4),
            Text(
              _sel != null && _sel! < pts.length
                  ? '${_dmy(pts[_sel!].t)} · VO₂max ${_f1(pts[_sel!].v)} · ${tr('оценка', 'score')} ${pts[_sel!].s}'
                  : tr('Нажми на точку: дата, значение, оценка.', 'Tap a point: date, value, score.'),
              style: TextStyle(fontSize: 12.5, color: pal.text),
            ),
          ],
          if (_scanning)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text('${tr('Читаю тренировки', 'Reading workouts')}: $_done/$_total',
                    style: TextStyle(fontSize: 12, color: pal.muted)),
              ]),
            ),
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
      Text(line, style: TextStyle(color: pal.text, fontSize: 13.5)),
      const SizedBox(height: 10),
      Text(tr('Если бы мне было…', 'If I were…'), style: TextStyle(color: pal.title, fontWeight: FontWeight.w700)),
      Row(children: [
        SizedBox(width: 34, child: Text('${a0.round()}', style: TextStyle(fontWeight: FontWeight.w800, color: pal.title, fontSize: 16))),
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
          child: Text(tr(cat2.ru, cat2.en), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 10),
        Text('${tr('оценка', 'score')} $sc2', style: TextStyle(color: pal.text, fontWeight: FontWeight.w700)),
      ]),
    ]);
  }

  Widget _scale(Palette pal, List<double> th) {
    final rows = <(Vo2Cat, String)>[
      (Vo2Calc.cats[4], '${_f1(th[3])} +'),
      (Vo2Calc.cats[3], '${_f1(th[2])} – ${_f1(th[3] - 0.1)}'),
      (Vo2Calc.cats[2], '${_f1(th[1])} – ${_f1(th[2] - 0.1)}'),
      (Vo2Calc.cats[1], '${_f1(th[0])} – ${_f1(th[1] - 0.1)}'),
      (Vo2Calc.cats[0], '< ${_f1(th[0])}'),
    ];
    return SummaryCard(pal: pal, icon: Icons.stacked_bar_chart, title: tr('Шкала оценок', 'Scale'), children: [
      Text(tr('VO₂max для твоего пола и возраста', 'VO₂max for your sex and age'),
          style: TextStyle(fontSize: 12, color: pal.muted)),
      const SizedBox(height: 6),
      for (final r in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: Color(r.$1.color), shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(child: Text(tr(r.$1.ru, r.$1.en), style: TextStyle(color: pal.text, fontWeight: FontWeight.w700))),
            SizedBox(width: 62, child: Text('${r.$1.from}–${r.$1.to}', style: TextStyle(color: pal.muted))),
            SizedBox(width: 96, child: Text(r.$2, textAlign: TextAlign.right, style: TextStyle(color: pal.text))),
          ]),
        ),
    ]);
  }

  Widget _tile(Palette pal, IconData icon, String title, List<Widget> children) => _card(
        pal,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 14),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            leading: Icon(icon, size: 18, color: pal.pace),
            title: Text(title, style: TextStyle(color: pal.title, fontWeight: FontWeight.w800, fontSize: 15)),
            children: children,
          ),
        ),
      );

  Widget _how(Palette pal) {
    Widget para(String ru, String en) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(tr(ru, en), style: TextStyle(fontSize: 13.5, color: pal.text, height: 1.35)),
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

  Widget _norms(Palette pal, double age) {
    final t = Vo2Calc.table(_p.male);
    var bi = ((age - 20) / 10).floor();
    if (bi < 0) bi = 0;
    if (bi > 5) bi = 5;
    Widget cell(String s, {bool head = false, bool hi = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
          child: Text(s,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: head || hi ? FontWeight.w800 : FontWeight.w400,
                  color: head ? pal.muted : pal.text)),
        );
    return _tile(pal, Icons.table_chart_outlined, tr('Таблица норм по десятилетиям', 'Norms by decade'), [
      Text(
          tr('VO₂max, при котором оценка равна 40, 60, 80 и 95 (по десятилетиям, как в обычных таблицах).',
              'The VO₂max at which the score is 40, 60, 80 and 95 (by decade, as in the usual tables).'),
          style: TextStyle(fontSize: 12, color: pal.muted)),
      const SizedBox(height: 6),
      Table(children: [
        TableRow(children: [cell(tr('Возраст', 'Age'), head: true), cell('40', head: true), cell('60', head: true), cell('80', head: true), cell('95', head: true)]),
        for (var i = 0; i < 6; i++)
          TableRow(
            decoration: i == bi ? BoxDecoration(color: pal.pace.withOpacity(0.12)) : null,
            children: [
              cell(Vo2Calc.bandNames[i], hi: i == bi),
              for (var j = 0; j < 4; j++) cell(_f1(t[i][j]), hi: i == bi),
            ],
          ),
      ]),
    ]);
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
  _HistPainter(this.pts, this.pal, this.cV, this.cS, this.sel);

  static const left = 38.0, right = 28.0, top = 8.0, bottom = 20.0;

  Rect _plot(Size s) => Rect.fromLTRB(left, top, s.width - right, s.height - bottom);

  double _x(Rect r, int i) {
    final t0 = pts.first.t.millisecondsSinceEpoch, t1 = pts.last.t.millisecondsSinceEpoch;
    if (t1 <= t0) return r.center.dx;
    final padX = 8.0;
    return r.left + padX + (r.width - 2 * padX) * (pts[i].t.millisecondsSinceEpoch - t0) / (t1 - t0);
  }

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
      text: TextSpan(text: s, style: TextStyle(fontSize: 10, color: pal.muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = right ? -tp.width : (centre ? -tp.width / 2 : 0.0);
    tp.paint(c, at.translate(dx, -tp.height / 2));
  }

  void _dashed(Canvas c, Path path, Paint paint) {
    const pat = [8.0, 3.0, 2.0, 3.0];
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      var i = 0;
      while (d < m.length) {
        final len = pat[i % 4];
        if (i % 2 == 0) c.drawPath(m.extractPath(d, math.min(d + len, m.length)), paint);
        d += len;
        i++;
      }
    }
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
    // dates: first, middle, last
    final labelIdx = pts.length > 2 ? [0, pts.length ~/ 2, pts.length - 1] : [0, pts.length - 1];
    for (final i in labelIdx) {
      final d = pts[i].t;
      String two(int v) => v.toString().padLeft(2, '0');
      _text(c, '${two(d.day)}.${two(d.month)}', Offset(_x(r, i), r.bottom + 10), centre: true);
    }
    if (sel != null && sel! < pts.length) {
      final x = _x(r, sel!);
      c.drawLine(Offset(x, r.top), Offset(x, r.bottom), Paint()..color = pal.muted.withOpacity(0.6)..strokeWidth = 1);
    }
    final pV = Path(), pS = Path();
    for (var i = 0; i < pts.length; i++) {
      final x = _x(r, i);
      if (i == 0) {
        pV.moveTo(x, yV(pts[i].v));
        pS.moveTo(x, yS(pts[i].s.toDouble()));
      } else {
        pV.lineTo(x, yV(pts[i].v));
        pS.lineTo(x, yS(pts[i].s.toDouble()));
      }
    }
    c.drawPath(
        pV,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..color = cV);
    _dashed(
        c,
        pS,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = cS);
    final ring = Paint()..color = pal.dark ? const Color(0xFF262626) : Colors.white;
    for (var i = 0; i < pts.length; i++) {
      final x = _x(r, i);
      final big = i == sel;
      c.drawCircle(Offset(x, yV(pts[i].v)), (big ? 6.5 : 5), ring);
      c.drawCircle(Offset(x, yV(pts[i].v)), (big ? 4.5 : 3.5), Paint()..color = cV);
      // diamond for the score
      final cy = yS(pts[i].s.toDouble());
      final d = big ? 6.0 : 5.0;
      final dia = Path()
        ..moveTo(x, cy - d)
        ..lineTo(x + d, cy)
        ..lineTo(x, cy + d)
        ..lineTo(x - d, cy)
        ..close();
      c.drawPath(dia, ring);
      final d2 = d - 1.6;
      c.drawPath(
          Path()
            ..moveTo(x, cy - d2)
            ..lineTo(x + d2, cy)
            ..lineTo(x, cy + d2)
            ..lineTo(x - d2, cy)
            ..close(),
          Paint()..color = cS);
    }
  }

  @override
  bool shouldRepaint(covariant _HistPainter old) => old.pts != pts || old.sel != sel || old.pal != pal;
}
