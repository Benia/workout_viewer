// Runkee Worker: weather proxy (keeps the Visual Crossing key off the phones) and the
// gift for closed-test testers (Google sign-in -> signed "access until" token).
//
// Secrets (set by the deploy workflow): VC_KEY, TESTER_EMAILS (one address per line or comma-separated)
// Bindings: KV

const JSON_HEADERS = { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' };
const GOOGLE_CERTS = 'https://www.googleapis.com/oauth2/v3/certs';
const DAY = 86400;

const reply = (obj, status = 200) => new Response(JSON.stringify(obj), { status, headers: JSON_HEADERS });
const err = (status, code) => reply({ error: code }, status);

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === '/health') return reply({ ok: true });
      if (url.pathname === '/weather' && request.method === 'GET') return weather(url, request, env);
      if (url.pathname === '/pubkey' && request.method === 'GET') return pubkey(env);
      if (url.pathname === '/nonce' && request.method === 'POST') return nonce(env);
      if (url.pathname === '/subscription' && request.method === 'POST') return subscription(request, env);
      if (url.pathname === '/tester' && request.method === 'POST') return tester(request, env);
      if (url.pathname === '/refresh' && request.method === 'POST') return refresh(request, env);
      return err(404, 'not_found');
    } catch (e) {
      return err(500, 'server');
    }
  },
};

// ---------- helpers -----------------------------------------------------------------

const b64u = (buf) => {
  let s = '';
  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const unb64u = (s) => {
  s = s.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
};
const now = () => Math.floor(Date.now() / 1000);

function testers(env) {
  return new Set(
    String(env.TESTER_EMAILS || '')
      .split(/[\s,;]+/)
      .map((s) => s.trim().toLowerCase())
      .filter(Boolean),
  );
}

// ---------- weather -----------------------------------------------------------------

// Counts requests per day (overall and per address) so a leaked URL cannot use up the free quota.
async function allow(env, key, limit) {
  const day = new Date().toISOString().slice(0, 10);
  const k = `rate:${day}:${key}`;
  const n = parseInt((await env.KV.get(k)) || '0', 10);
  if (n >= limit) return false;
  await env.KV.put(k, String(n + 1), { expirationTtl: 2 * DAY });
  return true;
}

async function weather(url, request, env) {
  const lat = parseFloat(url.searchParams.get('lat'));
  const lon = parseFloat(url.searchParams.get('lon'));
  const from = url.searchParams.get('from'); // 2026-12-08T13:00:00
  const to = url.searchParams.get('to');
  const stamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/;
  if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) return err(400, 'bad_params');
  if (!stamp.test(from || '') || !stamp.test(to || '')) return err(400, 'bad_params');
  if (!env.VC_KEY) return err(503, 'no_key');

  const cache = caches.default;
  const cacheKey = new Request(`https://cache.runkee/weather/${lat.toFixed(3)},${lon.toFixed(3)}/${from}/${to}`);
  const hit = await cache.match(cacheKey);
  if (hit) return hit;

  const ip = request.headers.get('cf-connecting-ip') || 'unknown';
  if (!(await allow(env, `ip:${ip}`, 100)) || !(await allow(env, 'all', 800))) return err(429, 'limit');

  const upstream = new URL(
    `https://weather.visualcrossing.com/VisualCrossingWebServices/rest/services/timeline/${lat.toFixed(4)},${lon.toFixed(4)}/${from}/${to}`,
  );
  upstream.search = new URLSearchParams({
    unitGroup: 'metric',
    include: 'hours',
    timezone: 'Z',
    elements: 'datetimeEpoch,temp,feelslike,humidity,precip,cloudcover,windspeed,windgust,winddir',
    key: env.VC_KEY,
    contentType: 'json',
  }).toString();
  const r = await fetch(upstream.toString());
  if (!r.ok) return err(502, 'upstream');
  const res = new Response(await r.text(), {
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'public, max-age=86400' },
  });
  await cache.put(cacheKey, res.clone());
  return res;
}

// ---------- signing key (made on first use, kept in KV) ---------------------------------

async function signingKeys(env) {
  const saved = await env.KV.get('signkey', 'json');
  if (saved) {
    const priv = await crypto.subtle.importKey('jwk', saved.priv, { name: 'Ed25519' }, false, ['sign']);
    return { priv, pub: saved.pub };
  }
  const pair = await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const privJwk = await crypto.subtle.exportKey('jwk', pair.privateKey);
  const pub = b64u(await crypto.subtle.exportKey('raw', pair.publicKey));
  await env.KV.put('signkey', JSON.stringify({ priv: privJwk, pub }));
  return { priv: pair.privateKey, pub };
}

async function pubkey(env) {
  const { pub } = await signingKeys(env);
  return reply({ alg: 'Ed25519', pub });
}

async function makeToken(env, payload) {
  const { priv } = await signingKeys(env);
  const body = b64u(new TextEncoder().encode(JSON.stringify(payload)));
  const sig = await crypto.subtle.sign({ name: 'Ed25519' }, priv, new TextEncoder().encode(body));
  return `${body}.${b64u(sig)}`;
}

async function readToken(env, token) {
  const [body, sig] = String(token || '').split('.');
  if (!body || !sig) return null;
  const { pub } = await signingKeys(env);
  const key = await crypto.subtle.importKey('raw', unb64u(pub), { name: 'Ed25519' }, false, ['verify']);
  const ok = await crypto.subtle.verify({ name: 'Ed25519' }, key, unb64u(sig), new TextEncoder().encode(body));
  if (!ok) return null;
  return JSON.parse(new TextDecoder().decode(unb64u(body)));
}

// ---------- Google ID token ---------------------------------------------------------------

async function verifyGoogle(idToken, env) {
  const parts = String(idToken || '').split('.');
  if (parts.length !== 3) return null;
  const header = JSON.parse(new TextDecoder().decode(unb64u(parts[0])));
  const payload = JSON.parse(new TextDecoder().decode(unb64u(parts[1])));
  if (header.alg !== 'RS256') return null;
  const certs = await (await fetch(GOOGLE_CERTS, { cf: { cacheTtl: 3600, cacheEverything: true } })).json();
  const jwk = (certs.keys || []).find((k) => k.kid === header.kid);
  if (!jwk) return null;
  const key = await crypto.subtle.importKey('jwk', jwk, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
  const ok = await crypto.subtle.verify(
    'RSASSA-PKCS1-v1_5',
    key,
    unb64u(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!ok) return null;
  if (payload.aud !== env.WEB_CLIENT_ID) return null;
  if (payload.iss !== 'https://accounts.google.com' && payload.iss !== 'accounts.google.com') return null;
  if (!payload.exp || payload.exp < now()) return null;
  if (payload.email_verified !== true && payload.email_verified !== 'true') return null;
  return String(payload.email || '').toLowerCase();
}

// ---------- Play Integrity (is this a genuine, untampered Play copy?) --------------------
//
// Optional: only enforced once the PLAY_INTEGRITY_SA secret (a Google Cloud service
// account key, JSON, with the Play Integrity API role) is set. Without it the tester
// gift still works as before -- this only raises the bar once it is configured.

const pemToDer = (pem) => {
  const b64 = pem.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  return unb64u(b64.replace(/\+/g, '-').replace(/\//g, '_'));
};

async function saAccessToken(env, scope) {
  if (!env.PLAY_INTEGRITY_SA) return null;
  const cacheKey = `sa:token:${scope}`;
  const cached = await env.KV.get(cacheKey, 'json');
  if (cached && cached.exp > now() + 60) return cached.token;

  const sa = JSON.parse(env.PLAY_INTEGRITY_SA);
  const header = b64u(new TextEncoder().encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })));
  const iat = now();
  const claims = b64u(
    new TextEncoder().encode(
      JSON.stringify({
        iss: sa.client_email,
        scope,
        aud: 'https://oauth2.googleapis.com/token',
        iat,
        exp: iat + 3600,
      }),
    ),
  );
  const unsigned = `${header}.${claims}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(sa.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = b64u(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned)));
  const assertion = `${unsigned}.${sig}`;

  const r = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion }).toString(),
  });
  if (!r.ok) return null;
  const json = await r.json();
  await env.KV.put(cacheKey, JSON.stringify({ token: json.access_token, exp: iat + (json.expires_in || 3000) }));
  return json.access_token;
}

/// A short-lived, one-time value the app must echo inside its Play Integrity token
/// (ties the token to this one request so a captured token cannot be replayed).
async function nonce(env) {
  const n = b64u(crypto.getRandomValues(new Uint8Array(16)));
  await env.KV.put(`nonce:${n}`, '1', { expirationTtl: 300 });
  return reply({ nonce: n });
}

/// true/false/null (null: not configured, or the check itself failed -- treated as "skip",
/// never as "fail", so a Google outage cannot lock testers out of their own gift).
async function checkIntegrity(integrityToken, env) {
  if (env.INTEGRITY === 'off') return null; // TEMPORARY, for testing a hand-installed APK: turn back on before the public launch
  if (!env.PLAY_INTEGRITY_SA) return null;
  const token = await saAccessToken(env, 'https://www.googleapis.com/auth/playintegrity');
  if (!token) return null;
  try {
    const r = await fetch(
      `https://playintegrity.googleapis.com/v1/app.runkee:decodeIntegrityToken?key=`,
      { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify({ integrityToken }) },
    );
    if (!r.ok) return null;
    const { tokenPayloadExternal: p } = await r.json();
    if (!p) return false;
    const reqNonce = p.requestDetails && p.requestDetails.nonce;
    if (!reqNonce) return false;
    const seen = await env.KV.get(`nonce:${reqNonce}`);
    if (!seen) return false; // missing, reused, or expired
    await env.KV.delete(`nonce:${reqNonce}`);
    const pkg = p.appIntegrity && p.appIntegrity.packageName;
    const verdict = p.appIntegrity && p.appIntegrity.appRecognitionVerdict;
    const device = p.deviceIntegrity && p.deviceIntegrity.deviceRecognitionVerdict;
    if (pkg !== 'app.runkee') return false;
    if (verdict !== 'PLAY_RECOGNIZED') return false;
    if (!Array.isArray(device) || !device.includes('MEETS_DEVICE_INTEGRITY')) return false;
    return true;
  } catch (e) {
    return null;
  }
}

// ---------- subscription verification (optional, same PLAY_INTEGRITY_SA key) -------------
//
// Checks a purchase token against Google's own record of it (Android Publisher API)
// instead of trusting whatever the app on the phone claims. Needs the service account
// (see worker/README.md) also granted "View financial data" in Play Console -- API
// access -- for app.runkee. Without the secret this endpoint just answers "not
// configured" and the app falls back to its own 35-day local grace period, same as
// before this existed.

const PACKAGE_NAME = 'app.runkee';

async function subscription(request, env) {
  const { purchaseToken } = await request.json();
  if (!purchaseToken) return err(400, 'bad_params');
  if (!env.PLAY_INTEGRITY_SA) return err(503, 'not_configured');

  const token = await saAccessToken(env, 'https://www.googleapis.com/auth/androidpublisher');
  if (!token) return err(503, 'no_token');

  const r = await fetch(
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PACKAGE_NAME}` +
      `/purchases/subscriptionsv2/tokens/${encodeURIComponent(purchaseToken)}`,
    { headers: { authorization: `Bearer ${token}` } },
  );
  if (!r.ok) return err(r.status === 404 ? 404 : 502, 'upstream');
  const j = await r.json();

  const items = j.lineItems || [];
  const expiry = items.reduce((max, it) => {
    const t = it.expiryTime ? Date.parse(it.expiryTime) / 1000 : 0;
    return t > max ? t : max;
  }, 0);
  const live = ['SUBSCRIPTION_STATE_ACTIVE', 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD'].includes(j.subscriptionState);
  const until = live && expiry > now() ? Math.floor(expiry) : 0;

  const signed = await makeToken(env, { v: 1, u: until, s: j.subscriptionState || '', i: now() });
  return reply({ token: signed, until, state: j.subscriptionState || '' });
}

// ---------- tester gift ------------------------------------------------------------------

const normDevice = (d) => String(d || '').slice(0, 64);

async function tester(request, env) {
  const { idToken, deviceId, integrityToken } = await request.json();
  const device = normDevice(deviceId);
  if (!device) return err(400, 'bad_params');
  const email = await verifyGoogle(idToken, env);
  if (!email) return err(401, 'bad_token');
  if (!testers(env).has(email)) return err(403, 'not_listed');
  if ((await checkIntegrity(integrityToken, env)) === false) return err(403, 'integrity');

  const days = parseInt(env.TESTER_DAYS || '36500', 10);
  const maxDev = parseInt(env.MAX_DEVICES || '2', 10);
  const k = `t:${email}`;
  const rec = (await env.KV.get(k, 'json')) || { first: now(), devices: [] };
  const until = rec.first + days * DAY;
  if (until < now()) return err(403, 'expired');
  if (!rec.devices.includes(device)) {
    if (rec.devices.length >= maxDev) return err(403, 'devices');
    rec.devices.push(device);
  }
  await env.KV.put(k, JSON.stringify(rec));
  const token = await makeToken(env, { v: 1, u: until, d: device, i: now() });
  return reply({ token, until });
}

// A token the Worker issued earlier is renewed (same end date) while the address is still on the
// list and its record exists. The token holds the end date and the device id, not the address.
async function refresh(request, env) {
  const { token, deviceId } = await request.json();
  const p = await readToken(env, token);
  const device = normDevice(deviceId);
  if (!p || p.d !== device) return err(401, 'bad_token');
  if (p.u < now()) return err(403, 'expired');
  // revoked? the record of the address that owns the device must still list it
  const list = await env.KV.list({ prefix: 't:' });
  let alive = false;
  for (const { name } of list.keys) {
    const email = name.slice(2);
    if (!testers(env).has(email)) continue;
    const rec = await env.KV.get(name, 'json');
    if (rec && rec.devices.includes(device) && rec.first + parseInt(env.TESTER_DAYS || '36500', 10) * DAY === p.u) {
      alive = true;
      break;
    }
  }
  if (!alive) return err(403, 'revoked');
  const fresh = await makeToken(env, { v: 1, u: p.u, d: device, i: now() });
  return reply({ token: fresh, until: p.u });
}
