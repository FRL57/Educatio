// Service worker d'Educatio : l'appli marche aussi sans connexion.
// Fichier généré par build.py à partir de sw.template.js : ne pas modifier sw.js à la main.
const CACHE = 'educatio-__VERSION__';
const FICHIERS = ['./', 'index.html', 'manifest.webmanifest', 'icons/apple-touch-icon.png', 'icons/icon-192.png', 'icons/icon-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(FICHIERS)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(cles => Promise.all(cles.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

// Rappels de la série de jours (envoyés par la fonction serveur « rappels »)
self.addEventListener('push', e => {
  let m = {};
  try { m = e.data ? e.data.json() : {}; } catch (err) { m = { body: e.data && e.data.text() }; }
  e.waitUntil(self.registration.showNotification(m.title || 'Educatio', {
    body: m.body || 'Fais ta série du jour !', icon: 'icons/icon-192.png', badge: 'icons/icon-192.png', tag: 'serie-jours',
  }));
});
// Toucher la notification ouvre l'appli (ou la remet devant si elle est déjà ouverte)
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(fenetres => {
    const f = fenetres.find(c => 'focus' in c);
    return f ? f.focus() : self.clients.openWindow('./');
  }));
});

self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET') return;
  // Polices Google et bibliothèque Supabase : depuis le cache d'abord
  if (url.hostname.endsWith('fonts.googleapis.com') || url.hostname.endsWith('fonts.gstatic.com') || url.hostname === 'cdn.jsdelivr.net') {
    e.respondWith(caches.match(e.request).then(r => r || fetch(e.request).then(rep => {
      const copie = rep.clone();
      caches.open(CACHE).then(c => c.put(e.request, copie));
      return rep;
    })));
    return;
  }
  if (url.origin !== location.origin) return;
  // Fichiers de l'appli : réseau d'abord (pour avoir la dernière version), cache si hors ligne
  e.respondWith(fetch(e.request).then(rep => {
    const copie = rep.clone();
    caches.open(CACHE).then(c => c.put(e.request, copie));
    return rep;
  }).catch(() => caches.match(e.request).then(r => r || caches.match('index.html'))));
});
