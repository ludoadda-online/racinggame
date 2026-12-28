// send-push: the admin panel calls this to send native push notifications to:
//   1) Android app (Firebase Cloud Messaging v1)
//   2) Browsers (Web Push RFC 8291 aes128gcm + VAPID ES256, pure Web Crypto — zero extra npm deps)
//
// Only accounts in public.admins may call this. This file stands alone so it can be pasted straight
// into Supabase Dashboard -> Edge Functions -> send-push.
//
// Body: { title, body?, image?, route?, kind?, segment?, user_id?, tournament_id?, channel?, tr? }
//   channel        both (default) | android | web
//   kind           admin | event | offer | tournament | challenge
//   segment        all | one | inactive3 | inactive7 | active_today | nobuy | buyers | no_play |
//                  high_coins | low_coins | tourney_players | tourney_one
//   tournament_id  uuid (required when segment = 'tourney_one')
//   route          home | shop | closet | tournaments | challenges | friends | notes | profile | online
//   image          optional https:// image URL
//   tr             { en: { title, body }, hi: {...}, ur: {...}, ar: {...} }
//
// Secrets (Supabase -> Edge Functions -> Secrets):
//   FIREBASE_SERVICE_ACCOUNT_JSON   (for Android FCM)
//   VAPID_PUBLIC_KEY                (for Browser Web Push — base64url 65-byte uncompressed P-256)
//   VAPID_PRIVATE_KEY               (for Browser Web Push — base64url 32-byte raw P-256 scalar)
//   VAPID_SUBJECT                   (optional, default mailto:admin@ludoadda.online)
import { createClient } from 'npm:@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

const enc = new TextEncoder();
const b64url = (data: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof data === 'string' ? enc.encode(data) : new Uint8Array(data);
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const fromB64url = (s: string): Uint8Array => {
  const pad = s.length % 4 ? '='.repeat(4 - (s.length % 4)) : '';
  const bin = atob(s.replace(/-/g, '+').replace(/_/g, '/') + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
};
const concat = (...arrs: Uint8Array[]) => {
  const total = arrs.reduce((n, a) => n + a.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const a of arrs) { out.set(a, off); off += a.length; }
  return out;
};

// ---------------- Android FCM v1 auth ----------------
type ServiceAccount = { client_email: string; private_key: string; project_id?: string; token_uri?: string };
function serviceAccount(): ServiceAccount {
  const raw = Deno.env.get('FIREBASE_SERVICE_ACCOUNT_JSON');
  if (!raw) throw new Error('FIREBASE_SERVICE_ACCOUNT_JSON not set');
  const sa = JSON.parse(raw);
  if (!sa.client_email || !sa.private_key || !sa.project_id) throw new Error('Invalid FIREBASE_SERVICE_ACCOUNT_JSON');
  return sa;
}
let cachedFcm: { token: string; until: number } | null = null;
async function googleToken(sa: ServiceAccount): Promise<string> {
  if (cachedFcm && cachedFcm.until > Date.now()) return cachedFcm.token;
  const now = Math.floor(Date.now() / 1000);
  const aud = sa.token_uri || 'https://oauth2.googleapis.com/token';
  const head = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claim = b64url(JSON.stringify({ iss: sa.client_email, scope: 'https://www.googleapis.com/auth/firebase.messaging', aud, iat: now, exp: now + 3600 }));
  const pem = sa.private_key.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(pem), c => c.charCodeAt(0));
  const k = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', k, enc.encode(head + '.' + claim));
  const r = await fetch(aud, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: head + '.' + claim + '.' + b64url(sig) }),
  });
  const d = await r.json();
  if (!r.ok || !d.access_token) throw new Error('google token: ' + (d.error_description || d.error || r.status));
  cachedFcm = { token: d.access_token, until: Date.now() + (Number(d.expires_in || 3600) - 60) * 1000 };
  return d.access_token;
}

// ---------------- Browser Web Push (RFC 8291 aes128gcm + VAPID ES256) ----------------
async function hmacSha256(keyBytes: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey('raw', keyBytes, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', key, data));
}

async function importVapidKey(pubB64: string, privB64: string): Promise<CryptoKey> {
  const pub = fromB64url(pubB64.trim());
  if (pub.length !== 65 || pub[0] !== 4) throw new Error('Invalid VAPID_PUBLIC_KEY (need 65-byte uncompressed P-256)');
  const x = b64url(pub.slice(1, 33));
  const y = b64url(pub.slice(33, 65));
  const d = privB64.trim();
  return crypto.subtle.importKey(
    'jwk',
    { kty: 'EC', crv: 'P-256', x, y, d, key_ops: ['sign'], ext: true },
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );
}

async function vapidHeader(endpoint: string, pubB64: string, vapidKey: CryptoKey, subject: string): Promise<string> {
  const aud = new URL(endpoint).origin;
  const exp = Math.floor(Date.now() / 1000) + 12 * 3600;
  const head = b64url(JSON.stringify({ typ: 'JWT', alg: 'ES256' }));
  const claim = b64url(JSON.stringify({ aud, exp, sub: subject }));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, vapidKey, enc.encode(head + '.' + claim)));
  return `vapid t=${head}.${claim}.${b64url(sig)}, k=${pubB64}`;
}

async function encryptWebPush(payloadJson: string, uaPubB64: string, authB64: string): Promise<Uint8Array> {
  const uaPub = fromB64url(uaPubB64);
  const authSecret = fromB64url(authB64);
  if (uaPub.length !== 65 || uaPub[0] !== 4) throw new Error('bad p256dh');
  const uaKey = await crypto.subtle.importKey('raw', uaPub, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const asPair = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
  const asPub = new Uint8Array(await crypto.subtle.exportKey('raw', asPair.publicKey));
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, asPair.privateKey, 256));

  const prkKey = await hmacSha256(authSecret, shared);
  const keyInfo = concat(enc.encode('WebPush: info\0'), uaPub, asPub);
  const ikm = await hmacSha256(prkKey, concat(keyInfo, new Uint8Array([1])));

  const salt = crypto.getRandomValues(new Uint8Array(16));
  const prk = await hmacSha256(salt, ikm);
  const cek = (await hmacSha256(prk, concat(enc.encode('Content-Encoding: aes128gcm\0'), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmacSha256(prk, concat(enc.encode('Content-Encoding: nonce\0'), new Uint8Array([1])))).slice(0, 12);

  const plaintext = concat(enc.encode(payloadJson), new Uint8Array([2]));
  const aesKey = await crypto.subtle.importKey('raw', cek, { name: 'AES-GCM' }, false, ['encrypt']);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, aesKey, plaintext));

  const header = new Uint8Array(21 + asPub.length);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, 4096, false);
  header[20] = asPub.length;
  header.set(asPub, 21);
  return concat(header, ct);
}

const KINDS = ['admin', 'event', 'offer', 'tournament', 'challenge'];
const CHANNELS = ['both', 'android', 'web'];
const SEGMENTS = ['all', 'one', 'inactive3', 'inactive7', 'active_today', 'nobuy', 'buyers', 'no_play', 'high_coins', 'low_coins', 'tourney_players', 'tourney_one'];
const ROUTES = ['home', 'shop', 'closet', 'tournaments', 'challenges', 'friends', 'notes', 'profile', 'online'];
const UUID_RX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'method' }, 405);
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const asUser = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') || '' } },
    });
    const { data: { user } } = await asUser.auth.getUser();
    if (!user) return json({ ok: false, reason: 'login' }, 401);
    const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const { data: isAdmin } = await admin.from('admins').select('user_id').eq('user_id', user.id).maybeSingle();
    if (!isAdmin) return json({ ok: false, reason: 'not admin' }, 403);

    const b = await req.json();
    const title = String(b.title || '').trim(), body = String(b.body || '').trim();
    const kind = KINDS.includes(b.kind) ? b.kind : 'admin';
    const channel = CHANNELS.includes(b.channel) ? b.channel : 'both';
    const segment = SEGMENTS.includes(b.segment) ? b.segment : (b.user_id ? 'one' : 'all');
    const route = ROUTES.includes(b.route) ? b.route : 'home';
    const image = typeof b.image === 'string' && /^https:\/\/[^\s"'<>]{4,500}$/.test(b.image) ? b.image : '';
    const userId = segment === 'one' ? String(b.user_id || '') : null;
    const tid = segment === 'tourney_one' && UUID_RX.test(String(b.tournament_id || '')) ? String(b.tournament_id) : null;
    if (!title || title.length > 120 || body.length > 500) return json({ ok: false, reason: 'bad request' }, 400);
    if (segment === 'one' && !UUID_RX.test(userId || '')) return json({ ok: false, reason: 'no player' }, 400);
    if (segment === 'tourney_one' && !tid) return json({ ok: false, reason: 'no tournament' }, 400);

    const words: Record<string, { title: string; body: string }> = {};
    if (b.tr && typeof b.tr === 'object') for (const l of ['en', 'hi', 'ur', 'ar']) {
      const x = b.tr[l];
      const t = x && typeof x.title === 'string' ? x.title.trim().slice(0, 120) : '';
      if (t) words[l] = { title: t, body: typeof x.body === 'string' ? x.body.trim().slice(0, 500) : body };
    }
    const pickWords = (lang?: string) => (lang && words[lang]) || (lang && lang !== 'bn' && words.en) || { title, body };
    const promo = kind === 'offer' || kind === 'event';

    let sent = 0, failed = 0, targets = 0, androidError = '';
    let webSent = 0, webFailed = 0, webTargets = 0, webError = '';

    // ---- 1) Android FCM ----
    if (channel === 'both' || channel === 'android') {
      try {
        const sa = serviceAccount();
        const access = await googleToken(sa);
        const fcmUrl = `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`;
        let after: string | null = null;
        for (;;) {
          const { data: rows, error } = await admin.rpc('admin_push_targets', {
            p_segment: segment, p_user: userId, p_promo: promo, p_after: after, p_limit: 500, p_tid: tid,
          });
          if (error) throw error;
          if (!rows || !rows.length) break;
          targets += rows.length;
          for (let i = 0; i < rows.length; i += 20) {
            await Promise.all(rows.slice(i, i + 20).map(async (r: { id: string; push_token: string; lang?: string }) => {
              const w = pickWords(r.lang);
              const notification: Record<string, string> = { title: w.title, body: w.body };
              if (image) notification.image = image;
              const res = await fetch(fcmUrl, {
                method: 'POST',
                headers: { Authorization: `Bearer ${access}`, 'Content-Type': 'application/json' },
                body: JSON.stringify({
                  message: {
                    token: r.push_token, notification,
                    data: { kind, route, ...(tid ? { tid } : {}) },
                    android: { priority: 'high', notification: { channel_id: 'news', ...(image ? { image } : {}) } },
                  },
                }),
              });
              if (res.ok) { sent++; return; }
              failed++;
              if (res.status === 404 || res.status === 410) {
                await admin.from('profiles').update({ push_token: null }).eq('id', r.id);
              }
            }));
          }
          if (rows.length < 500) break;
          after = rows[rows.length - 1].id;
        }
      } catch (e) {
        androidError = String((e as Error)?.message || e);
        console.error('android push:', androidError);
      }
    }

    // ---- 2) Browser Web Push ----
    if (channel === 'both' || channel === 'web') {
      try {
        const pub = Deno.env.get('VAPID_PUBLIC_KEY') || '';
        const priv = Deno.env.get('VAPID_PRIVATE_KEY') || '';
        const subject = Deno.env.get('VAPID_SUBJECT') || 'mailto:admin@ludoadda.online';
        if (!pub || !priv) throw new Error('VAPID_PUBLIC_KEY / VAPID_PRIVATE_KEY not set');
        const vapidKey = await importVapidKey(pub, priv);
        let after: string | null = null;
        for (;;) {
          const { data: rows, error } = await admin.rpc('admin_web_push_targets', {
            p_segment: segment, p_user: userId, p_promo: promo, p_after: after, p_limit: 500, p_tid: tid,
          });
          if (error) throw error;
          if (!rows || !rows.length) break;
          webTargets += rows.length;
          for (let i = 0; i < rows.length; i += 20) {
            await Promise.all(rows.slice(i, i + 20).map(async (r: { sub_id: string; endpoint: string; p256dh: string; auth: string; lang?: string }) => {
              try {
                const w = pickWords(r.lang);
                const payload = JSON.stringify({
                  title: w.title, body: w.body, icon: 'https://ludoadda.online/icon-192.png',
                  badge: 'https://ludoadda.online/icon-192.png', image: image || undefined,
                  kind, route, tag: `ludo-${kind}-${route}`, url: `https://ludoadda.online/#/${route}`,
                });
                const bodyBytes = await encryptWebPush(payload, r.p256dh, r.auth);
                const authHdr = await vapidHeader(r.endpoint, pub.trim(), vapidKey, subject);
                const res = await fetch(r.endpoint, {
                  method: 'POST',
                  headers: {
                    Authorization: authHdr,
                    'Content-Encoding': 'aes128gcm',
                    'Content-Type': 'application/octet-stream',
                    TTL: '86400',
                    Urgency: 'high',
                  },
                  body: bodyBytes,
                });
                if (res.ok || res.status === 201) { webSent++; return; }
                webFailed++;
                if (res.status === 404 || res.status === 410) {
                  await admin.from('web_push_subs').delete().eq('id', r.sub_id);
                }
              } catch {
                webFailed++;
              }
            }));
          }
          if (rows.length < 500) break;
          after = rows[rows.length - 1].sub_id;
        }
      } catch (e) {
        webError = String((e as Error)?.message || e);
        console.error('web push:', webError);
      }
    }

    return json({
      ok: true, channel, sent, failed, targets,
      web_sent: webSent, web_failed: webFailed, web_targets: webTargets,
      ...(androidError ? { android_error: androidError } : {}),
      ...(webError ? { web_error: webError } : {}),
    });
  } catch (e) {
    console.error(e);
    return json({ ok: false, reason: 'error', detail: String((e as Error)?.message || e) }, 500);
  }
});
