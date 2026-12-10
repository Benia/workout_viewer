import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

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
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Downloads the APK into the cache; [progress] gets 0..1.
  static Future<String> download(UpdateInfo u, void Function(double) progress) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    await dir.create(recursive: true);
    final file = File('${dir.path}/runkee-${u.version}.apk');
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(u.apkUrl));
      req.headers.set('User-Agent', 'Runkee');
      final res = await req.close(); // GitHub redirects to its file storage; followed
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final total = res.contentLength;
      var got = 0;
      final sink = file.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) progress(got / total);
      }
      await sink.close();
      return file.path;
    } finally {
      client.close();
    }
  }

  /// "ok" when the installer opened, "permission" when Android first asks to
  /// allow installs from Runkee (then try again).
  static Future<String?> install(String path) =>
      _ch.invokeMethod<String>('install', {'path': path});
}
