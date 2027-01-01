import 'dart:ui' show FrameTiming;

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

  static void _take(List<FrameTiming> l) {
    final p = place;
    if (p == null) return;
    final to = _all[p] ??= [];
    for (final f in l) {
      to.add((f.buildDuration.inMicroseconds / 1000, f.rasterDuration.inMicroseconds / 1000));
    }
    if (to.length > 4000) to.removeRange(0, to.length - 4000);
  }

  /// The 3D map draws by itself, in its own window: ms between two of its pictures on the move.
  static final _page = <double>[];
  static void page(List<double> ms) {
    _page.addAll(ms);
    if (_page.length > 4000) _page.removeRange(0, _page.length - 4000);
  }

  static void clear() {
    _all.clear();
    _page.clear();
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
                '${n(_at(r, .5))}/${n(_at(r, .95))} · ${late.round()} %';
          }(),
      if (_page.length >= 60)
        () {
          final l = [..._page]..sort();
          final late = l.where((v) => v > 25).length * 100 / l.length;
          return '3D: ${l.length} · ${_at(l, .5).toStringAsFixed(1)}/${_at(l, .95).toStringAsFixed(1)} · '
              '>25: ${late.round()} %';
        }(),
    ];
  }
}
