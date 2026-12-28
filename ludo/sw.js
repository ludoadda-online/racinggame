// Ludo Adda v110: Push-only Service Worker (no offline caching, so game updates stay instant).
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch { d = { title: 'লুডু আড্ডা', body: e.data ? e.data.text() : '' }; }
  const title = d.title || 'লুডু আড্ডা';
  const route = String(d.route || 'home');
  const url = d.url || `https://ludoadda.online/#/${route}`;
  const opts = {
    body: d.body || '',
    icon: d.icon || '/icon-192.png',
    badge: d.badge || '/icon-192.png',
    tag: d.tag || `ludo-${d.kind || 'news'}-${route}`,
    renotify: true,
    vibrate: [120, 60, 120],
    data: { route, url, kind: d.kind || 'admin' },
  };
  if (d.image && /^https:\/\//.test(d.image)) opts.image = d.image;
  e.waitUntil(self.registration.showNotification(title, opts));
});

self.addEventListener('notificationclick', e => {
  e.notification.close();
  const d = e.notification.data || {};
  const route = String(d.route || 'home');
  const target = d.url || `${self.location.origin}/#/${route}`;
  e.waitUntil((async () => {
    const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of wins) {
      if (c.url && c.url.startsWith(self.location.origin) && 'focus' in c) {
        await c.focus();
        try { c.postMessage({ type: 'ludo-push-open', route, kind: d.kind || '' }); } catch {}
        return;
      }
    }
    if (self.clients.openWindow) return self.clients.openWindow(target);
  })());
});
