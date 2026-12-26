// verify-purchase: the app sends { productId, token } after a Google Play
// purchase. This checks the purchase with Google, adds the coins once,
// and tells Google the coins were delivered (consume), so the pack can be
// bought again.
//
// Secrets (supabase secrets set ...):
//   PLAY_SERVICE_ACCOUNT_JSON  service account key with access to your app in Play Console
//   PLAY_PACKAGE_NAME          optional, defaults to com.ludoadda.aue
// SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are set by Supabase itself.
import { createClient } from 'npm:@supabase/supabase-js@2';

// v97: the shared Google helpers are copied in here, so this one file can be pasted into Supabase's
// dashboard editor (Edge Functions > Deploy a new function > Via Editor) with nothing else to add.

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
}

type ServiceAccount = { client_email: string; private_key: string; project_id?: string; token_uri?: string };

function serviceAccount(envName: string): ServiceAccount {
  const raw = Deno.env.get(envName);
  if (!raw) throw new Error(`secret ${envName} is not set`);
  const sa = JSON.parse(raw);
  if (!sa.client_email || !sa.private_key) throw new Error(`secret ${envName} is not a service account key`);
  return sa;
}

const b64url = (data: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof data === 'string' ? new TextEncoder().encode(data) : new Uint8Array(data);
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};

const cache = new Map<string, { token: string; until: number }>();

/** OAuth access token for one scope, cached until a minute before it runs out. */
async function googleToken(sa: ServiceAccount, scope: string): Promise<string> {
  const key = sa.client_email + ' ' + scope;
  const hit = cache.get(key);
  if (hit && hit.until > Date.now()) return hit.token;

  const now = Math.floor(Date.now() / 1000);
  const aud = sa.token_uri || 'https://oauth2.googleapis.com/token';
  const head = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claim = b64url(JSON.stringify({ iss: sa.client_email, scope, aud, iat: now, exp: now + 3600 }));
  const pem = sa.private_key.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(pem), c => c.charCodeAt(0));
  const k = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', k, new TextEncoder().encode(head + '.' + claim));
  const jwt = head + '.' + claim + '.' + b64url(sig);

  const r = await fetch(aud, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: jwt }),
  });
  const d = await r.json();
  if (!r.ok || !d.access_token) throw new Error('google token: ' + (d.error_description || d.error || r.status));
  cache.set(key, { token: d.access_token, until: Date.now() + (Number(d.expires_in || 3600) - 60) * 1000 });
  return d.access_token;
}


const API = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/';

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'method' }, 405);
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    // who is asking: the player's own login
    const asUser = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') || '' } },
    });
    const { data: { user } } = await asUser.auth.getUser();
    if (!user) return json({ ok: false, reason: 'login' }, 401);

    const { productId, token } = await req.json();
    if (typeof productId !== 'string' || !/^[a-z0-9][a-z0-9._]{0,99}$/.test(productId) || typeof token !== 'string' || token.length < 10 || token.length > 4000) {
      return json({ ok: false, reason: 'bad request' }, 400);
    }

    const pkg = Deno.env.get('PLAY_PACKAGE_NAME') || 'com.ludoadda.aue';
    const access = await googleToken(serviceAccount('PLAY_SERVICE_ACCOUNT_JSON'), 'https://www.googleapis.com/auth/androidpublisher');
    const base = `${API}${encodeURIComponent(pkg)}/purchases/products/${encodeURIComponent(productId)}/tokens/${encodeURIComponent(token)}`;
    const g = await fetch(base, { headers: { Authorization: `Bearer ${access}` } });
    const p = await g.json();
    // v97: the reason shows in Supabase > Edge Functions > verify-purchase > Logs
    if (!g.ok) { console.warn('google refused', g.status, productId, p?.error?.message); return json({ ok: false, reason: 'google', detail: p?.error?.message || g.status }, 400); }

    // 0 = paid, 1 = cancelled, 2 = pending
    if (p.purchaseState === 2) return json({ ok: false, reason: 'pending' });
    if (p.purchaseState !== 0) { console.warn('not paid', productId, p.purchaseState); return json({ ok: false, reason: 'not paid' }); }
    // the app puts the player's id in the purchase; it must be this player
    if (p.obfuscatedExternalAccountId && p.obfuscatedExternalAccountId !== user.id) return json({ ok: false, reason: 'other account' }, 403);

    const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const order = p.orderId || ('token:' + token.slice(0, 120));
    const { data, error } = await admin.rpc('credit_purchase', { p_user: user.id, p_order: order, p_product: productId, p_token: token });
    if (error) { console.warn('credit failed', productId, error.message); return json({ ok: false, reason: 'credit', detail: error.message }, 500); }

    // consumed = Google knows the coins were given (0 = not yet)
    if (p.consumptionState === 0) {
      const c = await fetch(base + ':consume', { method: 'POST', headers: { Authorization: `Bearer ${access}` } });
      if (!c.ok) console.warn('consume failed', c.status, await c.text());
    }
    console.log('credited', productId, data.duplicate ? 'already' : data.added);
    return json({ ok: true, added: data.duplicate ? 0 : data.added, coins: data.coins });
  } catch (e) {
    console.error(e);
    return json({ ok: false, reason: 'error', detail: String(e?.message || e) }, 500);
  }
});
