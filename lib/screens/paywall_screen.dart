import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/premium.dart';
import '../widgets/vol.dart';

/// Opens the Premium screen when [Premium.pro] is off. Returns true when Premium is on afterwards.
/// Runkee Lab is always on, so nothing is shown there.
Future<bool> needPro(BuildContext context) async {
  if (Premium.pro.value) return true;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => const PaywallScreen()));
  return Premium.pro.value;
}

class PaywallScreen extends StatefulWidget {
  const PaywallScreen({super.key});

  @override
  State<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends State<PaywallScreen> {
  bool _busy = false;
  String _testerMsg = '';

  @override
  void initState() {
    super.initState();
    Premium.loadPlans();
    Premium.pro.addListener(_onPro);
  }

  @override
  void dispose() {
    Premium.pro.removeListener(_onPro);
    super.dispose();
  }

  void _onPro() {
    if (Premium.pro.value && mounted) Navigator.pop(context);
  }

  List<String> get _features => [
        tr('Бегущий человечек и воспроизведение', 'Running figure and playback'),
        tr('Спутник и ось дистанции', 'Satellite map and distance axis'),
        tr('3D-карта с домами', '3D map with buildings'),
        tr('Выбор участка и рабочие круги', 'Segment selection and working laps'),
        tr('Круги друг на друге', 'Loops over one another'),
        tr('Каденс, эффективность, мощность, высота', 'Cadence, efficiency, power, elevation'),
        tr('Анализ: сравнение тренировок', 'Analysis: comparing workouts'),
        tr('Погода', 'Weather'),
        tr('Последние тренировки, вся история папки и резервная копия', 'Recent workouts, the whole folder history and backup'),
        tr('Свои зоны пульса и темпа', 'Your own HR and pace zones'),
      ];

  Future<void> _tester() async {
    setState(() {
      _busy = true;
      _testerMsg = '';
    });
    final r = await Premium.tester();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _testerMsg = switch (r) {
        '' => tr('Premium открыт. Спасибо за тест!', 'Premium is on. Thank you for testing!'),
        'not_listed' => tr('Этого адреса нет в списке тестировщиков.', 'This address is not on the testers list.'),
        'devices' => tr('С этим адресом уже занято 2 телефона.', 'This address is already used on 2 phones.'),
        'expired' => tr('Срок подарка закончился.', 'The gift has ended.'),
        'cancelled' => '',
        'network' => tr('Нет связи или вход не удался.', 'No connection, or sign-in failed.'),
        _ => '${tr('Вход не удался. Код:', 'Sign-in failed. Code:')} ${r.replaceFirst('signin:', '')}',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
          flexibleSpace: const VolBar(),
          foregroundColor: Palette.of(cs.brightness == Brightness.dark).barText,
          title: const Text('Runkee Premium')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text(tr('Что открывает Premium', 'What Premium opens'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final f in _features)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.check, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(f)),
              ]),
            ),
          const SizedBox(height: 4),
          Text(
              tr('Бесплатно остаются: открыть файл, график пульса и темпа с зонами, таблица кругов, сводка тренировки, карта трека, темы оформления и ночная тема.',
                  'Free: opening a file, the HR and pace chart with zones, the lap table, the workout summary, the track map, the colour themes and the night theme.'),
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
          const SizedBox(height: 18),
          ValueListenableBuilder<List<ProductDetails>>(
            valueListenable: Premium.plans,
            builder: (_, plans, __) {
              if (plans.isEmpty) {
                return Text(
                    tr('Покупка сейчас недоступна. Бесплатная часть работает как обычно.',
                        'Buying is not available right now. The free part works as usual.'),
                    style: TextStyle(color: cs.onSurfaceVariant));
              }
              final sorted = [...plans]..sort((a, b) => Premium.rawPriceOf(a).compareTo(Premium.rawPriceOf(b)));
              return Column(children: [
                for (final d in sorted)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: VolButton(
                          // the trial line only when Google offers the trial to this user
                          '${Premium.hasTrial(d) ? '${tr('7 дней бесплатно, затем', '7 days free, then')} ' : ''}'
                          '${Premium.priceOf(d)} / '
                        '${Premium.planOf(d) == 'yearly' ? tr('год', 'year') : tr('месяц', 'month')}',
                        () => Premium.buy(d),
                        on: Premium.planOf(d) == 'yearly',
                        height: 56),
                  ),
              ]);
            },
          ),
          ValueListenableBuilder<String>(
            valueListenable: Premium.note,
            builder: (_, n, __) => n.isEmpty
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                        tr('Магазин сейчас недоступен. Бесплатная часть работает как обычно.',
                            'The store is not available right now. The free part works as usual.'),
                        style: TextStyle(color: cs.onSurfaceVariant)),
                  ),
          ),
          TextButton(
              onPressed: Premium.restore, child: Text(tr('Восстановить покупку', 'Restore purchase'))),
          const Divider(height: 28),
          OutlinedButton.icon(
            onPressed: _busy ? null : _tester,
            icon: const Icon(Icons.science_outlined),
            label: Text(tr('Я тестировщик', "I'm a tester")),
          ),
          if (_busy)
            const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
          if (_testerMsg.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 10), child: Text(_testerMsg)),
        ],
      ),
    );
  }
}
