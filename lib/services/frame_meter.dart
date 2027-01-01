import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/scheduler.dart';

/// Lab only: how long the frames take on this very phone, by screen. Nothing is stored or sent.
class FrameMeter {
  static final _all = <String, List<(double, double)>>{};
  static String? place; // null: not measured
  static bool _on = false;

  static void start() {
    if (_on) return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback(_take);
  }

  // the frames in which a part of the map was drawn anew, and the next ones, by place: (all, late)
  static final _marked = <int>{}, _heavy = <String, (int, int)>{};

  /// This frame draws a part of a new picture of the map.
  static void mark() {
    if (!_on || place == null) return;
    final n = PlatformDispatcher.instance.frameData.frameNumber;
    if (n < 0) return;
    if (_marked.length > 2000) _marked.clear();
    _marked
      ..add(n)
      ..add(n + 1);
  }

  static void _take(List<FrameTiming> l) {
    final p = place;
    if (p == null) return;
    final to = _all[p] ??= [];
    for (final f in l) {
      final b = f.buildDuration.inMicroseconds / 1000, r = f.rasterDuration.inMicroseconds / 1000;
      to.add((b, r));
      if (_marked.remove(f.frameNumber)) {
        final (all, late) = _heavy[p] ?? (0, 0);
        final room = 1000 / PlatformDispatcher.instance.displays.first.refreshRate;
        _heavy[p] = (all + 1, late + (b > room || r > room ? 1 : 0));
      }
    }
    if (to.length > 4000) to.removeRange(0, to.length - 4000);
  }

  static void clear() {
    _all.clear();
    _heavy.clear();
  }

  static double _at(List<double> sorted, double share) => sorted[((sorted.length - 1) * share).round()];

  /// A line for each screen: frames, preparing and drawing (usual / the slowest 5 %), ms, and the
  /// share of frames longer than one refresh of the screen ([hz]).
  static List<String> lines(double hz) {
    final room = 1000 / hz;
    return [
      for (final e in _all.entries)
        if (e.value.length >= 20)
          () {
            final b = [for (final f in e.value) f.$1]..sort(), r = [for (final f in e.value) f.$2]..sort();
            final late = e.value.where((f) => f.$1 > room || f.$2 > room).length * 100 / e.value.length;
            String n(double v) => v.toStringAsFixed(1);
            return '${e.key}: ${e.value.length} · ${n(_at(b, .5))}/${n(_at(b, .95))} · '
                '${n(_at(r, .5))}/${n(_at(r, .95))} · ${late.round()} %'
                '${_heavy[e.key] == null ? '' : ' (+${_heavy[e.key]!.$1} · ${(_heavy[e.key]!.$2 * 100 / _heavy[e.key]!.$1).round()} %)'}';
          }(),
    ];
  }
}
