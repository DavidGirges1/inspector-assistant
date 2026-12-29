// Generated for a single static release. Never store request or user data here.
const digestByPath = __INSPECTOR_ASSETS__;
const shellVersion = '__INSPECTOR_VERSION__';
const appVersion = '__INSPECTOR_APP_VERSION__';
const prefix = 'inspector-shell:' + self.registration.scope + ':';
const name = prefix + shellVersion;
const assetURLs = new Map(Object.entries(digestByPath).map(([path, digest]) =>
  [new URL(path, self.registration.scope).href, digest]));

function artifact(url, integrity) {
  return fetch(new Request(url, {
    cache: 'reload', credentials: 'same-origin', redirect: 'error', integrity,
  })).then(response => {
    if (response.status !== 200) throw Error('Static release incomplete');
    return response;
  });
}

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(name);
    try {
      // Sequential reads bound peak memory on field phones.
      for (const [url, integrity] of assetURLs) {
        await cache.put(url, await artifact(url, integrity));
      }
    } catch (error) {
      await caches.delete(name);
      throw error; // Keep the previous release in control on any failure.
    }
  })());
});

// No automatic skipWaiting: never switch releases under an open inspection.
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith(prefix) && key !== name) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener('message', event => {
  const data = event.data;
  if (!data || typeof data !== 'object') return;
  if (data.type === 'SKIP_WAITING') {
    self.skipWaiting();
  } else if (data.type === 'GET_VERSION' && event.ports && event.ports[0]) {
    event.ports[0].postMessage({version: shellVersion, appVersion});
  }
});

self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET' || request.headers.has('range')) return;
  let url = request.url;
  if (request.mode === 'navigate' && url === self.registration.scope) {
    url = new URL('index.html', self.registration.scope).href;
  }
  const integrity = assetURLs.get(url);
  if (!integrity) return; // APIs, user files, query strings and other origins pass through.
  event.respondWith((async () => {
    const cache = await caches.open(name);
    return await cache.match(url) || await artifact(url, integrity);
  })());
});
