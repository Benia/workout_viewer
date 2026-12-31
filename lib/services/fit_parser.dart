import 'dart:math' as math;
import 'dart:convert';
import 'dart:typed_data';

import '../models/workout_point.dart';

/// Minimal Garmin FIT decoder: records (20) and laps (19).
/// Handles both endiannesses, compressed timestamps and developer fields.
class FitParser {
  static const _fitEpochMs = 631065600000; // 1989-12-31T00:00:00Z

  // base type number (low 5 bits) -> size in bytes
  static const _baseSize = [1, 1, 1, 2, 2, 4, 4, 1, 4, 8, 1, 2, 4, 1, 8, 8, 8];

  /// What the file says about itself (file_id, the first message): the watch, as its maker and
  /// a fingerprint of its serial number, and the kind of the file (4 = a workout, 6 = a course).
  /// The first few hundred bytes are enough; null = the file does not say.
  static ({String? device, int? type}) idOf(Uint8List b) {
    try {
      if (String.fromCharCodes(b.sublist(8, 12)) == '.FIT') {
        final bd = ByteData.sublistView(b);
        final defs = <int, _Def>{};
        var pos = b[0];
        while (pos < b.length) {
          final h = b[pos++];
          if (h & 0x80 == 0 && h & 0x40 != 0) {
            pos++; // reserved
            final endian = b[pos++] == 1 ? Endian.big : Endian.little;
            final global = bd.getUint16(pos, endian);
            pos += 2;
            final n = b[pos++];
            final fields = [for (var i = 0; i < n; i++) _Field(b[pos + i * 3], b[pos + i * 3 + 1], b[pos + i * 3 + 2])];
            pos += n * 3;
            var dev = 0;
            if (h & 0x20 != 0) {
              final m = b[pos++];
              for (var i = 0; i < m; i++, pos += 3) {
                dev += b[pos + 1];
              }
            }
            defs[h & 0x0F] = _Def(global, endian, fields, dev);
            continue;
          }
          final def = defs[h & 0x80 != 0 ? (h >> 5) & 0x03 : h & 0x0F];
          if (def == null) break;
          if (def.global == 0) {
            if (pos + def.totalSize > b.length) break;
            final v = _readData(bd, pos, def, {});
            final serial = v[3]?.toInt();
            return (
              device: serial == null || serial == 0 || serial == 0xFFFFFFFF
                  ? null
                  : '${v[1]?.toInt() ?? 0}-${_print(serial)}',
              type: v[0]?.toInt()
            );
          }
          pos += def.totalSize;
        }
      }
    } catch (_) {} // cut short or not a FIT
    return (device: null, type: null);
  }

  /// A fingerprint (FNV-1a) in place of the serial number itself.
  static String _print(int serial) {
    var h = 0x811C9DC5;
    for (final c in 'runkee:$serial'.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  static WorkoutData parse(Uint8List bytes, String name) {
    if (bytes.length < 12) throw const FormatException('FIT: файл слишком короткий');
    final bd = ByteData.sublistView(bytes);
    final headerSize = bytes[0];
    if (headerSize != 12 && headerSize != 14) {
      throw const FormatException('FIT: неизвестный заголовок');
    }
    if (String.fromCharCodes(bytes.sublist(8, 12)) != '.FIT') {
      throw const FormatException('Это не FIT-файл');
    }
    final dataSize = bd.getUint32(4, Endian.little);
    final end = math.min(headerSize + dataSize, bytes.length);

    final defs = <int, _Def>{};
    final names = <String, String>{}; // 'global:field' -> text
    int? lastTs;

    final recs = <Map<int, num>>[];
    final recTs = <int>[];
    final lapMsgs = <Map<int, num>>[];
    final wxMsgs = <Map<int, num>>[];
    final extra = <int, Map<int, num>>{}; // session (18), physiological metrics (140)

    var pos = headerSize;
    while (pos < end) {
      final h = bytes[pos++];
      if (h & 0x80 != 0) {
        // compressed timestamp header -> data message
        final local = (h >> 5) & 0x03;
        final offset = h & 0x1F;
        final def = defs[local];
        if (def == null) throw FormatException('FIT: нет определения для $local');
        if (lastTs != null) {
          var ts = (lastTs & ~0x1F) + offset;
          if (offset < (lastTs & 0x1F)) ts += 0x20;
          lastTs = ts;
        }
        final vals = _readData(bd, pos, def, names);
        pos += def.totalSize;
        _dispatch(def.global, vals, lastTs, recs, recTs, lapMsgs, extra, wxMsgs);
        continue;
      }

      final local = h & 0x0F;
      if (h & 0x40 != 0) {
        // definition
        final hasDev = h & 0x20 != 0;
        pos++; // reserved
        final arch = bytes[pos++];
        final endian = arch == 1 ? Endian.big : Endian.little;
        final global = bd.getUint16(pos, endian);
        pos += 2;
        final nFields = bytes[pos++];
        final fields = <_Field>[];
        for (var i = 0; i < nFields; i++) {
          fields.add(_Field(bytes[pos], bytes[pos + 1], bytes[pos + 2]));
          pos += 3;
        }
        var devSize = 0;
        if (hasDev) {
          final nDev = bytes[pos++];
          for (var i = 0; i < nDev; i++) {
            devSize += bytes[pos + 1];
            pos += 3;
          }
        }
        defs[local] = _Def(global, endian, fields, devSize);
      } else {
        final def = defs[local];
        if (def == null) throw FormatException('FIT: нет определения для $local');
        final vals = _readData(bd, pos, def, names);
        pos += def.totalSize;
        final ts = vals[253];
        if (ts != null) lastTs = ts.toInt();
        _dispatch(def.global, vals, lastTs, recs, recTs, lapMsgs, extra, wxMsgs);
      }
    }

    if (recs.isEmpty) throw const FormatException('FIT: нет записей тренировки');

    final t0 = recTs.first;
    final points = <WorkoutPoint>[];
    for (var i = 0; i < recs.length; i++) {
      final r = recs[i];
      final semi = 180.0 / 2147483648.0;
      final lat = r[0] != null ? r[0]!.toDouble() * semi : null;
      final lon = r[1] != null ? r[1]!.toDouble() * semi : null;
      double? alt;
      if (r[78] != null) {
        alt = r[78]! / 5.0 - 500.0;
      } else if (r[2] != null) {
        alt = r[2]! / 5.0 - 500.0;
      }
      double? speed;
      if (r[73] != null) {
        speed = r[73]! / 1000.0;
      } else if (r[6] != null) {
        speed = r[6]! / 1000.0;
      }
      double? cad;
      if (r[4] != null) {
        final frac = r[53] != null ? r[53]! / 128.0 : 0.0;
        cad = (r[4]!.toDouble() + frac) * 2.0; // running cadence: rpm -> spm
      }
      points.add(WorkoutPoint(
        timestamp: DateTime.fromMillisecondsSinceEpoch(
            _fitEpochMs + recTs[i] * 1000,
            isUtc: true),
        elapsedSec: (recTs[i] - t0).toDouble(),
        hr: r[3]?.toDouble(),
        speedMps: speed,
        elevationM: alt,
        distanceM: r[5] != null ? r[5]! / 100.0 : null,
        powerW: r[7]?.toDouble(),
        cadenceSpm: cad,
        lat: lat,
        lon: lon,
      ));
    }

    final laps = <Lap>[];
    for (final m in lapMsgs) {
      final endTs = m[253];
      final startTs = m[2];
      if (endTs == null || startTs == null) continue;
      laps.add(Lap(
        startSec: (startTs - t0).toDouble(),
        endSec: (endTs - t0).toDouble(),
        distanceM: m[9] != null ? m[9]! / 100.0 : null,
        timerSec: m[8] != null ? m[8]! / 1000.0 : null,
        ascentM: m[21]?.toDouble(),
        descentM: m[22]?.toDouble(),
      ));
    }
    laps.sort((a, b) => a.startSec.compareTo(b.startSec));

    final title = names['26:8'] ?? names['18:110'] ?? names['12:3'];
    return WorkoutData(
      sourceName: name,
      name: (title == null || title.trim().isEmpty) ? null : title.trim(),
      garmin: _garmin(extra),
      totals: _totals(extra[18] ?? const {}),
      device: idOf(bytes).device,
      startTime: points.first.timestamp,
      points: points,
      laps: laps,
      watchZones: names['216:6']?.split(',').map((e) => int.tryParse(e) ?? 0).where((v) => v > 0).toList() ?? const [],
      watchMax: extra[216]?[11]?.toInt(),
      watchRest: extra[216]?[12]?.toInt(),
      watchLthr: extra[216]?[13]?.toInt(),
      sport: extra[18]?[5]?.toInt(),
      subSport: extra[18]?[6]?.toInt(),
      female: extra[3]?[1]?.toInt() == 0, // user_profile: gender 0 = female, 1 = male
      weatherObs: [
        for (final w in wxMsgs)
          if (w[253] != null && w[1] != null)
            WeatherObs(
              time: DateTime.fromMillisecondsSinceEpoch(_fitEpochMs + w[253]!.toInt() * 1000, isUtc: true),
              temp: w[1]!.toDouble(),
              feels: w[6]?.toDouble(),
              humidity: w[7]?.toDouble(),
              windMps: w[4] != null ? w[4]! / 1000.0 : null,
              windFrom: w[3]?.toDouble(),
              condition: w[2]?.toInt(),
            ),
      ],
    );
  }

  static void _dispatch(
    int global,
    Map<int, num> vals,
    int? ts,
    List<Map<int, num>> recs,
    List<int> recTs,
    List<Map<int, num>> laps,
    Map<int, Map<int, num>> extra,
    List<Map<int, num>> wx,
  ) {
    if (global == 20) {
      if (ts == null) return;
      recs.add(vals);
      recTs.add(ts);
    } else if (global == 19) {
      if (ts != null && vals[253] == null) vals[253] = ts;
      laps.add(vals);
    } else if (global == 18 || global == 140) {
      (extra[global] ??= {}).addAll(vals);
    } else if (global == 3) {
      extra[3] ??= vals; // user_profile
    } else if (global == 216) {
      extra[216] ??= vals; // first time_in_zone: max HR, rest HR, threshold HR
    } else if (global == 128) {
      // weather_conditions: written when the watch is connected to the phone
      if (ts != null && vals[253] == null) vals[253] = ts;
      wx.add(vals);
    }
  }

  /// Totals of the session message.
  static Map<String, double> _totals(Map<int, num> ses) {
    final out = <String, double>{};
    void put(String k, int field, double scale, double lo, double hi) {
      final v = ses[field];
      if (v != null && v / scale >= lo && v / scale <= hi) out[k] = v / scale;
    }

    put('timer', 8, 1000, 1, 1e6);
    put('avgHr', 16, 1, 30, 240);
    put('maxHr', 17, 1, 30, 250);
    put('kcal', 11, 1, 1, 60000);
    put('up', 22, 1, 0, 30000);
    // undocumented; checked on seven of the user's own workouts: walks 1, easy runs 2, intervals 5
    put('effect', 188, 1, 1, 7);
    return out;
  }

  /// Watch-computed figures, kept only when plausible
  /// (message 140 is undocumented, so values are sanity-checked).
  static Map<String, double> _garmin(Map<int, Map<int, num>> extra) {
    final out = <String, double>{};
    void put(String k, num? v, double scale, double lo, double hi) {
      if (v == null) return;
      final x = v / scale;
      if (x >= lo && x <= hi) out[k] = x;
    }

    final ses = extra[18] ?? const {};
    put('te', ses[24], 10, 0, 5);
    put('anaerobicTe', ses[137], 10, 0, 5);
    put('load', ses[168], 65536, 0, 2000);
    final pm = extra[140] ?? const {};
    // field 27: the VO2max the watch shows for running (checked against the watch's own
    // chart: 45.11 in the file of 28 Jul 2026 = 45.1 on the chart); field 7 is a second
    // estimate, always lower, and the only one in cycling files
    final vo2 = pm[27] ?? pm[7];
    if (vo2 != null) put('vo2max', vo2 * 3.5, 65536, 15, 95);
    put('recoveryMin', pm[9], 1, 1, 6000);
    return out;
  }

  static Map<int, num> _readData(ByteData bd, int pos, _Def def, Map<String, String> names) {
    final out = <int, num>{};
    var p = pos;
    for (final f in def.fields) {
      if ((f.baseType & 0x1F) == 7 &&
          (def.global == 12 && f.num == 3 ||
              def.global == 26 && f.num == 8 ||
              def.global == 18 && f.num == 110) &&
          p + f.size <= bd.lengthInBytes) {
        final raw = bd.buffer.asUint8List(bd.offsetInBytes + p, f.size);
        final end = raw.indexOf(0);
        final txt = utf8.decode(end >= 0 ? raw.sublist(0, end) : raw, allowMalformed: true);
        if (txt.isNotEmpty) names['${def.global}:${f.num}'] = txt;
      }
      final bt = f.baseType & 0x1F;
      final bs = bt < _baseSize.length ? _baseSize[bt] : 1;
      // time_in_zone: the watch's HR zone bounds (an array)
      if (def.global == 216 && f.num == 6 && !names.containsKey('216:6') && p + f.size <= bd.lengthInBytes) {
        final vals = <num>[];
        for (var q = 0; q + bs <= f.size; q += bs) {
          final v = _readValue(bd, p + q, bt, def.endian);
          if (v != null) vals.add(v);
        }
        if (vals.length >= 4) names['216:6'] = vals.join(',');
      }
      if (f.size >= bs && bt != 7 && bt != 13 && p + bs <= bd.lengthInBytes) {
        final v = _readValue(bd, p, bt, def.endian);
        if (v != null) out[f.num] = v;
      }
      p += f.size;
    }
    return out;
  }

  static num? _readValue(ByteData bd, int p, int bt, Endian e) {
    switch (bt) {
      case 0: // enum
      case 2: // uint8
        final v = bd.getUint8(p);
        return v == 0xFF ? null : v;
      case 1: // sint8
        final v = bd.getInt8(p);
        return v == 0x7F ? null : v;
      case 3: // sint16
        final v = bd.getInt16(p, e);
        return v == 0x7FFF ? null : v;
      case 4: // uint16
        final v = bd.getUint16(p, e);
        return v == 0xFFFF ? null : v;
      case 5: // sint32
        final v = bd.getInt32(p, e);
        return v == 0x7FFFFFFF ? null : v;
      case 6: // uint32
        final v = bd.getUint32(p, e);
        return v == 0xFFFFFFFF ? null : v;
      case 8: // float32
        final v = bd.getFloat32(p, e);
        return v.isFinite ? v : null;
      case 9: // float64
        final v = bd.getFloat64(p, e);
        return v.isFinite ? v : null;
      case 10: // uint8z
        final v = bd.getUint8(p);
        return v == 0 ? null : v;
      case 11: // uint16z
        final v = bd.getUint16(p, e);
        return v == 0 ? null : v;
      case 12: // uint32z
        final v = bd.getUint32(p, e);
        return v == 0 ? null : v;
      case 14: // sint64
        final v = bd.getInt64(p, e);
        return v == 0x7FFFFFFFFFFFFFFF ? null : v;
      case 15: // uint64
      case 16: // uint64z
        final v = bd.getUint64(p, e);
        return (v == -1 || v == 0) ? null : v;
      default:
        return null;
    }
  }
}

class _Field {
  final int num;
  final int size;
  final int baseType;
  const _Field(this.num, this.size, this.baseType);
}

class _Def {
  final int global;
  final Endian endian;
  final List<_Field> fields;
  final int devSize;
  late final int totalSize =
      fields.fold<int>(0, (s, f) => s + f.size) + devSize;
  _Def(this.global, this.endian, this.fields, this.devSize);
}
