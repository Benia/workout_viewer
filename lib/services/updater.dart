import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'faults.dart';
import '../l10n.dart';
import '../version.dart';

class UpdateInfo {
  final String version; // e.g. 0.9.4
  final int build;
  final String apkUrl;
  final String notes;
  const UpdateInfo(this.version, this.build, this.apkUrl, this.notes);
}

/// Checks the GitHub releases of the repository for a newer signed build,
/// downloads the APK and hands it to the system installer.
class Updater {
  // Runkee Lab APKs: public releases repo (the code repo may be private);
  // the code repo is the fallback for older setups.
  static const _apis = [
    'https://api.github.com/repos/Benia/runkee-releases/releases/latest',
    'https://api.github.com/repos/Benia/workout_viewer/releases/latest',
  ];
  static const _ch = MethodChannel('runkee/install');

  /// A newer release, or null (also when offline).
  static Future<UpdateInfo?> check() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      HttpClientResponse? res;
      for (final api in _apis) {
        final req = await client.getUrl(Uri.parse(api));
        req.headers.set('Accept', 'application/vnd.github+json');
        req.headers.set('User-Agent', 'Runkee');
        final r = await req.close();
        if (r.statusCode == 200) {
          res = r;
          break;
        }
        await r.drain<void>();
      }
      if (res == null) return null;
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      // tag: v0.9.4-b13
      final m = RegExp(r'^v([\d.]+)-b(\d+)$').firstMatch(j['tag_name'] as String? ?? '');
      if (m == null) return null;
      final build = int.parse(m.group(2)!);
      if (build <= appBuild) return null;
      final assets = (j['assets'] as List? ?? const []).cast<Map<String, dynamic>>();
      bool lab(dynamic a) {
        final n = a['name'] as String? ?? '';
        return n.endsWith('.apk') && !n.contains('play');
      }

      final apk = assets.where(lab).firstOrNull;
      if (apk == null) return null;
      return UpdateInfo(m.group(1)!, build, apk['browser_download_url'] as String,
          j['body'] as String? ?? '');
    } catch (e) {
      Faults.add('update', e);
      return null;
    } finally {
      client.close();
    }
  }

  /// Downloads the APK into the cache; [progress] gets 0..1.
  /// A stalled connection (no data for 15 s) is dropped and the download resumes where it
  /// stopped (HTTP Range), up to 4 tries, so a hang no longer needs a manual restart.
  static Future<String> download(UpdateInfo u, void Function(double) progress) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    await dir.create(recursive: true);
    // one file per build: a half-downloaded older build is never reused
    await for (final f in dir.list()) {
      if (f is File && !f.path.endsWith('-b${u.build}.apk')) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    final file = File('${dir.path}/runkee-${u.version}-b${u.build}.apk');
    if (await file.exists()) await file.delete();
    var total = -1;
    Object? lastError;
    for (var attempt = 0; attempt < 4; attempt++) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        ..idleTimeout = const Duration(seconds: 15);
      final have = await file.exists() ? await file.length() : 0;
      try {
        final req = await client.getUrl(Uri.parse(u.apkUrl));
        req.headers.set('User-Agent', 'Runkee');
        if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
        final res = await req.close().timeout(const Duration(seconds: 20));
        final resumed = res.statusCode == 206;
        if (res.statusCode != 200 && !resumed) throw HttpException('HTTP ${res.statusCode}');
        if (!resumed && res.contentLength > 0) total = res.contentLength;
        if (resumed && total < 0 && res.contentLength > 0) total = have + res.contentLength;
        var got = resumed ? have : 0;
        final sink = file.openWrite(mode: resumed ? FileMode.append : FileMode.write);
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 15))) {
            sink.add(chunk);
            got += chunk.length;
            if (total > 0) progress(got / total);
          }
        } finally {
          await sink.close();
        }
        if (total > 0 && got < total) throw const HttpException('incomplete');
        return file.path;
      } catch (e) {
        Faults.add('update', e);
        lastError = e;
        await Future<void>.delayed(const Duration(seconds: 2));
      } finally {
        client.close(force: true);
      }
    }
    throw lastError ?? const HttpException('download failed');
  }

  /// The notification that opens the app again after the update (Android closes it and does
  /// not let it come back by itself); asks for the permission the first time.
  static Future<void> prepareNotice() async {
    try {
      await _ch.invokeMethod('notify', {
        'title': tr('Runkee Lab обновлён', 'Runkee Lab is updated'),
        'text': tr('Нажми, чтобы открыть', 'Tap to open'),
      });
    } catch (_) {}
  }

  /// "ok" when the installer opened, "permission" when Android first asks to
  /// allow installs from Runkee (then try again).
  static Future<String?> install(String path) =>
      _ch.invokeMethod<String>('install', {
        'path': path,
        'failText': tr('Обновление не установлено.', 'Update not installed.'),
      });
}
