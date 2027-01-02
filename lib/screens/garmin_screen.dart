import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../models/palette.dart';
import '../services/faults.dart';
import '../services/folder_store.dart';
import '../services/garmin_client.dart';
import '../services/segments.dart' show sameWay;
import '../widgets/vol.dart';
import '../widgets/workout_chart.dart' show fmtHms, fmtKm;

/// Result of picking an activity: the downloaded file and its Garmin name.
class GarminPick {
  final String path;
  final String name;
  final FolderFile? file; // it is in the folder already: opened from there
  const GarminPick(this.path, this.name, [this.file]);
}

/// The files of the folder that are the workout [a]: the same minute of the start and the same way, or
/// the number of it in the name. The newest first.
List<FolderFile> filesOfActivity(GarminActivity a, List<FolderFile> files) {
  final at = a.start == null ? null : a.start!.millisecondsSinceEpoch ~/ 60000;
  double? km(String name) {
    final m = RegExp(r'· (\d+[.,]\d+) ').firstMatch(name);
    return m == null ? null : double.tryParse(m[1]!.replaceFirst(',', '.'));
  }

  return [
    for (final f in files)
      if (f.name.contains('${a.id}') ||
          at != null && FolderStore.minuteOf(f) == at && sameWay(km(f.name), a.distanceM / 1000))
        f
  ]..sort((x, y) => y.modified.compareTo(x.modified));
}

/// What is being downloaded into the folder: one after another, also after the list is closed.
class GarminQueue extends ChangeNotifier {
  final Future<String> Function(GarminActivity a) fetch;
  GarminQueue(this.fetch);

  final _wait = <(GarminActivity, bool, Future<String?> Function(String path, bool again))>[];
  int? now; // the one on the way
  bool _busy = false;
  Future<void> _last = Future.value();

  /// Said when one is over: what it is, the name of the file, the error.
  void Function(GarminActivity a, bool again, String? name, Object? error)? onDone;

  bool waits(int id) => _wait.any((e) => e.$1.id == id);

  /// One request at a time: a workout to be opened goes before the rest of the queue.
  Future<String> get(GarminActivity a) {
    final f = _last.then((_) => fetch(a));
    _last = f.then((_) {}, onError: (_) {});
    return f;
  }

  Future<void> add(GarminActivity a, bool again, Future<String?> Function(String path, bool again) keep) async {
    if (now == a.id || waits(a.id)) return;
    _wait.add((a, again, keep));
    notifyListeners();
    if (_busy) return;
    _busy = true;
    while (_wait.isNotEmpty) {
      final (b, more, put) = _wait.removeAt(0);
      now = b.id;
      notifyListeners();
      String? name;
      Object? error;
      try {
        name = await put(await get(b), more);
      } catch (e) {
        error = e;
        Faults.add('save', e);
      }
      now = null;
      onDone?.call(b, more, name, error);
      notifyListeners();
    }
    _busy = false;
  }
}

/// Sign in to Garmin Connect (unofficial) and pick an activity to open or to put into the folder.
class GarminScreen extends StatefulWidget {
  /// Puts a downloaded file into the folder; the name it has there, null: not saved. Without it the
  /// screen is there for signing in.
  final Future<String?> Function(String path, bool again)? keep;
  const GarminScreen({super.key, this.keep});

  @override
  State<GarminScreen> createState() => _GarminScreenState();
}

class _GarminScreenState extends State<GarminScreen> {
  static final _gc = GarminClient();
  static final _queue = GarminQueue((a) async => _gc.download(a, (await getTemporaryDirectory()).path));
  List<FolderFile> _files = const []; // of the folder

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
    _queue.addListener(_redraw);
    _queue.onDone = _done;
    _look();
    _init();
  }

  @override
  void dispose() {
    _queue.removeListener(_redraw);
    _queue.onDone = null;
    _email.dispose();
    _pass.dispose();
    _code.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _look() async {
    try {
      final l = await FolderStore.list();
      if (mounted) setState(() => _files = l);
    } catch (e) {
      Faults.add('folder', e);
    }
  }

  void _say(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _done(GarminActivity a, bool again, String? name, Object? error) async {
    if (error != null || name == null) {
      _say('${tr('Не скачалось', 'Not downloaded')}: ${_when(a)}');
      return;
    }
    if (again && _files.any((f) => f.name == name)) {
      _say(tr('На Garmin тот же файл, что в папке.', 'The file at Garmin is the same as in the folder.'));
    } else if (again) {
      _say(tr('Новый файл лежит рядом со старым.', 'The new file lies beside the old one.'));
    }
    await _look();
  }

  void _get(GarminActivity a, {bool again = false}) {
    if (FolderStore.uri == null) {
      _say(tr('Сначала выбери папку для тренировок.', 'Choose the workouts folder first.'));
      return;
    }
    if (again) HapticFeedback.vibrate();
    _queue.add(a, again, widget.keep!);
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
        final have = filesOfActivity(a, _files).firstOrNull;
        final path = have == null ? await _queue.get(a) : '';
        if (mounted) Navigator.pop(context, GarminPick(path, a.name, have));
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
        flexibleSpace: const VolBar(),
        title: Text('Garmin Connect', style: TextStyle(color: pal.barText, fontWeight: FontWeight.w800)),
        iconTheme: IconThemeData(color: pal.barText),
        actions: [
          if (_gc.loggedIn)
            IconButton(
              tooltip: tr('Выйти', 'Sign out'),
              icon: Icon(Icons.logout, color: pal.barText),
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
      Text('${tr('Введи код подтверждения, который прислал Garmin.', 'Enter the verification code Garmin sent.')} ($_mfa)',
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
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
              child: Row(children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: VolButton.chip(tr('Все', 'All'), () => setState(() => _cats.clear()), on: _cats.isEmpty),
                ),
                for (final c in _catIcons.keys)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: VolButton.chip(
                        _catName(c), () => setState(() => _cats.contains(c) ? _cats.remove(c) : _cats.add(c)),
                        on: _cats.contains(c)),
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
          return _row(a);
        },
      ),
    );
  }

  /// 28.12.26 15:37
  static String _when(GarminActivity a) {
    final t = a.start;
    if (t == null) return a.name;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)}.${two(t.year % 100)} ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _row(GarminActivity a) => InkWell(
        onTap: _busy ? null : () => _open(a),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: Row(children: [
            Icon(_catIcons[a.category], color: pal.pace),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name.isEmpty ? a.type : a.name,
                    style: TextStyle(color: pal.title, fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('${_when(a)} · ${fmtKm(a.distanceM)} ${tr('км', 'km')} · ${fmtHms(a.durationS)}',
                    maxLines: 1, softWrap: false, style: TextStyle(color: pal.muted, fontSize: 14)),
              ]),
            ),
            _mark(a),
          ]),
        ),
      );

  /// Into the folder; on the way; waits for its turn; there already (a long press: once more).
  Widget _mark(GarminActivity a) {
    if (widget.keep == null) return const SizedBox(width: 8);
    final Widget what;
    VoidCallback? tap, hold;
    String? name;
    if (_queue.now == a.id) {
      what = SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: pal.pace));
      tap = () {};
    } else if (_queue.waits(a.id)) {
      what = Icon(Icons.schedule, color: pal.muted);
      tap = () {};
    } else if (filesOfActivity(a, _files).isNotEmpty) {
      what = Icon(Icons.check_circle, color: pal.dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32));
      hold = () => _get(a, again: true);
      name = tr('Уже в папке', 'In the folder already');
    } else {
      what = Container(
          width: 36,
          height: 36,
          decoration: VolDeco.key(pal.dark).r(8),
          child: Icon(Icons.download, size: 22, color: pal.pace));
      tap = () => _get(a);
      name = tr('Скачать в папку', 'Download to the folder');
    }
    return Semantics(
      button: tap != null || hold != null,
      label: name,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap ?? (_busy ? null : () => _open(a)),
        onLongPress: hold,
        child: SizedBox(width: 48, height: 48, child: Center(child: what)),
      ),
    );
  }
}
