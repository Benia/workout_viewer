import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../models/hr_zones.dart';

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
    return p.getBool(_kSat) ?? true;
  }

  static Future<void> saveSatellite(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kSat, v);
  }

  // ---- night theme ------------------------------------------------------
  static final darkMode = ValueNotifier<bool>(false);

  static Future<void> loadDark() async {
    final p = await SharedPreferences.getInstance();
    darkMode.value = p.getBool('dark') ?? false;
  }

  static Future<void> setDark(bool v) async {
    darkMode.value = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool('dark', v);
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
    Lang.code.value = p.getString('lang') ?? ((p.getBool('lang_en') ?? false) ? 'en' : 'ru');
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

  static Future<void> saveScales(bool leftOff, bool rightOff) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('scale_l_off', leftOff);
    await p.setBool('scale_r_off', rightOff);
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
  final String info;
  final String key;
  const RecentItem({required this.path, required this.title, required this.info, required this.key});

  Map<String, String> toJson() => {'path': path, 'title': title, 'info': info, 'key': key};
  factory RecentItem.fromJson(Map<String, dynamic> j) => RecentItem(
        path: j['path'] as String,
        title: j['title'] as String? ?? '',
        info: j['info'] as String? ?? '',
        key: j['key'] as String? ?? '',
      );
}
