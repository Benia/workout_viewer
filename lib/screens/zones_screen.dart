import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';
import '../models/workout_point.dart';
import '../services/settings_store.dart';
import '../widgets/vol.dart';

/// Zones: 3–7 heart-rate zones from the threshold HR, the max HR, the HR
/// reserve (Karvonen) or typed in; pace zones from the threshold pace; and
/// whether to use the zones the watch wrote into the file.
class ZonesScreen extends StatefulWidget {
  final HrZones initial;

  /// The open workout, for "take from the file".
  final WorkoutData? workout;
  const ZonesScreen({super.key, required this.initial, this.workout});

  @override
  State<ZonesScreen> createState() => _ZonesScreenState();
}

class _ZonesScreenState extends State<ZonesScreen> {
  late int _n = widget.initial.count;
  late String _method = widget.initial.method;
  late bool _useWatch = widget.initial.useWatch;
  late int _paceN = widget.initial.paceCount;

  // zones the watch had (from the open workout, or the last one that had them)
  late List<int> _wz = widget.workout?.watchZones ?? const [];
  late int? _wMax = widget.workout?.watchMax;
  late int? _wLthr = widget.workout?.watchLthr;
  late int? _wRest = widget.workout?.watchRest;

  late final _lthr = _ctl('${widget.initial.lthr}');
  late final _max = _ctl('${widget.initial.hrMax}');
  late final _rest = _ctl('${widget.initial.rest}');
  late final _ltPace = _ctl(_mmss(widget.initial.ltPaceSec));

  List<TextEditingController> _pct = [];
  List<TextEditingController> _bpm = [];
  List<TextEditingController> _pacePct = [];

  TextEditingController _ctl(String t) => TextEditingController(text: t)..addListener(_changed);
  void _changed() => setState(() {});

  static String _mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  static int? _parseMmss(String t) {
    final m = RegExp(r'^(\d{1,2})[:.,](\d{2})$').firstMatch(t.trim());
    if (m == null) return null;
    return int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!);
  }

  static String _num(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  @override
  void initState() {
    super.initState();
    final z = widget.initial;
    _setPct(z.method == 'manual' || z.pct.length != _n - 1 ? HrZones.presetFor(_methodOr('lthr'), _n) : z.pct);
    _setBpm(z.uppers.length == _n - 1 ? z.uppers : _evenBpm(_n));
    _setPacePct(z.pacePct.length == _paceN - 1 ? z.pacePct : HrZones.pacePresets[_paceN]!);
    // watch zones are in use: show them in the fields as soon as the screen opens
    if (_wz.length < 4) {
      SettingsStore.loadLastWatch().then((m) {
        if (m == null || !mounted) return;
        final zs = ((m['z'] as List?) ?? const []).map((e) => (e as num).toInt()).toList();
        if (zs.length < 4) return;
        setState(() {
          _wz = zs;
          _wMax = (m['max'] as num?)?.toInt();
          _wLthr = (m['lthr'] as num?)?.toInt();
          _wRest = (m['rest'] as num?)?.toInt();
        });
        if (_useWatch) _fromFile();
      });
    } else if (_useWatch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fromFile();
      });
    }
  }

  String _methodOr(String d) => _method == 'manual' ? d : _method;

  void _dispose(List<TextEditingController> l) {
    for (final c in l) {
      c.dispose();
    }
  }

  void _setPct(List<double> v) {
    _dispose(_pct);
    _pct = [for (final x in v) _ctl(_num(x))];
  }

  void _setBpm(List<int> v) {
    _dispose(_bpm);
    _bpm = [for (final x in v) _ctl('$x')];
  }

  void _setPacePct(List<double> v) {
    _dispose(_pacePct);
    _pacePct = [for (final x in v) _ctl(_num(x))];
  }

  List<int> _evenBpm(int n) {
    final lo = 100, hi = int.tryParse(_max.text) ?? 178;
    return [for (var k = 1; k < n; k++) lo + ((hi - lo) * k / n).round()];
  }

  @override
  void dispose() {
    for (final c in [_lthr, _max, _rest, _ltPace, ..._pct, ..._bpm, ..._pacePct]) {
      c.dispose();
    }
    super.dispose();
  }

  int get _lt => int.tryParse(_lthr.text) ?? 161;
  int get _mx => int.tryParse(_max.text) ?? 178;
  int get _rs => int.tryParse(_rest.text) ?? 47;

  /// Upper bounds in bpm as they stand on screen.
  List<int> get _uppers {
    if (_method == 'manual') return [for (final c in _bpm) int.tryParse(c.text) ?? 0];
    final p = [for (final c in _pct) double.tryParse(c.text.replaceAll(',', '.')) ?? 0];
    return HrZones.compute(_method, p, lthr: _lt, max: _mx, rest: _rs);
  }

  List<double> get _pacePctNow => [for (final c in _pacePct) double.tryParse(c.text.replaceAll(',', '.')) ?? 0];

  void _setN(int n) {
    setState(() {
      _n = n;
      _setPct(HrZones.presetFor(_methodOr('lthr'), n));
      _setBpm(_evenBpm(n));
    });
  }

  void _setMethod(String m) {
    setState(() {
      final keep = _uppers;
      _method = m;
      if (m == 'manual') {
        _setBpm(keep.length == _n - 1 ? keep : _evenBpm(_n));
      } else {
        _setPct(HrZones.presetFor(m, _n));
      }
    });
  }

  void _fromFile() {
    if (_wz.length < 4) return;
    final z = const HrZones().fromWatch(_wz, max: _wMax, lthr: _wLthr, rest: _wRest);
    setState(() {
      _method = 'manual';
      _n = z.count;
      _setBpm(z.uppers);
      _max.text = '${z.hrMax}';
      _lthr.text = '${z.lthr}';
      _rest.text = '${z.rest}';
    });
  }

  bool _warned = false;

  /// Saves on leaving the screen (no Save button). Wrong numbers: the message once, and
  /// the next way out leaves without saving.
  Future<void> _leave() async {
    final ok = await _save();
    if (!ok && _warned && mounted) Navigator.pop(context);
    _warned = !ok;
  }

  Future<bool> _save() async {
    final up = _uppers;
    for (var k = 1; k < up.length; k++) {
      if (up[k] <= up[k - 1]) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Границы зон должны расти снизу вверх.', 'Zone bounds must go up from zone to zone.'))));
        return false;
      }
    }
    final pace = _parseMmss(_ltPace.text);
    if (pace == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Пороговый темп в виде 5:21.', 'Threshold pace as 5:21.'))));
      return false;
    }
    final z = widget.initial.copyWith(
      count: _n,
      uppers: up,
      hrMax: _mx,
      method: _method,
      lthr: _lt,
      rest: _rs,
      pct: _method == 'manual' ? widget.initial.pct : [for (final c in _pct) double.tryParse(c.text.replaceAll(',', '.')) ?? 0],
      ltPaceSec: pace,
      paceCount: _paceN,
      pacePct: _pacePctNow,
      useWatch: _useWatch,
      source: 'mine',
    );
    await SettingsStore.saveZones(z);
    if (mounted) Navigator.pop(context, z);
    return true;
  }

  // ---- widgets ----------------------------------------------------------

  Widget _numField(String label, TextEditingController c, {bool time = false, double width = 92}) => SizedBox(
        width: width,
        child: TextField(
          controller: c,
          keyboardType: time ? TextInputType.datetime : const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(time ? r'[0-9:]' : r'[0-9.,]'))],
          decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
        ),
      );

  Widget _counter(int n, ValueChanged<int> f) => Wrap(spacing: 6, children: [
        for (var k = 3; k <= 7; k++)
          VolButton.chip('$k', () => f(k), on: n == k),
      ]);

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      );

  Widget _preview(List<String> rows) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.withOpacity(0.4)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final r in rows) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(r)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final up = _uppers;
    final hrRows = <String>[
      for (var k = 0; k < _n; k++)
        k == 0
            ? 'Z1  < ${up.isNotEmpty ? up[0] : '…'}'
            : k == _n - 1
                ? 'Z$_n  ≥ ${up.length >= k ? up[k - 1] : '…'}'
                : 'Z${k + 1}  ${up.length >= k ? up[k - 1] : '…'} – ${up.length > k ? up[k] : '…'}',
    ];
    final lt = _parseMmss(_ltPace.text);
    final pb = lt == null ? <int>[] : [for (final p in _pacePctNow) (lt * p / 100).round()];
    final paceRows = <String>[
      for (var k = 0; k < _paceN; k++)
        pb.length < _paceN - 1
            ? 'Z${k + 1}'
            : k == 0
                ? 'Z1  ${tr('медленнее', 'slower than')} ${_mmss(pb[0])}'
                : k == _paceN - 1
                    ? 'Z$_paceN  ${tr('быстрее', 'faster than')} ${_mmss(pb[k - 1])}'
                    : 'Z${k + 1}  ${_mmss(pb[k - 1])} – ${_mmss(pb[k])}',
    ];
    final hasWatch = _wz.length >= 4;
    final bar = Palette.of(Theme.of(context).brightness == Brightness.dark).barText;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
      appBar: AppBar(flexibleSpace: const VolBar(), foregroundColor: bar, title: Text(tr('Зоны', 'Zones'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          VolSwitchTile(
            value: _useWatch,
            onChanged: (v) {
              setState(() => _useWatch = v);
              if (v && _wz.length >= 4) _fromFile();
            },
            title: Text(tr('Зоны из часов, если они есть в файле', 'Zones from the watch when the file has them')),
            subtitle: Text(tr('Тренировка показывается в зонах, которые были на часах в тот день.',
                'A workout is shown in the zones the watch had that day.')),
          ),
          if (hasWatch)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _fromFile,
                icon: const Icon(Icons.watch_outlined),
                label: Text('${tr('Взять из этой тренировки', 'Take from this workout')}: ${_wz.join(' / ')}'),
              ),
            ),

          // ---- heart rate
          _section(tr('Пульс', 'Heart rate')),
          Text(tr('Число зон', 'Number of zones')),
          const SizedBox(height: 6),
          _counter(_n, _setN),
          const SizedBox(height: 12),
          Text(tr('Как считать', 'How to work them out')),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 8, children: [
            for (final (m, l) in [
              ('lthr', tr('По порогу LT2', 'By threshold LT2')),
              ('max', tr('От максимума', 'From max')),
              ('hrr', tr('Карвонен', 'Karvonen')),
              ('manual', tr('Вручную', 'Manually')),
            ])
              VolButton.chip(l, () => _setMethod(m), on: _method == m),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            if (_method == 'lthr') _numField(tr('Порог (LT)', 'Threshold (LT)'), _lthr),
            _numField(tr('Максимум', 'Max'), _max),
            if (_method == 'hrr') _numField(tr('Покой', 'Resting'), _rest),
          ]),
          const SizedBox(height: 12),
          Text(_method == 'manual'
              ? tr('Верхние границы зон, уд/мин', 'Zone upper bounds, bpm')
              : _method == 'hrr'
                  ? tr('Верхние границы, % резерва пульса', 'Upper bounds, % of HR reserve')
                  : _method == 'max'
                      ? tr('Верхние границы, % максимума', 'Upper bounds, % of max HR')
                      : tr('Верхние границы, % порога', 'Upper bounds, % of threshold HR')),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (var k = 0; k < _n - 1; k++)
              _numField('Z${k + 1}', _method == 'manual' ? _bpm[k] : _pct[k], width: 72),
          ]),
          _preview(hrRows),
          if (_method != 'manual')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                  _n == 3
                      ? tr('3 зоны — поляризованная модель.', '3 zones — the polarised model.')
                      : _n == 5
                          ? tr('5 зон — классическая схема.', '5 zones — the classic scheme.')
                          : _n == 7
                              ? tr('7 зон — по Фрилу.', '7 zones — after Friel.')
                              : tr('Границы можно поправить.', 'You can adjust the bounds.'),
                  style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
            ),

          // ---- pace
          _section(tr('Темп', 'Pace')),
          _numField(tr('Пороговый темп, мин/км', 'Threshold pace, min/km'), _ltPace, time: true, width: 170),
          const SizedBox(height: 12),
          Text(tr('Число зон', 'Number of zones')),
          const SizedBox(height: 6),
          _counter(_paceN, (n) => setState(() {
                _paceN = n;
                _setPacePct(HrZones.pacePresets[n]!);
              })),
          const SizedBox(height: 12),
          Text(tr('Границы, % порогового темпа (больше — медленнее)', 'Bounds, % of threshold pace (bigger = slower)')),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (var k = 0; k < _paceN - 1; k++) _numField('Z${k + 1}', _pacePct[k], width: 72),
          ]),
          _preview(paceRows),

          const SizedBox(height: 12),
        ],
      ),
    ));
  }
}
