import 'dart:convert';

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';
import '../models/palette.dart';

class SettingsStore {
  static const _kZones = 'hr_zones_v2';
  static const _kShowPower = 'show_power';
  static const _kSat = 'map_satellite';

  static Future<HrZones> loadZones() async {
    final p = await SharedPreferences.getInstance();
    final s = p.getString(_kZones);
    if (s == null) return const HrZones();
    try {
      return HrZones.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {
      return const HrZones();
    }
  }

  static Future<void> saveZones(HrZones z) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kZones, jsonEncode(z.toJson()));
  }

  static Future<bool> loadShowPower() async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(_kShowPower) ?? false;
  }

  static Future<void> saveShowPower(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kShowPower, v);
  }

  static Future<bool> loadSatellite() async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(_kSat) ?? false;
  }

  static Future<void> saveSatellite(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kSat, v);
  }

  // ---- night theme ------------------------------------------------------
  static final darkMode = ValueNotifier<bool>(true);

  static Future<void> loadDark() async {
    final p = await SharedPreferences.getInstance();
    darkMode.value = p.getBool('dark') ?? true;
  }

  static Future<void> setDark(bool v) async {
    darkMode.value = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool('dark', v);
  }

  // ---- colour theme (Palette.styles) -------------------------------------
  static final style = ValueNotifier<int>(0);

  static Future<void> loadStyle() async {
    final p = await SharedPreferences.getInstance();
    final v = (p.getInt('style') ?? 0).clamp(0, Palette.styles.length - 1);
    Palette.style = v;
    style.value = v;
  }

  static Future<void> setStyle(int v) async {
    Palette.style = v;
    style.value = v;
    final p = await SharedPreferences.getInstance();
    await p.setInt('style', v);
  }

  // ---- screen orientation: 'auto', 'portrait', 'landscape' ----------------
  static String orientation = 'auto';

  static Future<void> loadOrientation() async {
    final p = await SharedPreferences.getInstance();
    await setOrientation(p.getString('orientation') ?? 'auto', save: false);
  }

  static Future<void> setOrientation(String o, {bool save = true}) async {
    orientation = o;
    await SystemChrome.setPreferredOrientations(switch (o) {
      'portrait' => [DeviceOrientation.portraitUp],
      'landscape' => [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
      _ => [
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
    });
    if (save) {
      final p = await SharedPreferences.getInstance();
      await p.setString('orientation', o);
    }
  }

  // ---- language -----------------------------------------------------------
  static Future<void> loadLang() async {
    final p = await SharedPreferences.getInstance();
    final saved = p.getString('lang');
    if (saved != null) {
      Lang.code.value = saved;
    } else if (p.containsKey('lang_en')) {
      Lang.code.value = p.getBool('lang_en')! ? 'en' : 'ru'; // older versions
    } else {
      // first start: follow the phone's language
      Lang.code.value = Lang.fromSystem(PlatformDispatcher.instance.locale.languageCode);
    }
  }

  // ---- chart options ------------------------------------------------------
  static Future<int> loadSmoothing() async =>
      (await SharedPreferences.getInstance()).getInt('smoothing') ?? 1;
  static Future<void> saveSmoothing(int v) async =>
      (await SharedPreferences.getInstance()).setInt('smoothing', v);

  static Future<bool> loadEff() async =>
      (await SharedPreferences.getInstance()).getBool('show_eff') ?? false;
  static Future<void> saveEff(bool v) async =>
      (await SharedPreferences.getInstance()).setBool('show_eff', v);

  /// Track colouring on the map: 'none', 'hr' or 'pace'.
  /// The tilt of the 3D map, degrees: as it was left.
  static Future<double?> loadTilt() async => (await SharedPreferences.getInstance()).getDouble('map3d_tilt');
  static Future<void> saveTilt(double v) async => (await SharedPreferences.getInstance()).setDouble('map3d_tilt', v);

  static Future<String> loadTrackColor() async =>
      (await SharedPreferences.getInstance()).getString('track_color') ?? 'none'; // red stretch until the user picks another
  static Future<void> saveTrackColor(String v) async =>
      (await SharedPreferences.getInstance()).setString('track_color', v);

  /// Simple on/off options by key: overview_pace, trail, bubble, follow_runner.
  static const _flagDefaults = {
    'overview_pace': false,
    'trail': true,
    'bubble': false,
    'loops_hr': true, // the scales of the loops: unfolded
    'loops_pace': true,
    'own_map': true, // Lab: the map the app draws by itself
    'follow_runner': true,
    'rename_files': true,
    'sync_zoom': true, // chart and map scale follow each other
    'hide_status': false, // saved files get "date time type km · title" names
  };

  static Future<bool> flag(String k) async =>
      (await SharedPreferences.getInstance()).getBool(k) ?? (_flagDefaults[k] ?? false);
  static Future<void> setFlag(String k, bool v) async =>
      (await SharedPreferences.getInstance()).setBool(k, v);

  /// The watch zones of the last opened workout that had them: the zones screen shows them
  /// even when it is opened from the settings, with no workout open.
  static Future<void> saveLastWatch(List<int> zones, {int? max, int? lthr, int? rest}) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('last_watch', jsonEncode({'z': zones, 'max': max, 'lthr': lthr, 'rest': rest}));
  }

  static Future<Map<String, dynamic>?> loadLastWatch() async {
    try {
      final t = (await SharedPreferences.getInstance()).getString('last_watch');
      return t == null ? null : jsonDecode(t) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ---- backup of settings, marks and lap choices --------------------------
  static const backupName = 'runkee_settings.json';

  /// Everything worth keeping, without caches, sign-in keys and file paths.
  static Future<String> exportJson() async {
    final p = await SharedPreferences.getInstance();
    final out = <String, Object?>{};
    for (final k in p.getKeys()) {
      if (k.startsWith('gc_') ||
          k.startsWith('wx_') ||
          k == 'recent' ||
          k.startsWith('an_') || // analysis: file links of this phone
          k.startsWith('folder_')) {
        continue;
      }
      out[k] = p.get(k);
    }
    return const JsonEncoder.withIndent(' ').convert({'runkee_backup': 1, 'prefs': out});
  }

  /// Restores a backup; returns the number of values restored.
  static Future<int> importJson(String text) async {
    final j = jsonDecode(text) as Map<String, dynamic>;
    final prefs = j['prefs'] as Map<String, dynamic>;
    final p = await SharedPreferences.getInstance();
    var n = 0;
    for (final e in prefs.entries) {
      final v = e.value;
      if (v is bool) {
        await p.setBool(e.key, v);
      } else if (v is int) {
        await p.setInt(e.key, v);
      } else if (v is double) {
        await p.setDouble(e.key, v);
      } else if (v is String) {
        await p.setString(e.key, v);
      } else if (v is List) {
        await p.setStringList(e.key, v.map((x) => '$x').toList());
      } else {
        continue;
      }
      n++;
    }
    await loadDark();
    await loadStyle();
    await loadLang();
    await loadOrientation();
    return n;
  }

  // ---- runner pinned in the middle (on by default, last choice kept) ------
  static Future<bool> loadLock() async {
    final p = await SharedPreferences.getInstance();
    return p.getBool('lock_center') ?? true;
  }

  static Future<void> saveLock(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('lock_center', v);
  }

  static Future<void> setLang(String code) async {
    Lang.code.value = code;
    final p = await SharedPreferences.getInstance();
    await p.setString('lang', code);
  }

  // ---- collapsed scales -----------------------------------------------------
  static Future<(bool, bool)> loadScales() async {
    final p = await SharedPreferences.getInstance();
    return (p.getBool('scale_l_off') ?? false, p.getBool('scale_r_off') ?? false);
  }

  /// Scales fitted to the workout: heart rate (left), speed of a ride, pace of a run (right).
  static Future<(bool, bool, bool)> loadAutoScales() async {
    final p = await SharedPreferences.getInstance();
    return (
      p.getBool('scale_l_auto') ?? false,
      p.getBool('scale_r_auto') ?? false,
      p.getBool('scale_p_auto') ?? false,
    );
  }

  /// True the first three times: tells of the long press on a scale.
  static Future<bool> takeScaleHint() async {
    final p = await SharedPreferences.getInstance();
    final n = p.getInt('scale_hints') ?? 0;
    if (n >= 3) return false;
    await p.setInt('scale_hints', n + 1);
    return true;
  }

  static Future<void> saveScales(bool leftOff, bool rightOff, bool hrAuto, bool speedAuto, bool paceAuto) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('scale_l_off', leftOff);
    await p.setBool('scale_r_off', rightOff);
    await p.setBool('scale_l_auto', hrAuto);
    await p.setBool('scale_r_auto', speedAuto);
    await p.setBool('scale_p_auto', paceAuto);
  }

  // ---- non-working laps per workout -------------------------------------
  static Future<Set<int>?> loadExcluded(String key) async {
    final p = await SharedPreferences.getInstance();
    final l = p.getStringList('excl_$key');
    if (l == null) return null;
    return l.map(int.parse).toSet();
  }

  static Future<void> saveExcluded(String key, Set<int> v) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList('excl_$key', v.map((e) => '$e').toList());
  }

  // ---- recent workouts --------------------------------------------------
  static Future<List<RecentItem>> loadRecent() async {
    final p = await SharedPreferences.getInstance();
    final s = p.getString('recent');
    if (s == null) return [];
    try {
      return (jsonDecode(s) as List)
          .map((e) => RecentItem.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveRecent(List<RecentItem> l) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('recent', jsonEncode(l.map((e) => e.toJson()).toList()));
  }
}

class RecentItem {
  final String path;
  final String title;
  final String info; // older versions: ready text
  final String key;
  final String? name;
  final double? km;
  final double? sec;
  final int? laps;
  final int? start; // ms since epoch
  final int? end;
  const RecentItem({
    required this.path,
    required this.title,
    required this.info,
    required this.key,
    this.name,
    this.km,
    this.sec,
    this.laps,
    this.start,
    this.end,
  });

  Map<String, dynamic> toJson() => {
        'path': path,
        'title': title,
        'info': info,
        'key': key,
        if (name != null) 'name': name,
        if (km != null) 'km': km,
        if (sec != null) 'sec': sec,
        if (laps != null) 'laps': laps,
        if (start != null) 'start': start,
        if (end != null) 'end': end,
      };
  factory RecentItem.fromJson(Map<String, dynamic> j) => RecentItem(
        path: j['path'] as String,
        title: j['title'] as String? ?? '',
        info: j['info'] as String? ?? '',
        key: j['key'] as String? ?? '',
        name: j['name'] as String?,
        km: (j['km'] as num?)?.toDouble(),
        sec: (j['sec'] as num?)?.toDouble(),
        laps: (j['laps'] as num?)?.toInt(),
        start: (j['start'] as num?)?.toInt(),
        end: (j['end'] as num?)?.toInt(),
      );
}
