import 'dart:async';
import 'dart:convert';

import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../flavor.dart';

/// What the person may use: Runkee Lab is open, Runkee for Google Play has a free part and a
/// subscription ("Premium"); testers of the closed test get Premium for a year as a gift.
///
/// If buying is not possible (no store, no connection, any error) the app simply stays in its
/// free part: nothing here shows a payment error on its own, the paywall only says so when the
/// person presses "Subscribe".
class Premium {
  static const productId = 'runkee_premium';
  static const worker = 'https://runkee.runkee-app.workers.dev';
  static const _webClientId = '700733560861-l5aelchureck58lil8imcbqcqj0se13e.apps.googleusercontent.com';
  static const _ch = MethodChannel('runkee/device');

  /// true = everything is open.
  static final ValueNotifier<bool> pro = ValueNotifier(isLab);

  /// 'lab', 'sub', 'tester' or 'free'.
  static final ValueNotifier<String> source = ValueNotifier(isLab ? 'lab' : 'free');

  /// Store plans (monthly / yearly) once loaded; empty when the store cannot be reached.
  static final ValueNotifier<List<ProductDetails>> plans = ValueNotifier(const []);

  /// Last message for the paywall (empty = nothing to say).
  static final ValueNotifier<String> note = ValueNotifier('');

  static StreamSubscription<List<PurchaseDetails>>? _sub;
  static bool _started = false;

  /// A subscription confirmed by the store counts for this long without a new confirmation.
  static const _subGraceDays = 35;

  static Future<void> init() async {
    if (isLab || _started) return;
    _started = true;
    await _loadSaved();
    unawaited(_startStore());
    unawaited(_refreshTester());
  }

  // ---- saved state ----------------------------------------------------------------

  static int? _subConfirmed; // epoch seconds of the last store confirmation
  static String? _giftToken;

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  static Future<void> _loadSaved() async {
    final p = await SharedPreferences.getInstance();
    _subConfirmed = p.getInt('prem_sub_at');
    _giftToken = p.getString('prem_gift');
    _recompute();
  }

  static void _recompute() {
    final sub = _subConfirmed != null && _now - _subConfirmed! < _subGraceDays * 86400;
    final until = _giftToken == null ? null : _untilOf(_giftToken!);
    final gift = until != null && until > _now && _giftValid();
    pro.value = sub || gift;
    source.value = gift ? 'tester' : (sub ? 'sub' : 'free');
  }

  // ---- the store --------------------------------------------------------------------

  static Future<void> _startStore() async {
    try {
      final iap = InAppPurchase.instance;
      if (!await iap.isAvailable()) return;
      _sub ??= iap.purchaseStream.listen(_onPurchases, onError: (_) {});
      await loadPlans();
      await iap.restorePurchases();
    } catch (_) {
      // stays in the free part
    }
  }

  static Future<void> loadPlans() async {
    try {
      final r = await InAppPurchase.instance.queryProductDetails({productId});
      plans.value = r.productDetails;
    } catch (_) {
      plans.value = const [];
    }
  }

  static Future<void> _onPurchases(List<PurchaseDetails> list) async {
    for (final d in list) {
      if (d.productID != productId) continue;
      if (d.status == PurchaseStatus.purchased || d.status == PurchaseStatus.restored) {
        final p = await SharedPreferences.getInstance();
        _subConfirmed = _now;
        await p.setInt('prem_sub_at', _subConfirmed!);
        _recompute();
        note.value = '';
      } else if (d.status == PurchaseStatus.error) {
        note.value = 'store';
      }
      if (d.pendingCompletePurchase) {
        try {
          await InAppPurchase.instance.completePurchase(d);
        } catch (_) {}
      }
    }
  }

  /// Plan id of a store entry: 'monthly' / 'yearly' (the base plan), or '' when unknown.
  static String planOf(ProductDetails d) {
    if (d is GooglePlayProductDetails) {
      final offers = d.productDetails.subscriptionOfferDetails;
      final i = d.subscriptionIndex;
      if (offers != null && i != null && i >= 0 && i < offers.length) return offers[i].basePlanId;
    }
    return '';
  }

  static Future<void> buy(ProductDetails d) async {
    note.value = '';
    try {
      final param = GooglePlayPurchaseParam(productDetails: d);
      final ok = await InAppPurchase.instance.buyNonConsumable(purchaseParam: param);
      if (!ok) note.value = 'store';
    } catch (_) {
      note.value = 'store';
    }
  }

  static Future<void> restore() async {
    note.value = '';
    try {
      if (!await InAppPurchase.instance.isAvailable()) {
        note.value = 'store';
        return;
      }
      await InAppPurchase.instance.restorePurchases();
    } catch (_) {
      note.value = 'store';
    }
  }

  // ---- testers' gift -----------------------------------------------------------------

  static Uint8List? _pub;

  static Future<String> _deviceId() async {
    try {
      return await _ch.invokeMethod<String>('id') ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> _loadPub() async {
    if (_pub != null) return;
    final p = await SharedPreferences.getInstance();
    var k = p.getString('prem_pub');
    if (k == null) {
      final r = await http.get(Uri.parse('$worker/pubkey')).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return;
      k = (jsonDecode(r.body) as Map<String, dynamic>)['pub'] as String?;
      if (k == null) return;
      await p.setString('prem_pub', k);
    }
    _pub = base64Url.decode(base64Url.normalize(k));
  }

  /// End date (epoch seconds) inside the token, or null.
  static int? _untilOf(String t) {
    try {
      final body = utf8.decode(base64Url.decode(base64Url.normalize(t.split('.')[0])));
      return ((jsonDecode(body) as Map<String, dynamic>)['u'] as num).toInt();
    } catch (_) {
      return null;
    }
  }

  /// Checks the Worker's signature offline: "<payload>.<signature>", payload = {u: until, d: device}.
  static bool _giftValid() {
    final t = _giftToken;
    final k = _pub;
    if (t == null) return false;
    if (k == null) return true; // the key is not fetched yet (first start offline): trust the stored token
    try {
      final parts = t.split('.');
      final msg = Uint8List.fromList(utf8.encode(parts[0]));
      final sig = base64Url.decode(base64Url.normalize(parts[1]));
      return ed.verify(ed.PublicKey(k), msg, Uint8List.fromList(sig));
    } catch (_) {
      return false;
    }
  }

  /// "I'm a tester": Google sign-in, the Worker checks the address and answers with a token.
  /// Returns '' on success or a short code for the screen: not_listed, devices, expired, network, cancelled.
  static Future<String> tester() async {
    try {
      final gs = GoogleSignIn.instance;
      await gs.initialize(serverClientId: _webClientId);
      final account = await gs.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null) return 'network';
      final device = await _deviceId();
      final r = await http
          .post(Uri.parse('$worker/tester'),
              headers: {'content-type': 'application/json'},
              body: jsonEncode({'idToken': idToken, 'deviceId': device}))
          .timeout(const Duration(seconds: 20));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (r.statusCode != 200) return (j['error'] as String?) ?? 'network';
      await _loadPub();
      await _saveGift(j['token'] as String);
      return '';
    } on GoogleSignInException {
      return 'cancelled';
    } catch (_) {
      return 'network';
    }
  }

  static Future<void> _saveGift(String token) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('prem_gift', token);
    _giftToken = token;
    _recompute();
  }

  /// Renews the token every few days when there is a connection; offline the stored one keeps working
  /// until its end date.
  static Future<void> _refreshTester() async {
    final t = _giftToken;
    if (t == null) return;
    try {
      await _loadPub();
      _recompute();
      final p = await SharedPreferences.getInstance();
      final last = p.getInt('prem_gift_checked') ?? 0;
      if (_now - last < 3 * 86400) return;
      final r = await http
          .post(Uri.parse('$worker/refresh'),
              headers: {'content-type': 'application/json'},
              body: jsonEncode({'token': t, 'deviceId': await _deviceId()}))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        await _saveGift(j['token'] as String);
        await p.setInt('prem_gift_checked', _now);
      } else if (r.statusCode == 401 || r.statusCode == 403) {
        // revoked or ended
        await p.remove('prem_gift');
        _giftToken = null;
        _recompute();
      }
    } catch (_) {
      // no connection: keep what is stored
    }
  }
}
