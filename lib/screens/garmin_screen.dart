import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/garmin_client.dart';
import '../widgets/workout_chart.dart' show fmtHms, fmtKm;

/// Result of picking an activity: the downloaded file and its Garmin name.
class GarminPick {
  final String path;
  final String name;
  const GarminPick(this.path, this.name);
}

/// Sign in to Garmin Connect (unofficial) and pick an activity to open.
class GarminScreen extends StatefulWidget {
  const GarminScreen({super.key});

  @override
  State<GarminScreen> createState() => _GarminScreenState();
}

class _GarminScreenState extends State<GarminScreen> {
  static final _gc = GarminClient();

  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _code = TextEditingController();
  bool _busy = true;
  String? _error;
  String? _mfa; // MFA method when a code is required
  final List<GarminActivity> _items = [];
  bool _more = true;
  final Set<String> _cats = {'run'}; // empty = everything

  static const _catIcons = {
    'run': Icons.directions_run,
    'bike': Icons.directions_bike,
    'hike': Icons.hiking,
    'walk': Icons.directions_walk,
    'swim': Icons.pool,
    'other': Icons.fitness_center,
  };

  String _catName(String c) => switch (c) {
        'run' => tr('Бег', 'Running'),
        'bike' => tr('Велосипед', 'Cycling'),
        'hike' => tr('Хайкинг', 'Hiking'),
        'walk' => tr('Ходьба', 'Walking'),
        'swim' => tr('Плавание', 'Swimming'),
        _ => tr('Другое', 'Other'),
      };

  List<GarminActivity> get _shown =>
      _cats.isEmpty ? _items : _items.where((a) => _cats.contains(a.category)).toList();

  Palette get pal => Palette.of(Theme.of(context).brightness == Brightness.dark);

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _email.dispose();
    _pass.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    await _gc.restore();
    if (_gc.loggedIn) {
      await _load(reset: true);
    } else {
      setState(() => _busy = false);
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _login() => _run(() async {
        final m = await _gc.login(_email.text.trim(), _pass.text);
        _pass.clear();
        if (m != null) {
          _mfa = m;
          return;
        }
        await _loadInner(reset: true);
      });

  Future<void> _verify() => _run(() async {
        await _gc.verifyMfa(_code.text.trim(), _mfa ?? 'email');
        _mfa = null;
        _code.clear();
        await _loadInner(reset: true);
      });

  Future<void> _load({bool reset = false}) => _run(() => _loadInner(reset: reset));

  Future<void> _loadInner({bool reset = false}) async {
    if (reset) {
      _items.clear();
      _more = true;
    }
    // with a filter on, keep paging (max 5 pages) until something to show
    for (var page = 0; page < 5; page++) {
      final before = _shown.length;
      final got = await _gc.activities(start: _items.length, limit: 30);
      _items.addAll(got);
      _more = got.length == 30;
      if (!_more || _shown.length - before >= 10) break;
    }
  }

  Future<void> _open(GarminActivity a) => _run(() async {
        final dir = (await getTemporaryDirectory()).path;
        final path = await _gc.download(a, dir);
        if (mounted) Navigator.pop(context, GarminPick(path, a.name));
      });

  Future<void> _logout() async {
    await _gc.logout();
    setState(() => _items.clear());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.appBar,
        title: Text('Garmin Connect', style: TextStyle(color: pal.title, fontWeight: FontWeight.w800)),
        iconTheme: IconThemeData(color: pal.title),
        actions: [
          if (_gc.loggedIn)
            IconButton(
              tooltip: tr('Выйти', 'Sign out'),
              icon: Icon(Icons.logout, color: pal.title),
              onPressed: _busy ? null : _logout,
            ),
        ],
      ),
      body: Column(children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Container(
            width: double.infinity,
            color: Colors.red.withOpacity(0.12),
            padding: const EdgeInsets.all(10),
            child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ),
        Expanded(child: _gc.loggedIn ? _list() : (_mfa != null ? _mfaForm() : _loginForm())),
      ]),
    );
  }

  Widget _loginForm() {
    final st = TextStyle(color: pal.text);
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text(
          tr('Вход неофициальный, как у сторонних программ. Пароль не сохраняется — '
              'хранится только ключ входа. Garmin может в любой момент изменить вход.',
              'Unofficial sign-in, as third-party tools do. The password is not stored — '
              'only the sign-in key. Garmin may change the sign-in at any time.'),
          style: TextStyle(color: pal.muted, fontSize: 13)),
      const SizedBox(height: 16),
      TextField(
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.email],
        style: st,
        decoration: InputDecoration(labelText: 'E-mail', labelStyle: TextStyle(color: pal.muted)),
      ),
      TextField(
        controller: _pass,
        obscureText: true,
        autofillHints: const [AutofillHints.password],
        style: st,
        decoration: InputDecoration(
            labelText: tr('Пароль', 'Password'), labelStyle: TextStyle(color: pal.muted)),
        onSubmitted: (_) => _login(),
      ),
      const SizedBox(height: 20),
      FilledButton(onPressed: _busy ? null : _login, child: Text(tr('Войти', 'Sign in'))),
    ]);
  }

  Widget _mfaForm() {
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text(tr('Введи код подтверждения, который Garmin прислал ($_mfa).',
              'Enter the verification code Garmin sent ($_mfa).'),
          style: TextStyle(color: pal.text)),
      TextField(
        controller: _code,
        keyboardType: TextInputType.number,
        style: TextStyle(color: pal.text),
        decoration: InputDecoration(labelText: tr('Код', 'Code'), labelStyle: TextStyle(color: pal.muted)),
        onSubmitted: (_) => _verify(),
      ),
      const SizedBox(height: 20),
      FilledButton(onPressed: _busy ? null : _verify, child: Text(tr('Подтвердить', 'Verify'))),
    ]);
  }

  Widget _list() {
    final items = _shown;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        itemCount: items.length + 2,
        itemBuilder: (_, k) {
          if (k == 0) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Row(children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text(tr('Все', 'All')),
                    selected: _cats.isEmpty,
                    onSelected: (_) => setState(() => _cats.clear()),
                  ),
                ),
                for (final c in _catIcons.keys)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      avatar: Icon(_catIcons[c], size: 18),
                      label: Text(_catName(c)),
                      selected: _cats.contains(c),
                      onSelected: (v) => setState(() => v ? _cats.add(c) : _cats.remove(c)),
                    ),
                  ),
              ]),
            );
          }
          if (k == items.length + 1) {
            return _more
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _load(),
                      child: Text(tr('Загрузить ещё', 'Load more')),
                    ),
                  )
                : const SizedBox(height: 24);
          }
          final a = items[k - 1];
          final st = a.start;
          String two(int v) => v.toString().padLeft(2, '0');
          final date = st == null
              ? ''
              : '${two(st.day)}.${two(st.month)}.${st.year} ${two(st.hour)}:${two(st.minute)}';
          return ListTile(
            leading: Icon(_catIcons[a.category], color: pal.pace),
            title: Text(a.name.isEmpty ? a.type : a.name,
                style: TextStyle(color: pal.title, fontWeight: FontWeight.w700)),
            subtitle: Text(
                '$date · ${fmtKm(a.distanceM)} ${tr('км', 'km')} · ${fmtHms(a.durationS)}',
                style: TextStyle(color: pal.muted)),
            trailing: Icon(Icons.download, color: pal.muted),
            onTap: _busy ? null : () => _open(a),
          );
        },
      ),
    );
  }
}
