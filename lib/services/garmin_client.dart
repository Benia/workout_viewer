import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Unofficial Garmin Connect access, the same way the mobile app signs in
/// (flow as in the open-source "garth" library). Garmin may change it at
/// any time. The password is never stored: only the OAuth tokens are.
class GarminClient {
  static const _clientId = 'GCM_ANDROID_DARK';
  static const _service = 'https://mobile.integration.garmin.com/gcm/android';
  static const _consumerUrl = 'https://thegarth.s3.amazonaws.com/oauth_consumer.json';
  static const _oauthUa = 'com.garmin.android.apps.connectmobile';
  static const _apiUa = 'GCM-iOS-5.22.1.4';
  static const _ssoHeaders = {
    'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
    'Sec-Fetch-Mode': 'navigate',
    'Sec-Fetch-Dest': 'document',
  };

  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  final Map<String, String> _cookies = {};
  String? _lastUrl;

  String? _ck, _cs; // OAuth consumer key / secret
  String? _token, _secret, _mfaToken; // OAuth1 user token
  String? _access; // OAuth2 bearer
  int _accessExp = 0;

  bool get loggedIn => _token != null;

  // ---- persistence --------------------------------------------------------

  Future<void> restore() async {
    final p = await SharedPreferences.getInstance();
    _token = p.getString('gc_token');
    _secret = p.getString('gc_secret');
    _mfaToken = p.getString('gc_mfa');
    _ck = p.getString('gc_ck');
    _cs = p.getString('gc_cs');
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    Future<void> put(String k, String? v) async =>
        v == null ? p.remove(k) : p.setString(k, v);
    await put('gc_token', _token);
    await put('gc_secret', _secret);
    await put('gc_mfa', _mfaToken);
    await put('gc_ck', _ck);
    await put('gc_cs', _cs);
  }

  Future<void> logout() async {
    _token = _secret = _mfaToken = _access = null;
    _cookies.clear();
    await _save();
  }

  // ---- low-level HTTP -------------------------------------------------------

  Future<(int, String, List<int>)> _send(String method, Uri uri,
      {Map<String, String> headers = const {}, String? body, int hops = 0}) async {
    final req = await _http.openUrl(method, uri);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (_cookies.isNotEmpty && uri.host.endsWith('garmin.com')) {
      req.headers.set('cookie', _cookies.entries.map((e) => '${e.key}=${e.value}').join('; '));
    }
    if (body != null) req.add(utf8.encode(body));
    final res = await req.close();
    // parse Set-Cookie by hand: HttpClientResponse.cookies throws on odd values
    for (final h in res.headers[HttpHeaders.setCookieHeader] ?? const <String>[]) {
      final first = h.split(';').first;
      final i = first.indexOf('=');
      if (i > 0) _cookies[first.substring(0, i).trim()] = first.substring(i + 1).trim();
    }
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (res.isRedirect && method == 'GET' && hops < 6) {
      final loc = res.headers.value('location');
      if (loc != null) {
        return _send('GET', uri.resolve(loc), headers: headers, hops: hops + 1);
      }
    }
    _lastUrl = uri.toString();
    return (res.statusCode, utf8.decode(bytes, allowMalformed: true), bytes);
  }

  // ---- OAuth1 signing (HMAC-SHA1) --------------------------------------------

  static String _enc(String s) {
    const ok = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final b = StringBuffer();
    for (final c in utf8.encode(s)) {
      final ch = String.fromCharCode(c);
      if (c < 128 && ok.contains(ch)) {
        b.write(ch);
      } else {
        b.write('%${c.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return b.toString();
  }

  String _oauthHeader(String method, Uri uri, Map<String, String> form,
      {String? token, String? secret}) {
    final rnd = math.Random.secure();
    final o = <String, String>{
      'oauth_consumer_key': _ck!,
      'oauth_nonce': List.generate(16, (_) => rnd.nextInt(16).toRadixString(16)).join(),
      'oauth_signature_method': 'HMAC-SHA1',
      'oauth_timestamp': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
      'oauth_version': '1.0',
      if (token != null) 'oauth_token': token,
    };
    final all = <List<String>>[
      for (final e in o.entries) [_enc(e.key), _enc(e.value)],
      for (final e in uri.queryParameters.entries) [_enc(e.key), _enc(e.value)],
      for (final e in form.entries) [_enc(e.key), _enc(e.value)],
    ]..sort((a, b) => a[0] == b[0] ? a[1].compareTo(b[1]) : a[0].compareTo(b[0]));
    final paramStr = all.map((p) => '${p[0]}=${p[1]}').join('&');
    final base = '${uri.scheme}://${uri.host}${uri.path}';
    final sbs = '$method&${_enc(base)}&${_enc(paramStr)}';
    final key = '${_enc(_cs!)}&${_enc(secret ?? '')}';
    final sig = base64.encode(Hmac(sha1, utf8.encode(key)).convert(utf8.encode(sbs)).bytes);
    o['oauth_signature'] = sig;
    return 'OAuth ${o.entries.map((e) => '${_enc(e.key)}="${_enc(e.value)}"').join(', ')}';
  }

  Future<void> _consumer() async {
    if (_ck != null && _cs != null) return;
    final (code, text, _) = await _send('GET', Uri.parse(_consumerUrl));
    if (code != 200) throw GarminException('consumer key: HTTP $code');
    final j = jsonDecode(text) as Map<String, dynamic>;
    _ck = j['consumer_key'] as String;
    _cs = j['consumer_secret'] as String;
  }

  // ---- sign in ----------------------------------------------------------------

  Map<String, String> get _loginParams =>
      {'clientId': _clientId, 'locale': 'en-US', 'service': _service};

  /// Returns null when signed in, or the MFA method ("email", ...) when a code is needed.
  Future<String?> login(String email, String password) async {
    await _consumer();
    _cookies.clear();
    await _send('GET',
        Uri.https('sso.garmin.com', '/mobile/sso/en/sign-in', {'clientId': _clientId}),
        headers: {..._ssoHeaders, 'Sec-Fetch-Site': 'none'});
    final (code, text, _) = await _send(
        'POST', Uri.https('sso.garmin.com', '/mobile/api/login', _loginParams),
        headers: {..._ssoHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'username': email,
          'password': password,
          'rememberMe': false,
          'captchaToken': '',
        }));
    final j = _json(code, text);
    final type = (j['responseStatus'] as Map?)?['type'];
    if (type == 'SUCCESSFUL') {
      await _complete(j['serviceTicketId'] as String);
      return null;
    }
    if (type == 'MFA_REQUIRED') {
      final info = (j['customerMfaInfo'] as Map?) ?? {};
      return (info['mfaLastMethodUsed'] as String?) ?? 'email';
    }
    final msg = (j['responseStatus'] as Map?)?['message'] ?? type ?? 'unknown';
    throw GarminException('$msg');
  }

  Future<void> verifyMfa(String code, String method) async {
    final (c, text, _) = await _send(
        'POST', Uri.https('sso.garmin.com', '/mobile/api/mfa/verifyCode', _loginParams),
        headers: {..._ssoHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'mfaMethod': method,
          'mfaVerificationCode': code,
          'rememberMyBrowser': false,
          'reconsentList': [],
          'mfaSetup': false,
        }));
    final j = _json(c, text);
    if ((j['responseStatus'] as Map?)?['type'] != 'SUCCESSFUL') {
      throw GarminException('${(j['responseStatus'] as Map?)?['message'] ?? 'MFA'}');
    }
    await _complete(j['serviceTicketId'] as String);
  }

  Future<void> _complete(String ticket) async {
    try {
      await _send('GET', Uri.https('sso.garmin.com', '/portal/sso/embed'), headers: {
        ..._ssoHeaders,
        'Sec-Fetch-Site': 'same-origin',
        if (_lastUrl != null) 'referer': _lastUrl!,
      });
    } catch (_) {}
    final uri = Uri.https('connectapi.garmin.com', '/oauth-service/oauth/preauthorized', {
      'ticket': ticket,
      'login-url': _service,
      'accepts-mfa-tokens': 'true',
    });
    final (code, text, _) = await _send('GET', uri, headers: {
      'User-Agent': _oauthUa,
      'Authorization': _oauthHeader('GET', uri, const {}),
    });
    if (code != 200) throw GarminException('OAuth1: HTTP $code');
    final q = Uri.splitQueryString(text);
    _token = q['oauth_token'];
    _secret = q['oauth_token_secret'];
    _mfaToken = q['mfa_token'];
    if (_token == null) throw GarminException('OAuth1: no token');
    await _exchange(login: true);
    await _save();
  }

  Future<void> _exchange({bool login = false}) async {
    await _consumer();
    final uri = Uri.https('connectapi.garmin.com', '/oauth-service/oauth/exchange/user/2.0');
    final form = <String, String>{
      if (login) 'audience': 'GARMIN_CONNECT_MOBILE_ANDROID_DI',
      if (_mfaToken != null) 'mfa_token': _mfaToken!,
    };
    final (code, text, _) = await _send('POST', uri,
        headers: {
          'User-Agent': _oauthUa,
          'Content-Type': 'application/x-www-form-urlencoded',
          'Authorization': _oauthHeader('POST', uri, form, token: _token, secret: _secret),
        },
        body: form.entries.map((e) => '${_enc(e.key)}=${_enc(e.value)}').join('&'));
    if (code == 401 || code == 403) {
      await logout();
      throw GarminException('session expired, sign in again');
    }
    final j = _json(code, text);
    _access = j['access_token'] as String?;
    final exp = (j['expires_in'] as num?)?.toInt() ?? 3600;
    _accessExp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + exp - 60;
    if (_access == null) throw GarminException('OAuth2: no token');
  }

  Map<String, dynamic> _json(int code, String text) {
    if (code == 429) throw GarminException('too many requests, try later (429)');
    if (code >= 400) throw GarminException('HTTP $code');
    try {
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw GarminException('unexpected answer (HTTP $code)');
    }
  }

  // ---- API ----------------------------------------------------------------------

  Future<(int, String, List<int>)> _api(String path, [Map<String, String>? q]) async {
    if (_token == null) throw GarminException('not signed in');
    if (_access == null || DateTime.now().millisecondsSinceEpoch ~/ 1000 > _accessExp) {
      await _exchange();
    }
    final r = await _send('GET', Uri.https('connectapi.garmin.com', path, q),
        headers: {'User-Agent': _apiUa, 'Authorization': 'Bearer $_access'});
    if (r.$1 == 429) throw GarminException('too many requests, try later (429)');
    if (r.$1 >= 400) throw GarminException('HTTP ${r.$1}');
    return r;
  }

  Future<List<GarminActivity>> activities({int start = 0, int limit = 30}) async {
    final (_, text, _) = await _api('/activitylist-service/activities/search/activities',
        {'start': '$start', 'limit': '$limit'});
    final l = jsonDecode(text) as List;
    return l.map((e) => GarminActivity.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Original file (a ZIP with the FIT inside), saved into [dir].
  Future<String> download(GarminActivity a, String dir) async {
    final (_, _, bytes) = await _api('/download-service/files/activity/${a.id}');
    final f = File('$dir/garmin_${a.id}.zip');
    await f.writeAsBytes(bytes, flush: true);
    return f.path;
  }
}

class GarminActivity {
  final int id;
  final String name;
  final String type;
  final DateTime? start;
  final double distanceM;
  final double durationS;

  GarminActivity(this.id, this.name, this.type, this.start, this.distanceM, this.durationS);

  factory GarminActivity.fromJson(Map<String, dynamic> j) => GarminActivity(
        (j['activityId'] as num).toInt(),
        (j['activityName'] as String?) ?? '',
        ((j['activityType'] as Map?)?['typeKey'] as String?) ?? '',
        DateTime.tryParse((j['startTimeLocal'] as String?)?.replaceFirst(' ', 'T') ?? ''),
        (j['distance'] as num?)?.toDouble() ?? 0,
        (j['duration'] as num?)?.toDouble() ?? 0,
      );

  bool get isRun => category == 'run';

  /// run, bike, hike, walk, swim, other
  String get category {
    final t = type;
    if (t.contains('run')) return 'run';
    if (t.contains('cycl') || t.contains('bik')) return 'bike';
    if (t.contains('hik')) return 'hike';
    if (t.contains('walk')) return 'walk';
    if (t.contains('swim')) return 'swim';
    return 'other';
  }
}

class GarminException implements Exception {
  final String message;
  GarminException(this.message);
  @override
  String toString() => 'Garmin: $message';
}
