// sw.js — the dashboard's service worker. ONE job: a calm page when the window is opened (an installed
// app, a reload) while `doz ui` is not running, instead of the browser's error page. It is served at
// /sw.js (never cached by the browser: it is checked for an update on every navigation) and the asset
// compiler writes the hashed names of what it precaches and its cache's name — a new build is a new
// worker, which removes the old cache.
//
// What it NEVER does (the probe checks): cache or answer anything under /api (the event stream
// included), /terminal-frame, or any response with a cookie. It answers exactly two kinds of request:
//   · a top-level navigation of a page (/, or /chat — the chat window) whose network request FAILS → the precached
//     /offline page (it reloads the same address once doz ui answers);
//   · the precached files themselves (the offline page's style, script, mark and favicons) → from its cache.
// Everything else gets no respondWith() at all: the network, exactly as without a worker.
'use strict';

const CACHE = "doz-offline-250d40adcfcbefdd";
const OFFLINE = "/offline";
// The pages a person opens (the compiler checks this is exactly its page documents).
const PAGES = ["/", "/chat"];
const PRECACHE = ["/offline", "/assets/offline-b644b14e85e11a1b.css", "/assets/offline-acff4dde968d4be2.js", "/assets/icon-192-036028915ffac6f6.png", "/assets/favicon-16-ea7c0135c801ff1b.png", "/assets/favicon-32-2e30554aae4b6be8.png"];

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((c) => c.addAll(PRECACHE)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(caches.keys()
    .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', (event) => {
  const r = event.request;
  if (r.method !== 'GET') return;
  const url = new URL(r.url);
  if (url.origin !== self.location.origin) return;
  if (r.mode === 'navigate' && r.destination === 'document' && PAGES.includes(url.pathname)) {
    event.respondWith(fetch(r).catch(() => caches.open(CACHE).then((c) => c.match(OFFLINE)).then((m) => m || Response.error())));
    return;
  }
  if (url.pathname !== OFFLINE && PRECACHE.includes(url.pathname)) {
    event.respondWith(caches.open(CACHE).then((c) => c.match(url.pathname)).then((m) => m || fetch(r)));
  }
});
