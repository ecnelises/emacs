// SPDX-License-Identifier: GPL-3.0-or-later
// One immutable version per open app. Only serve the known application
// assets from the cache. Never store arbitrary URLs, PUTs or user files.
const prefix = 'rev:' + self.registration.scope + ':'
const current = prefix + '__VERSION__'
const assets = __ASSETS__.map(name => new URL(name, self.registration.scope).href)
self.addEventListener('install', event => event.waitUntil(
  caches.open(current).then(cache => cache.addAll(assets.map(url => new Request(url, {cache: 'reload'}))))
))
self.addEventListener('activate', event => event.waitUntil((async () => {
  for (const key of await caches.keys()) {
    if (key.startsWith(prefix) && key !== current) await caches.delete(key)
  }
  await self.clients.claim()
})()))
self.addEventListener('fetch', event => {
  if (event.request.method !== 'GET') return
  let url = event.request.url
  if (url === self.registration.scope) url += 'index.html'
  if (!assets.includes(url)) return
  event.respondWith(caches.open(current).then(async cache => (await cache.match(url)) || fetch(event.request)))
})
