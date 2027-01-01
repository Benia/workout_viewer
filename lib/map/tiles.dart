import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../services/faults.dart';
import '../services/frame_meter.dart';
import 'ground.dart';

typedef TileId = (int z, int x, int y);

/// The data of the map from OpenFreeMap: kept on the phone, taken apart off the main thread.
class MapData extends ChangeNotifier {
  MapData._();
  static final MapData it = MapData._();

  static const deep = 14; // the data ends here; closer, it is drawn larger
  static const _index = 'https://tiles.openfreemap.org/planet';
  static const _agent = {'User-Agent': 'Runkee (Android; app.runkee)'};
  static const _days = 30; // a tile on the phone is good for so long

  final _tiles = <TileId, MapTile?>{}; // in the order of use; null: nothing there (the sea)
  final _busy = <TileId>{}, _queue = <TileId>[];
  final _again = <TileId, DateTime>{}; // after a failure: not before
  String? _url;
  Future<String>? _asking;
  Directory? _dir;

  /// The server (or the phone) has given at least one tile since the app started.
  bool get alive => _tiles.isNotEmpty;

  /// Tests: where the bytes come from instead of the net.
  @visibleForTesting
  static Future<Uint8List?> Function(TileId id)? bench;

  /// The tile, if it is here; if not, it is on its way and the listeners will hear.
  MapTile? tile(TileId id) {
    final n = 1 << id.$1;
    if (id.$3 < 0 || id.$3 >= n) return null;
    id = (id.$1, id.$2 % n, id.$3);
    if (_tiles.containsKey(id)) {
      final t = _tiles.remove(id);
      _tiles[id] = t;
      return t;
    }
    if (!_busy.contains(id) && !(_again[id]?.isAfter(DateTime.now()) ?? false)) {
      // the last one asked for is the one on the screen now: first in the queue
      _queue
        ..remove(id)
        ..add(id);
      if (_queue.length > 40) _queue.removeAt(0);
      _pump();
    }
    return null;
  }

  /// The person asks for the map once more: no waiting after the last failure.
  void retry() => _again.clear();

  bool has(TileId id) => _tiles.containsKey(id);

  void _pump() {
    while (_busy.length < 4 && _queue.isNotEmpty) {
      final id = _queue.removeLast();
      _busy.add(id);
      _load(id).then((t) {
        _tiles[id] = t;
        while (_tiles.length > 40) {
          _tiles.remove(_tiles.keys.first);
        }
        _again.remove(id);
      }, onError: (Object e) {
        Faults.add('map', e);
        _again[id] = DateTime.now().add(const Duration(seconds: 6));
        Timer(const Duration(seconds: 7), notifyListeners); // once more, if it is still on the screen
      }).whenComplete(() {
        _busy.remove(id);
        notifyListeners();
        _pump();
      });
    }
  }

  Future<MapTile?> _load(TileId id) async {
    final (z, x, y) = id;
    Uint8List? bytes;
    File? kept;
    if (bench case final b?) {
      bytes = await b(id);
    } else {
      kept = File('${(await _folder()).path}/$z-$x-$y');
      final ok = await kept.exists();
      if (ok && DateTime.now().difference(await kept.lastModified()).inDays < _days) {
        bytes = await kept.readAsBytes();
      } else {
        try {
          final url = (await _template()).replaceFirst('{z}', '$z').replaceFirst('{x}', '$x').replaceFirst('{y}', '$y');
          final r = await http.get(Uri.parse(url), headers: _agent).timeout(const Duration(seconds: 15));
          if (r.statusCode == 200) {
            bytes = r.bodyBytes;
            unawaited(kept.writeAsBytes(bytes).then((_) {}, onError: (_) {}));
          } else if (r.statusCode == 204 || r.statusCode == 404) {
            return null;
          } else {
            _url = null; // the address may have changed
            throw HttpException('${r.statusCode}');
          }
        } catch (_) {
          // no net: an old one is better than none
          if (!ok) rethrow;
          bytes = await kept.readAsBytes();
        }
      }
    }
    if (bytes == null || bytes.isEmpty) return null;
    final raw = bytes;
    return Isolate.run(() => MapTile(z, x, y, raw));
  }

  Future<String> _template() async => _url ??= await (_asking ??= () async {
        final kept = File('${(await _folder()).path}/index');
        if (await kept.exists() && DateTime.now().difference(await kept.lastModified()).inHours < 24) {
          return kept.readAsString();
        }
        final r = await http.get(Uri.parse(_index), headers: _agent).timeout(const Duration(seconds: 12));
        if (r.statusCode != 200) throw HttpException('${r.statusCode}');
        final u = ((jsonDecode(r.body) as Map)['tiles'] as List).first as String;
        await kept.writeAsString(u);
        return u;
      }()
          .whenComplete(() => _asking = null));

  Future<Directory> _folder() async => _dir ??= await () async {
        final d = Directory('${(await getTemporaryDirectory()).path}/map');
        await d.create(recursive: true);
        unawaited(_tidy(d));
        return d;
      }();

  /// No more than about 60 MB of tiles: the oldest go.
  static Future<void> _tidy(Directory d) async {
    try {
      final all = <(File, FileStat)>[];
      await for (final f in d.list()) {
        if (f is File) all.add((f, await f.stat()));
      }
      all.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var sum = 0;
      for (final (f, s) in all) {
        sum += s.size;
        if (sum > 60 << 20) await f.delete();
      }
    } catch (_) {}
  }
}

/// Which picture of a tile: night or day, with the houses lying on the ground or without them,
/// and the zoom whose widths the lines have (0: the tile's own; 3D has one for the whole picture).
typedef Look = (bool dark, bool houses, int style);

/// Ready pictures of the ground. One is drawn per frame, so that new tiles do not stop the movement;
/// until it is ready a larger or smaller picture of the same place stands in.
class MapPictures extends ChangeNotifier {
  MapPictures(this.density, this.most) {
    MapData.it.addListener(_told);
  }

  /// Dots of a picture per px of a tile (256 px).
  final double density;
  final int most; // pictures kept
  static const _part = 2500; // how much of a tile is drawn in one frame, in the units of [MapPen.work]
  final _img = <TileId, Map<Look, ui.Image>>{};
  final _use = <(TileId, Look)>{}; // in the order of use
  final _want = <(TileId, Look)>[];
  final _soon = <(TileId, Look)>[]; // not on the screen yet: drawn while the map stands
  final _held = <(TileId, Look)>{}; // the same with those ready already: kept longer than others
  bool _due = false, _gone = false, _moving = false, _fast = false;
  Timer? _rest;
  _Job? _job;

  /// The map has stood for a moment: there is time to draw.
  bool get still => _rest == null;

  void _told() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    MapData.it.removeListener(_told);
    for (final m in _img.values) {
      for (final i in m.values) {
        i.dispose();
      }
    }
    _img.clear();
    _job?.sofar?.dispose();
    _job = null;
    _rest?.cancel();
    super.dispose();
  }

  /// A new frame asks for its tiles anew: what is no longer on the screen is not drawn.
  /// [moving]: the map moves, every frame has to be in time. [fast]: so fast that a late frame is seen
  /// as a jerk, and a picture a little too large or too small is not seen: nothing is drawn then where
  /// one can stand in.
  void begin(bool moving, {bool fast = false}) {
    _moving = moving;
    _fast = fast;
    _want.clear();
    if (!moving) return;
    _soon.clear();
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 250), () {
      _rest = null;
      _told();
    });
  }

  /// The picture one size larger or the four one size smaller are there.
  bool _covered(TileId id, Look look) {
    final (z, x, y) = id;
    return some(id, look) != null ||
        some((z - 1, x >> 1, y >> 1), look) != null ||
        const [(0, 0), (1, 0), (0, 1), (1, 1)].every((q) => some((z + 1, x * 2 + q.$1, y * 2 + q.$2), look) != null);
  }

  bool has(TileId id, Look look) => _img[id]?.containsKey(look) ?? false;

  /// The map stands: these will be needed next, the nearest first. They are drawn when everything on
  /// the screen is ready, so that later the map moves over pictures that are there already.
  void soon(Iterable<TileId> ids, Look Function(TileId id) of) {
    _soon.clear();
    _held.clear();
    for (final id in ids) {
      final look = of(id);
      _held.add((id, look));
      if (has(id, look)) {
        _use
          ..remove((id, look))
          ..add((id, look));
      } else {
        _soon.add((id, look));
      }
    }
    if (_soon.isNotEmpty) _later();
  }

  ui.Image? find(TileId id, Look look) {
    final m = _img[id]?[look];
    if (m != null) {
      _use
        ..remove((id, look))
        ..add((id, look));
      return m;
    }
    _want.add((id, look));
    _later();
    return null;
  }

  /// Any picture of this tile in this light.
  ui.Image? some(TileId id, Look look) {
    final m = _img[id];
    if (m == null) return null;
    for (final e in m.entries) {
      if (e.key.$1 == look.$1) return e.value;
    }
    return null;
  }

  static TileId source(TileId id) {
    final vz = math.min(MapData.deep, id.$1 - 1).clamp(0, MapData.deep), n = 1 << (id.$1 - vz);
    return (vz, id.$2 ~/ n, id.$3 ~/ n);
  }

  /// One more frame, please: something has been left for it.
  void again() => SchedulerBinding.instance.addPostFrameCallback((_) => _told());

  void _later() {
    if (_due || _gone) return;
    _due = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _due = false;
      if (_gone) return;
      var job = _job;
      final ahead = _want.isEmpty && still;
      if (job != null && !(ahead ? _soon : _want).contains((job.id, job.look))) {
        job.sofar?.dispose(); // not on the screen any more
        job = _job = null;
      }
      if (job == null) {
        for (final (id, look) in ahead ? _soon : _want) {
          if (_fast && !ahead && _covered(id, look)) continue;
          final t = MapData.it.tile(source(id));
          if (t == null && !MapData.it.has(source(id))) continue; // on its way
          job = _job = _start(id, look, t);
          break;
        }
      }
      if (job == null) return;
      FrameMeter.mark();
      if (_go(job, _moving ? _part : ahead ? _part * 2 : _part * 4)) {
        _job = null;
        _keep(job.id, job.look, job.sofar!);
        if (ahead) {
          _soon.remove((job.id, job.look));
          if (_soon.isNotEmpty) _later();
        } else {
          notifyListeners();
        }
      } else {
        _later();
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _keep(TileId id, Look look, ui.Image img) {
    (_img[id] ??= {})[look] = img;
    _use.add((id, look));
    while (_use.length > most) {
      final (i, l) = _use.firstWhere((e) => !_held.contains(e), orElse: () => _use.first);
      _use.remove((i, l));
      final m = _img[i]!;
      m.remove(l)?.dispose();
      if (m.isEmpty) _img.remove(i);
    }
  }

  _Job _start(TileId id, Look look, MapTile? t) {
    final (z, x, y) = id;
    final (dark, houses, style) = look;
    final ink = MapInk(dark), pen = MapPen();
    if (t == null) return _Job(id, look, pen, (Canvas c) {}, const <void>[].iterator);
    final n = 1 << (z - t.z), k = 256.0 * n / 4096, u = 4096.0 / n;
    final seen = Rect.fromLTWH(x % n * u, y % n * u, u, u);
    final steps = t.steps(
        pen, ink, style == 0 ? z.toDouble() : style.toDouble(), style == 0 ? k : k * math.pow(2, style - z), seen,
        flatHouses: houses, trees: style == 0);
    return _Job(
        id,
        look,
        pen,
        (c) => c
          ..scale(k)
          ..translate(-seen.left, -seen.top),
        steps.iterator);
  }

  /// Draws the next part of the tile over what is there, [most] of work; true: ready.
  bool _go(_Job job, int most) {
    final px = (256 * density).round(), rec = ui.PictureRecorder(), c = Canvas(rec), was = job.sofar;
    if (was == null) {
      c.drawRect(Rect.fromLTWH(0, 0, px.toDouble(), px.toDouble()), Paint()..color = MapInk(job.look.$1)(MapInk.land));
    } else {
      c.drawImage(was, Offset.zero, Paint()..blendMode = BlendMode.src);
    }
    c.scale(px / 256);
    job.place(c);
    job.pen.c = c;
    // the iterator stops before an element: what it has drawn is whole
    var ready = false;
    do {
      ready = !job.steps.moveNext();
    } while (!ready && job.pen.work < most);
    job.pen.work = 0;
    final pic = rec.endRecording();
    job.sofar = pic.toImageSync(px, px);
    pic.dispose();
    was?.dispose();
    return ready;
  }
}

/// A tile being drawn.
class _Job {
  final TileId id;
  final Look look;
  final MapPen pen;
  final void Function(Canvas c) place;
  final Iterator<void> steps;
  ui.Image? sofar;
  _Job(this.id, this.look, this.pen, this.place, this.steps);
}
