import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'faults.dart';
import '../models/workout_point.dart';
import 'fit_parser.dart';
import 'folder_store.dart';

/// Whose workouts are whose. The person's own go into Tracks and into the figures (Analysis,
/// VO₂max history, common stretches); other people's go into Guests and are only looked at.
///
/// Told by the watch: each one is known as own or as a guest's. The watches of the files
/// already in Tracks are own. A single workout may be moved by hand against its watch.
class Owners {
  static const _mineK = 'own_watches', _guestK = 'own_guest_watches', _handK = 'own_by_hand';
  static const _seenK = 'an_watches'; // file name and size -> its watch ('' = does not say)

  static Future<Set<String>> _set(String k) async =>
      ((await SharedPreferences.getInstance()).getStringList(k) ?? const <String>[]).toSet();
  static Future<void> _put(String k, Set<String> v) async =>
      (await SharedPreferences.getInstance()).setStringList(k, v.toList());

  /// true = own, false = a guest's, null = this watch is not known yet.
  static Future<bool?> ofWatch(String? device) async {
    if (device == null) return null;
    if ((await _set(_guestK)).contains(device)) return false;
    return (await _set(_mineK)).contains(device) ? true : null;
  }

  static String _key(DateTime? start, String? device) => '${start?.millisecondsSinceEpoch}|${device ?? ''}';

  /// As [ofWatch], for a workout: moved by hand counts first; a file that does not name its
  /// watch (GPX, TCX) is taken for an own one.
  static Future<bool?> of(WorkoutData d) async =>
      await movedByHand(d.startTime, d.device) ?? (d.device == null ? true : await ofWatch(d.device));

  static Future<bool?> movedByHand(DateTime? start, String? device) async {
    final h = await _set(_handK);
    final k = _key(start, device);
    return h.contains('m:$k') ? true : (h.contains('g:$k') ? false : null);
  }

  static Future<void> setByHand(WorkoutData d, bool? mine) async {
    final h = await _set(_handK);
    final k = _key(d.startTime, d.device);
    h.removeAll(['m:$k', 'g:$k']);
    if (mine != null) h.add('${mine ? 'm' : 'g'}:$k');
    await _put(_handK, h);
  }

  /// The files of these watches are own ([mine]) or a guest's from now on.
  /// [onlyNew]: a watch already known stays what it was.
  static Future<void> mark(Iterable<String> devices, {required bool mine, bool onlyNew = false}) async {
    final own = await _set(_mineK), guest = await _set(_guestK);
    for (final d in devices) {
      if (onlyNew && (own.contains(d) || guest.contains(d))) continue;
      (mine ? own : guest).add(d);
      (mine ? guest : own).remove(d);
    }
    await _put(_mineK, own);
    await _put(_guestK, guest);
  }

  static Future<bool> knowsAny() async => (await _set(_mineK)).isNotEmpty || (await _set(_guestK)).isNotEmpty;

  /// The watches of the workouts in Tracks are the person's own. Quick: only the beginning of
  /// each new file is read. False when the folder did not answer.
  static Future<bool> learn() => _learning ??= _learn().whenComplete(() => _learning = null);
  static Future<bool>? _learning;

  static Future<bool> _learn() async {
    if (FolderStore.uri == null) return true;
    try {
      final w = await watchesOf(await FolderStore.list());
      await mark(w.values.where((d) => d.isNotEmpty).toSet(), mine: true, onlyNew: true);
      return true;
    } catch (e) {
      Faults.add('folder', e);
      return false;
    }
  }

  static String _seenKey(FolderFile f) => '${f.name}|${f.size}';

  /// The watch of each file, by its address; '' when the file does not say.
  static Future<Map<String, String>> watchesOf(List<FolderFile> files) async {
    final p = await SharedPreferences.getInstance();
    final seen = <String, String>{};
    try {
      (jsonDecode(p.getString(_seenK) ?? '{}') as Map<String, dynamic>).forEach((k, v) => seen[k] = '$v');
    } catch (e) {
      Faults.add('settings', e);
    }
    final fresh = [
      for (final f in files)
        if (!seen.containsKey(_seenKey(f)) && RegExp(r'\.(fit|zip|gz)$', caseSensitive: false).hasMatch(f.name)) f,
    ];
    for (var i = 0; i < fresh.length; i += 40) {
      final part = fresh.skip(i).take(40).toList();
      final heads = await FolderStore.heads(part);
      for (final (k, f) in part.indexed) {
        final h = heads[k];
        if (h != null) seen[_seenKey(f)] = FitParser.idOf(h).device ?? '';
      }
    }
    if (fresh.isNotEmpty) await p.setString(_seenK, jsonEncode(seen));
    return {for (final f in files) f.uri: seen[_seenKey(f)] ?? ''};
  }
}
