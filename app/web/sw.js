// Offline support for the installed web app.
//
// App files (same origin): network first, so a new deploy shows up on the
// next launch; the cached copy is used when offline. Google Fonts files are
// cache first because their URLs never change. API calls are not touched:
// the app keeps its own offline copy of puzzles and progress.
const CACHE = 'crossword-daily-v1';
const FONT_HOSTS = ['fonts.gstatic.com', 'fonts.googleapis.com'];
const CORE = ['./', 'index.html', 'manifest.json', 'flutter_bootstrap.js', 'main.dart.js',
  'sqlite3.wasm', 'drift_worker.js', 'icons/Icon-192.png'];

self.addEventListener('install', (event) => {
  self.skipWaiting();
  // Best effort: a missing file must not stop the worker from installing.
  event.waitUntil(caches.open(CACHE).then((cache) =>
    Promise.all(CORE.map((url) => cache.add(url).catch(() => {})))));
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key !== CACHE) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (FONT_HOSTS.includes(url.hostname)) {
    event.respondWith(cacheFirst(req));
    return;
  }
  const scope = new URL(self.registration.scope);
  if (url.origin !== scope.origin || !url.pathname.startsWith(scope.pathname)) return;
  // When the API is served from the same origin, leave it alone.
  if (/^\/(v1|health|docs|openapi\.json)(\/|$)/.test(url.pathname)) return;
  event.respondWith(networkFirst(req));
});

async function networkFirst(req) {
  const cache = await caches.open(CACHE);
  try {
    const res = await fetch(req);
    if (res.status === 200) cache.put(req, res.clone());
    return res;
  } catch (err) {
    const hit = await cache.match(req, { ignoreSearch: true })
      || (req.mode === 'navigate' && await cache.match('./'));
    if (hit) return hit;
    throw err;
  }
}

async function cacheFirst(req) {
  const cache = await caches.open(CACHE);
  const hit = await cache.match(req);
  if (hit) return hit;
  const res = await fetch(req);
  if (res.status === 200 || res.type === 'opaque') cache.put(req, res.clone());
  return res;
}
