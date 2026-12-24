import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../models/workout_point.dart';
import 'fit_parser.dart';

class WorkoutLoader {
  static Future<WorkoutData> load(String path) async {
    final bytes = await File(path).readAsBytes();
    return fromBytes(bytes, p.basename(path));
  }

  static const _exts = ['.fit', '.gpx', '.tcx', '.csv'];

  /// FIT sport number from a sport name (GPX <type>, TCX Sport, Strava).
  static int? sportOf(String? t) {
    final s = (t ?? '').toLowerCase();
    if (s.isEmpty) return null;
    if (s == '9') return 1;
    if (s == '1') return 2;
    bool any(String words) => words.split(' ').any(s.contains);
    // Strava names the kinds in the language of the account (the app's languages here)
    if (any('ski eislauf лыж лиж')) return 0; // "Skilanglauf" is not a run
    if (any('swim пла schwimm natati nataci nataç nuot pływ zwem înot スイム 水泳')) return 5;
    if (any('hik поход похід хайк wanderung randonn escursion senderis trilha drumeţ drumeț wędrów wandeltocht ハイク ハイキング')) {
      return 17;
    }
    if (any('run бег пробеж біг пробіж lauf course corsa corrida carrera alerg bieg hardlo ラン')) return 1;
    if (any('ride bik cycl вел радф radf vélo velo bici ciclis pedal rower kolar fiets wielren заезд заїзд '
        '自転車 ライド サイクリング')) {
      return 2;
    }
    if (any('walk ход прогул spazier marche cammin passegg camina caminh spacer plimb wandel ウォーク ウォーキング')) return 11;
    return 0;
  }

  static WorkoutData fromBytes(Uint8List bytes, String name) {
    if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      // gzip (Strava archive: .fit.gz, .gpx.gz, .tcx.gz)
      final raw = Uint8List.fromList(GZipDecoder().decodeBytes(bytes));
      final n = name.toLowerCase().endsWith('.gz') ? name.substring(0, name.length - 3) : name;
      return fromBytes(raw, n);
    }
    if (name.toLowerCase().endsWith('.gz')) name = name.substring(0, name.length - 3); // unpacked already
    final ext = p.extension(name).toLowerCase();
    if (ext == '.zip' || _isZip(bytes)) {
      final arc = ZipDecoder().decodeBytes(bytes);
      ArchiveFile? pick;
      for (final want in _exts) {
        for (final f in arc.files) {
          if (f.isFile && p.extension(f.name).toLowerCase() == want) {
            pick = f;
            break;
          }
        }
        if (pick != null) break;
      }
      if (pick == null) {
        throw UnsupportedError('В архиве нет FIT / GPX / TCX / CSV');
      }
      final data = Uint8List.fromList(pick.content as List<int>);
      return fromBytes(data, p.basename(pick.name));
    }
    if (ext == '.fit') return FitParser.parse(bytes, name);
    final text = utf8.decode(bytes, allowMalformed: true);
    if (ext == '.csv') return _loadCsv(text, name);
    if (ext == '.gpx') return _loadGpx(text, name);
    if (ext == '.tcx') return _loadTcx(text, name);
    // unknown extension: sniff
    if (bytes.length > 12 && String.fromCharCodes(bytes.sublist(8, 12)) == '.FIT') {
      return FitParser.parse(bytes, name);
    }
    throw UnsupportedError('Формат $ext не поддерживается. FIT / GPX / CSV / ZIP / PNG.');
  }

  /// What a ZIP holds for the workouts folder: the number of workout files in
  /// it (nested archives count as many) and, when there is just one, that file.
  static (int, String?, Uint8List?) zipContent(Uint8List bytes) {
    final arc = ZipDecoder().decodeBytes(bytes);
    var n = 0;
    ArchiveFile? one;
    for (final f in arc.files) {
      if (!f.isFile) continue;
      final e = p.extension(f.name).toLowerCase();
      if (e == '.zip') return (2, null, null); // an export of many: unpacked by the archive reader
      final w = e == '.gz' ? p.extension(p.basenameWithoutExtension(f.name)).toLowerCase() : e;
      if (w == '.fit' || w == '.gpx' || w == '.tcx') {
        n++;
        one = f;
      }
    }
    if (n != 1) return (n, null, null);
    return (1, p.basename(one!.name), Uint8List.fromList(one.content as List<int>));
  }

  static bool _isZip(Uint8List b) =>
      b.length > 4 && b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04;

  static double? _toDouble(String? s) {
    if (s == null || s.isEmpty) return null;
    return double.tryParse(s.trim().replaceAll(',', '.'));
  }

  static WorkoutData _loadCsv(String text, String name) {
    final lines = const LineSplitter().convert(text);
    if (lines.isEmpty) throw StateError('Пустой CSV');

    final header = lines.first.split(';').length > 1
        ? lines.first.split(';')
        : lines.first.split(',');
    final sep = lines.first.contains(';') && !lines.first.contains(',') ? ';' : ',';
    final cols = header.map((h) => h.trim().replaceAll('"', '')).toList();

    int idx(String key) => cols.indexWhere((c) => c.toLowerCase() == key.toLowerCase());
    final iTs = idx('timestamp');
    final iHr = [idx('heart_rate'), idx('heartrate'), idx('hr')]
        .firstWhere((i) => i >= 0, orElse: () => -1);
    final iSp = [idx('enhanced_speed'), idx('speed')]
        .firstWhere((i) => i >= 0, orElse: () => -1);
    final iEl = [idx('enhanced_altitude'), idx('altitude'), idx('elevation')]
        .firstWhere((i) => i >= 0, orElse: () => -1);
    final iDi = idx('distance');
    final iPw = idx('power');
    final iCad = [idx('cadence_spm'), idx('cadence')]
        .firstWhere((i) => i >= 0, orElse: () => -1);
    final iLat = idx('position_lat');
    final iLon = idx('position_long');

    if (iHr < 0 && iSp < 0) {
      throw StateError('CSV: нет heart_rate / speed');
    }

    DateTime? t0;
    final points = <WorkoutPoint>[];
    for (var li = 1; li < lines.length; li++) {
      final line = lines[li].trim();
      if (line.isEmpty) continue;
      final parts = line.split(sep);
      DateTime? ts;
      if (iTs >= 0 && iTs < parts.length) {
        ts = DateTime.tryParse(parts[iTs].trim().replaceAll('"', ''));
      }
      t0 ??= ts;
      final elapsed = (ts != null && t0 != null)
          ? ts.difference(t0).inMilliseconds / 1000.0
          : points.length.toDouble();

      points.add(WorkoutPoint(
        timestamp: ts,
        elapsedSec: elapsed,
        hr: iHr >= 0 && iHr < parts.length ? _toDouble(parts[iHr]) : null,
        speedMps: iSp >= 0 && iSp < parts.length ? _toDouble(parts[iSp]) : null,
        elevationM: iEl >= 0 && iEl < parts.length ? _toDouble(parts[iEl]) : null,
        distanceM: iDi >= 0 && iDi < parts.length ? _toDouble(parts[iDi]) : null,
        powerW: iPw >= 0 && iPw < parts.length ? _toDouble(parts[iPw]) : null,
        cadenceSpm: iCad >= 0 && iCad < parts.length ? _toDouble(parts[iCad]) : null,
        lat: iLat >= 0 && iLat < parts.length ? _toDouble(parts[iLat]) : null,
        lon: iLon >= 0 && iLon < parts.length ? _toDouble(parts[iLon]) : null,
      ));
    }
    return WorkoutData(sourceName: name, points: points);
  }

  static WorkoutData _loadGpx(String text, String name) {
    final doc = XmlDocument.parse(text);
    final trkpts = doc.findAllElements('trkpt');
    final points = <WorkoutPoint>[];
    DateTime? t0;
    double cumDist = 0;
    double? prevLat, prevLon;

    for (final pt in trkpts) {
      final lat = double.tryParse(pt.getAttribute('lat') ?? '');
      final lon = double.tryParse(pt.getAttribute('lon') ?? '');
      double? ele;
      DateTime? ts;
      double? hr;
      double? cad;

      for (final c in pt.childElements) {
        final tag = c.name.local;
        if (tag == 'ele') ele = double.tryParse(c.innerText);
        if (tag == 'time') ts = DateTime.tryParse(c.innerText);
        if (tag == 'extensions') {
          for (final e in c.descendants.whereType<XmlElement>()) {
            if (e.name.local == 'hr') hr = double.tryParse(e.innerText);
            if (e.name.local == 'cad') {
              final v = double.tryParse(e.innerText);
              if (v != null) cad = v < 120 ? v * 2 : v;
            }
          }
        }
      }

      if (prevLat != null && prevLon != null && lat != null && lon != null) {
        cumDist += _haversineM(prevLat, prevLon, lat, lon);
      }
      prevLat = lat;
      prevLon = lon;
      t0 ??= ts;
      final elapsed = (ts != null && t0 != null)
          ? ts.difference(t0).inMilliseconds / 1000.0
          : points.length.toDouble();

      double? speed;
      if (points.isNotEmpty) {
        final dt = elapsed - points.last.elapsedSec;
        if (dt > 0 && prevLat != null) {
          final dd = cumDist - (points.last.distanceM ?? cumDist);
          speed = dd / dt;
        }
      }

      points.add(WorkoutPoint(
        timestamp: ts,
        elapsedSec: elapsed,
        hr: hr,
        speedMps: speed,
        elevationM: ele,
        distanceM: cumDist,
        cadenceSpm: cad,
        lat: lat,
        lon: lon,
      ));
    }

    if (points.isEmpty) throw StateError('GPX: нет точек');
    final trk = doc.findAllElements('trk').firstOrNull;
    final title = trk?.getElement('name')?.innerText.trim();
    return WorkoutData(
      sourceName: name,
      name: title == null || title.isEmpty ? null : title,
      sport: sportOf(trk?.getElement('type')?.innerText),
      startTime: points.first.timestamp,
      points: points,
    );
  }

  /// Garmin Training Center XML (TCX): trackpoints with time, position,
  /// altitude, distance, HR, cadence, speed; laps from <Lap>.
  static WorkoutData _loadTcx(String text, String name) {
    final doc = XmlDocument.parse(text);
    XmlElement? child(XmlElement e, String local) {
      for (final c in e.childElements) {
        if (c.name.local == local) return c;
      }
      return null;
    }

    double? nv(XmlElement? e) => e == null ? null : double.tryParse(e.innerText.trim());
    final act = doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'Activity').firstOrNull;
    final points = <WorkoutPoint>[];
    final lapStarts = <(DateTime, double?, double?)>[];
    DateTime? t0;
    double? prevLat, prevLon;
    double cum = 0;
    for (final lap in doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'Lap')) {
      final st = DateTime.tryParse(lap.getAttribute('StartTime') ?? '');
      if (st != null) {
        lapStarts.add((st, nv(child(lap, 'DistanceMeters')), nv(child(lap, 'TotalTimeSeconds'))));
      }
      for (final tp in lap.descendants.whereType<XmlElement>().where((e) => e.name.local == 'Trackpoint')) {
        final tEl = child(tp, 'Time');
        final ts = tEl == null ? null : DateTime.tryParse(tEl.innerText.trim());
        final pos = child(tp, 'Position');
        final lat = pos == null ? null : nv(child(pos, 'LatitudeDegrees'));
        final lon = pos == null ? null : nv(child(pos, 'LongitudeDegrees'));
        final hrEl = child(tp, 'HeartRateBpm');
        final hr = hrEl == null ? null : nv(child(hrEl, 'Value'));
        var dist = nv(child(tp, 'DistanceMeters'));
        double? speed, cad = nv(child(tp, 'Cadence'));
        final ext = child(tp, 'Extensions');
        if (ext != null) {
          for (final e in ext.descendants.whereType<XmlElement>()) {
            if (e.name.local == 'Speed') speed = double.tryParse(e.innerText.trim());
            if (e.name.local == 'RunCadence') cad = double.tryParse(e.innerText.trim());
          }
        }
        if (cad != null && cad < 120) cad = cad * 2;
        if (dist == null && lat != null && lon != null) {
          if (prevLat != null && prevLon != null) cum += _haversineM(prevLat, prevLon, lat, lon);
          dist = cum;
        }
        if (lat != null && lon != null) {
          prevLat = lat;
          prevLon = lon;
        }
        t0 ??= ts;
        final el = ts != null && t0 != null ? ts.difference(t0).inMilliseconds / 1000.0 : points.length.toDouble();
        if (speed == null && points.isNotEmpty && dist != null && points.last.distanceM != null) {
          final dt = el - points.last.elapsedSec;
          if (dt > 0) speed = (dist - points.last.distanceM!) / dt;
        }
        points.add(WorkoutPoint(
          timestamp: ts,
          elapsedSec: el,
          hr: hr,
          speedMps: speed,
          elevationM: nv(child(tp, 'AltitudeMeters')),
          distanceM: dist,
          cadenceSpm: cad,
          lat: lat,
          lon: lon,
        ));
      }
    }
    if (points.isEmpty) throw StateError('TCX: нет точек');
    final laps = <Lap>[];
    final start = t0;
    if (start != null && lapStarts.length > 1) {
      for (var k = 0; k < lapStarts.length; k++) {
        final a = lapStarts[k].$1.difference(start).inMilliseconds / 1000.0;
        final b = k + 1 < lapStarts.length
            ? lapStarts[k + 1].$1.difference(start).inMilliseconds / 1000.0
            : points.last.elapsedSec;
        laps.add(Lap(startSec: math.max(0, a), endSec: b, distanceM: lapStarts[k].$2, timerSec: lapStarts[k].$3));
      }
    }
    return WorkoutData(
      sourceName: name,
      sport: sportOf(act?.getAttribute('Sport')),
      startTime: points.first.timestamp,
      points: points,
      laps: laps,
    );
  }

  static double _haversineM(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final p1 = lat1 * math.pi / 180;
    final p2 = lat2 * math.pi / 180;
    final dp = (lat2 - lat1) * math.pi / 180;
    final dl = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dp / 2) * math.sin(dp / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.asin(math.sqrt(a));
  }
}
