// Ludo Adda v110: Browser native Web Push helper (Chrome, Edge, Firefox, Android Chrome, iOS PWA).
// Never runs inside the Capacitor Android app (which uses Firebase FCM via native.js).
const b64ToBytes = (b64) => {
  const s = String(b64 || '').trim().replace(/-/g, '+').replace(/_/g, '/');
  const pad = s.length % 4 ? '='.repeat(4 - (s.length % 4)) : '';
  const bin = atob(s + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
};
const bufToB64url = (buf) => {
  const bytes = new Uint8Array(buf);
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};

export const webPush = {
  on: false,
  swReg: null,
  supported() {
    return typeof window !== 'undefined'
      && 'serviceWorker' in navigator
      && 'PushManager' in window
      && 'Notification' in window
      && window.isSecureContext;
  },
  async reg() {
    if (!this.supported()) return null;
    if (this.swReg) return this.swReg;
    try {
      this.swReg = await navigator.serviceWorker.register('/sw.js', { scope: '/' });
      await navigator.serviceWorker.ready;
      return this.swReg;
    } catch (e) {
      console.warn('webpush sw', e);
      return null;
    }
  },
  async saveSub(sub, cloud) {
    if (!sub || !cloud) return false;
    const j = sub.toJSON();
    if (!j || !j.endpoint || !j.keys || !j.keys.p256dh || !j.keys.auth) return false;
    await cloud.rpc('set_web_push_sub', {
      p_endpoint: j.endpoint,
      p_p256dh: j.keys.p256dh,
      p_auth: j.keys.auth,
      p_ua: String(navigator.userAgent || '').slice(0, 200),
    });
    this.on = true;
    return true;
  },
  async syncExisting(cloud, vapidPub) {
    if (!this.supported() || !vapidPub || Notification.permission !== 'granted') return false;
    const r = await this.reg();
    if (!r) return false;
    const sub = await r.pushManager.getSubscription();
    if (!sub) return false;
    try { return await this.saveSub(sub, cloud); } catch { return false; }
  },
  async start(cloud, vapidPub) {
    if (!this.supported()) return 'unsupported';
    if (!vapidPub || vapidPub.length < 40) return 'unconfigured';
    try {
      let perm = Notification.permission;
      if (perm === 'default') perm = await Notification.requestPermission();
      if (perm !== 'granted') return perm;
      const r = await this.reg();
      if (!r) return 'error';
      let sub = await r.pushManager.getSubscription();
      if (!sub) {
        sub = await r.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: b64ToBytes(vapidPub),
        });
      }
      await this.saveSub(sub, cloud);
      return 'granted';
    } catch (e) {
      console.warn('webpush start', e);
      return 'error';
    }
  },
  async stop(cloud) {
    this.on = false;
    if (!this.supported()) return;
    try {
      const r = await this.reg();
      const sub = r && await r.pushManager.getSubscription();
      const ep = sub ? sub.endpoint : '';
      if (sub) await sub.unsubscribe().catch(() => {});
      if (cloud) await cloud.rpc('remove_web_push_sub', { p_endpoint: ep }).catch(() => {});
    } catch (e) {
      console.warn('webpush stop', e);
    }
  },
};
