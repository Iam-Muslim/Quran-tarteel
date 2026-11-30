// Ready-to-use Flutter Web Service Worker template for quran_tarteel apps.
// Copy to your app's `web/sw.js` and register it if your host does not
// already emit Cross-Origin-Opener-Policy / Cross-Origin-Embedder-Policy headers
// or if you need offline asset caching without breaking quranlab_tajweedformer CDN fetches.

const CACHE_NAME = 'quran-tarteel-app-v1';

const STATIC_PRECACHE = [
  './',
  'index.html',
  'manifest.json',
  'flutter_bootstrap.js',
  'version.json',
];

self.addEventListener('install', (event) => {
  self.skipWaiting();
  event.waitUntil(
    caches.open(CACHE_NAME).then(async (cache) => {
      await Promise.allSettled(
        STATIC_PRECACHE.map((url) =>
          cache.add(url).catch(() => {})
        )
      );
    })
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))
        )
      )
      .then(() => self.clients.claim())
  );
});

function addIsolationHeaders(response) {
  if (!response || response.status !== 200 || response.type === 'opaque' || response.bodyUsed) {
    return response;
  }
  if (response.headers.get('Cross-Origin-Opener-Policy') === 'same-origin') {
    return response;
  }
  try {
    const headers = new Headers(response.headers);
    headers.set('Cross-Origin-Opener-Policy', 'same-origin');
    headers.set('Cross-Origin-Embedder-Policy', 'credentialless');
    headers.set('Cross-Origin-Resource-Policy', 'cross-origin');
    return new Response(response.body, {
      status: response.status,
      statusText: response.statusText,
      headers,
    });
  } catch (_) {
    return response;
  }
}

function ensureWasmMime(response, url) {
  if (!response || response.type === 'opaque' || response.bodyUsed) {
    return response;
  }
  if (url.pathname.endsWith('.wasm') && response.headers.get('Content-Type') !== 'application/wasm') {
    try {
      const headers = new Headers(response.headers);
      headers.set('Content-Type', 'application/wasm');
      return new Response(response.body, {
        status: response.status,
        statusText: response.statusText,
        headers,
      });
    } catch (_) {
      return response;
    }
  }
  return response;
}

self.addEventListener('fetch', (event) => {
  if (event.request.method !== 'GET') return;

  const url = new URL(event.request.url);

  // Never intercept cross-origin requests (QuranLab SDK iframe/model CDN/audio streams).
  if (url.origin !== self.location.origin) return;

  const isEntryAsset =
    event.request.mode === 'navigate' ||
    url.pathname.endsWith('/flutter_bootstrap.js') ||
    url.pathname.endsWith('/version.json') ||
    url.pathname.endsWith('/manifest.json');

  if (isEntryAsset) {
    event.respondWith(
      fetch(event.request)
        .then((res) => {
          if (res && res.status === 200) {
            const clone = res.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(event.request, clone));
          }
          return addIsolationHeaders(res);
        })
        .catch(async () => {
          const cached =
            (await caches.match(event.request, { ignoreSearch: true })) ||
            (await caches.match('index.html')) ||
            (await caches.match('./'));
          return cached ? addIsolationHeaders(cached) : Response.error();
        })
    );
    return;
  }

  event.respondWith(
    caches.match(event.request, { ignoreSearch: true }).then((cached) => {
      if (cached) return ensureWasmMime(addIsolationHeaders(cached), url);
      return fetch(event.request).then((res) => {
        if (res && res.status === 200) {
          const clone = res.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(event.request, clone));
        }
        return ensureWasmMime(addIsolationHeaders(res), url);
      });
    })
  );
});
