import 'dart:async';
import 'dart:convert';

import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart' show PricingPhaseWrapper;
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../flavor.dart';

/// The app's name with what it is now: Free, Premium, or the testers' gift.
String appNameFor(String source) => switch (source) {
      'lab' => 'Runkee Lab',
      'sub' => 'Runkee Premium',
      'tester' => 'Runkee Premium (Privileged)',
      _ => 'Runkee Free',
    };

/// What the person may use: Runkee Lab is open, Runkee for Google Play has a free part and a
/// subscription ("Premium"); testers of the closed test get Premium as a gift (TESTER_DAYS, now 100 years = no practical end).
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
    unawaited(_refreshSub());
  }

  // ---- saved state ----------------------------------------------------------------

  static int? _subConfirmed; // epoch seconds of the last store confirmation (Play Billing, on this phone)
  static String? _giftToken;
  static String? _subToken; // signed by the Worker, from Google's own record of the purchase

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  static Future<void> _loadSaved() async {
    final p = await SharedPreferences.getInstance();
    _subConfirmed = p.getInt('prem_sub_at');
    _giftToken = p.getString('prem_gift');
    _subToken = p.getString('prem_sub_token');
    _recompute();
  }

  /// null: no signed verdict yet (not configured, offline since purchase, or a bad token) --
  /// then the local 35-day grace decides. true/false: Google's own record, just checked.
  static bool? _serverSubActive() {
    final t = _subToken;
    if (t == null || !_tokenValid(t)) return null;
    final u = _untilOf(t);
    return u == null ? null : u > _now;
  }

  static void _recompute() {
    final localSub = _subConfirmed != null && _now - _subConfirmed! < _subGraceDays * 86400;
    final sub = _serverSubActive() ?? localSub;
    final until = _giftToken == null ? null : _untilOf(_giftToken!);
    final gift = until != null && until > _now && _tokenValid(_giftToken!);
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
      // Google lists every base plan and every offer on it as its own entry: keep one per
      // base plan, the free-trial offer when Google offers it to this user (it is left out
      // once the trial has been used), else the plain plan
      final best = <String, ProductDetails>{};
      for (final d in r.productDetails) {
        final plan = planOf(d);
        final cur = best[plan];
        if (cur == null || (hasTrial(d) && !hasTrial(cur))) best[plan] = d;
      }
      plans.value = best.values.toList();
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
        // confirm with Google's own record as soon as there is a connection
        unawaited(_verifyPurchase(d.verificationData.serverVerificationData));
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

  /// The entry carries the free-trial offer (a free first phase).
  static bool hasTrial(ProductDetails d) {
    if (d is GooglePlayProductDetails) {
      final offers = d.productDetails.subscriptionOfferDetails;
      final i = d.subscriptionIndex;
      if (offers != null && i != null && i >= 0 && i < offers.length) {
        return offers[i].offerId != null &&
            offers[i].pricingPhases.any((ph) => ph.priceAmountMicros == 0);
      }
    }
    return false;
  }

  /// The recurring price (with a trial, Google's own price field holds the free first phase).
  static String priceOf(ProductDetails d) {
    final ph = _lastPhase(d);
    return ph?.formattedPrice ?? d.price;
  }

  static double rawPriceOf(ProductDetails d) {
    final ph = _lastPhase(d);
    return ph == null ? d.rawPrice : ph.priceAmountMicros / 1e6;
  }

  static PricingPhaseWrapper? _lastPhase(ProductDetails d) {
    if (d is GooglePlayProductDetails) {
      final offers = d.productDetails.subscriptionOfferDetails;
      final i = d.subscriptionIndex;
      if (offers != null && i != null && i >= 0 && i < offers.length && offers[i].pricingPhases.isNotEmpty) {
        return offers[i].pricingPhases.last;
      }
    }
    return null;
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

  /// Checks the Worker's signature offline: "<payload>.<signature>". Used for both the
  /// tester gift and the signed subscription verdict -- same key, same format.
  static bool _tokenValid(String t) {
    final k = _pub;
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

  static const _integrityCh = MethodChannel('runkee/integrity');

  /// A Play Integrity token proving this is an untampered Play copy, tied to a one-time
  /// nonce from the Worker. '' when the Worker has not asked for one (not yet set up) or
  /// the device/Play Services cannot produce one -- the Worker treats that as "skip", not
  /// "fail", so this never blocks the gift on its own.
  static Future<String> _integrityToken() async {
    try {
      final nr = await http
          .post(Uri.parse('$worker/nonce'))
          .timeout(const Duration(seconds: 10));
      if (nr.statusCode != 200) return '';
      final nonce = (jsonDecode(nr.body) as Map<String, dynamic>)['nonce'] as String?;
      if (nonce == null) return '';
      final token = await _integrityCh.invokeMethod<String>('token', {'nonce': nonce});
      return token ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 'cancelled' only when the person closed Google's window; anything else is 'signin:<code>'.
  /// Google reports its own refusals as "cancelled" too: "[16] Account reauth failed." is a
  /// signing key it does not know.
  @visibleForTesting
  static String signInError(GoogleSignInException e) {
    final d = e.description ?? '';
    if (e.code == GoogleSignInExceptionCode.canceled &&
        (d.isEmpty || RegExp(r'cancell?ed by (the )?user', caseSensitive: false).hasMatch(d))) {
      return 'cancelled';
    }
    return 'signin:${RegExp(r'\[(\d+)\]').firstMatch(d)?.group(1) ?? e.code.name}';
  }

  /// "I'm a tester": Google sign-in, the Worker checks the address and answers with a token.
  /// Returns '' on success or a short code for the screen: not_listed, devices, expired, network, cancelled, signin:<code>.
  static Future<String> tester() async {
    try {
      final gs = GoogleSignIn.instance;
      await gs.initialize(serverClientId: _webClientId);
      final account = await gs.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null) return 'network';
      final device = await _deviceId();
      final integrityToken = await _integrityToken();
      final r = await http
          .post(Uri.parse('$worker/tester'),
              headers: {'content-type': 'application/json'},
              body: jsonEncode({'idToken': idToken, 'deviceId': device, 'integrityToken': integrityToken}))
          .timeout(const Duration(seconds: 20));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (r.statusCode != 200) return (j['error'] as String?) ?? 'network';
      await _loadPub();
      await _saveGift(j['token'] as String);
      return '';
    } on GoogleSignInException catch (e) {
      return signInError(e);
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

  // ---- subscription, confirmed against Google's own record -----------------------------

  /// Asks the Worker to check this purchase token against Google's record (Android
  /// Publisher API) and stores the signed verdict. Never downgrades Premium on its own
  /// when the check cannot be made (no connection, Worker not yet set up): the existing
  /// 35-day local grace keeps covering that case, this only strengthens it once online.
  static Future<void> _verifyPurchase(String purchaseToken) async {
    if (purchaseToken.isEmpty) return;
    try {
      await _loadPub();
      final r = await http
          .post(Uri.parse('$worker/subscription'),
              headers: {'content-type': 'application/json'},
              body: jsonEncode({'purchaseToken': purchaseToken}))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return; // 503 "not_configured" included: nothing to store
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final p = await SharedPreferences.getInstance();
      await p.setString('prem_sub_token', j['token'] as String);
      await p.setString('prem_sub_purchase_token', purchaseToken);
      _subToken = j['token'] as String;
      _recompute();
    } catch (_) {
      // no connection: the local grace period keeps Premium working until it next succeeds
    }
  }

  /// Re-checks every few days while there is a connection, same purchase token as before
  /// (subscriptions renew under the same token; Google's record reflects the new period).
  static Future<void> _refreshSub() async {
    final p = await SharedPreferences.getInstance();
    final token = p.getString('prem_sub_purchase_token');
    if (token == null) return;
    final last = p.getInt('prem_sub_checked') ?? 0;
    if (_now - last < 3 * 86400) return;
    await _verifyPurchase(token);
    await p.setInt('prem_sub_checked', _now);
  }
}
