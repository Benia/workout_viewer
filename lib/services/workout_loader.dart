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

  static const _exts = ['.fit', '.gpx', '.csv'];

  static WorkoutData fromBytes(Uint8List bytes, String name) {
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
        throw UnsupportedError('В архиве нет FIT / GPX / CSV');
      }
      final data = Uint8List.fromList(pick.content as List<int>);
      return fromBytes(data, p.basename(pick.name));
    }
    if (ext == '.fit') return FitParser.parse(bytes, name);
    final text = utf8.decode(bytes, allowMalformed: true);
    if (ext == '.csv') return _loadCsv(text, name);
    if (ext == '.gpx') return _loadGpx(text, name);
    // unknown extension: sniff
    if (bytes.length > 12 && String.fromCharCodes(bytes.sublist(8, 12)) == '.FIT') {
      return FitParser.parse(bytes, name);
    }
    throw UnsupportedError('Формат $ext не поддерживается. FIT / GPX / CSV / ZIP / PNG.');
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
    return WorkoutData(sourceName: name, points: points);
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
