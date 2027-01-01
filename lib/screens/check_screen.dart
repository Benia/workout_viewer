import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/faults.dart';
import '../services/folder_store.dart';
import '../services/self_check.dart';
import '../services/settings_store.dart';
import '../widgets/segments_block.dart';
import '../widgets/summary_view.dart' show SummaryCard, blockGap, blockListPad, summaryRow;
import '../widgets/vol.dart';

/// Lab: the check of every workout of the folder and the journal of failures.
class CheckScreen extends StatefulWidget {
  const CheckScreen({super.key});

  @override
  State<CheckScreen> createState() => _CheckScreenState();
}

class _CheckScreenState extends State<CheckScreen> {
  CheckReport? _report;
  String? _trouble;
  bool _busy = false;
  int _done = 0, _total = 0;

  Palette get pal => Palette.of(SettingsStore.darkMode.value);
  Color get _green => SettingsStore.darkMode.value ? const Color(0xFF81C784) : const Color(0xFF2E7D32);
  Color get _red => SettingsStore.darkMode.value ? const Color(0xFFFF8A80) : const Color(0xFFC62828);
  static const _amber = Color(0xFFE08A00);

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    await Faults.load();
    if (!mounted || _busy) return;
    if (FolderStore.uri == null) {
      setState(() => _trouble = tr('Папка с тренировками не выбрана.', 'The workouts folder is not chosen.'));
      return;
    }
    setState(() {
      _busy = true;
      _trouble = null;
      _report = null;
      _done = _total = 0;
    });
    CheckReport? r;
    String? trouble;
    final shown = Stopwatch()..start();
    try {
      r = await SelfCheck.run(
        stop: () => !mounted,
        on: (d, t) {
          _done = d;
          _total = t;
          if (mounted && (d == t || d == 0 || shown.elapsedMilliseconds >= 200)) {
            shown.reset();
            setState(() {});
          }
        },
      );
    } catch (e, s) {
      Faults.add('folder', e, s);
      trouble = '${tr('Проверка не закончена', 'The check was not finished')}: ${Faults.reason(e)}';
    }
    SegmentsBlock.forget(); // the stretches are looked for anew with what was put right
    if (!mounted) return;
    setState(() {
      _busy = false;
      _report = r;
      _trouble = trouble;
    });
  }

  Future<void> _share() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/share');
      await dir.create(recursive: true);
      final f = File('${dir.path}/runkee-check-${DateTime.now().toIso8601String().substring(0, 10)}.txt');
      await f.writeAsString(SelfCheck.text(_report));
      await const MethodChannel('runkee/share').invokeMethod('text', {'path': f.path});
    } catch (e) {
      Faults.add('share', e);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Не удалось поделиться.', 'Could not share.'))));
      }
    }
  }

  Widget _line(IconData icon, Color color, CheckNote n) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 18, color: color)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(n.title, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
              Text(n.text, style: TextStyle(color: pal.muted, fontSize: 12.5)),
            ]),
          ),
        ]),
      );

  Widget _fault(Fault f) {
    final d = DateTime.fromMillisecondsSinceEpoch(f.last);
    final at = '${SelfCheck.dayOf(f.last)} ${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 104,
            child: Text(at, maxLines: 1, softWrap: false, style: TextStyle(color: pal.muted, fontSize: 12.5))),
        Expanded(child: Text('${f.name}: ${f.why}', style: TextStyle(color: pal.text, fontSize: 13))),
        const SizedBox(width: 8),
        Text('×${f.n}', style: TextStyle(color: pal.muted, fontSize: 12.5, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _report, faults = Faults.all.reversed.take(20).toList();
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar,
        flexibleSpace: const VolBar(),
        iconTheme: IconThemeData(color: pal.barText),
        title: Text(tr('Самопроверка', 'Self-check'),
            style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800)),
      ),
      body: ListView(padding: blockListPad(12 + MediaQuery.paddingOf(context).bottom), children: [
        if (_busy)
          SummaryCard(pal: pal, icon: Icons.fact_check_outlined, title: tr('Проверяю тренировки', 'Checking the workouts'), children: [
            summaryRow(
                pal,
                _total > 0 && _done == _total ? tr('Сравниваю участки', 'Comparing the stretches') : tr('Проверено', 'Checked'),
                _total == 0 ? '' : '$_done ${tr('из', 'of')} $_total'),
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: LinearProgressIndicator(
                  value: _total == 0 || _done == _total ? null : _done / _total,
                  color: pal.pace,
                  backgroundColor: pal.text.withOpacity(0.12)),
            ),
          ]),
        if (_trouble != null)
          SummaryCard(pal: pal, icon: Icons.fact_check_outlined, title: tr('Самопроверка', 'Self-check'), children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(_trouble!, style: TextStyle(color: pal.text, fontSize: 14)),
            ),
          ]),
        if (r != null) ...[
          SummaryCard(pal: pal, icon: Icons.fact_check_outlined, title: '${tr('Тренировок', 'Workouts')}: ${r.total}', children: [
            summaryRow(pal, tr('Всё в порядке', 'All right'), '${r.ok}', color: _green),
            summaryRow(pal, tr('Исправлено', 'Put right'), '${r.fixed}', color: r.fixed > 0 ? _green : pal.muted),
            summaryRow(pal, tr('Подозрительно', 'Doubtful'), '${r.odd}', color: r.odd > 0 ? _amber : pal.muted),
            summaryRow(pal, tr('Не читается', 'Cannot be read'), '${r.bad}', color: r.bad > 0 ? _red : pal.muted),
          ]),
          if (r.fixedNotes.isNotEmpty)
            SummaryCard(pal: pal, icon: Icons.build_outlined, title: tr('Исправлено', 'Put right'), children: [
              for (final n in r.fixedNotes) _line(Icons.check_circle, _green, n),
            ]),
          if (r.oddNotes.isNotEmpty)
            SummaryCard(pal: pal, icon: Icons.help_outline, title: tr('Подозрительно', 'Doubtful'), children: [
              for (final n in r.oddNotes) _line(Icons.error, _amber, n),
            ]),
          if (r.badNotes.isNotEmpty)
            SummaryCard(pal: pal, icon: Icons.block, title: tr('Не читается', 'Cannot be read'), children: [
              for (final n in r.badNotes) _line(Icons.cancel, _red, n),
            ]),
        ],
        if (!_busy)
          SummaryCard(pal: pal, icon: Icons.receipt_long_outlined, title: tr('Журнал сбоев', 'Journal of failures'), children: [
            if (faults.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(tr('Пусто', 'Empty'), style: TextStyle(color: pal.muted, fontSize: 13)),
              ),
            for (final f in faults) _fault(f),
            if (Faults.all.length > faults.length)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text('${tr('Раньше, в отчёте', 'Earlier ones, in the report')}: ${Faults.all.length - faults.length}',
                    style: TextStyle(color: pal.muted, fontSize: 12.5)),
              ),
          ]),
        if (!_busy)
          Row(children: [
            Expanded(child: VolButton(tr('Проверить снова', 'Check again'), _run)),
            SizedBox(width: blockGap()),
            Expanded(child: VolButton(tr('Поделиться', 'Share'), _share, on: true)),
          ]),
      ]),
    );
  }
}
