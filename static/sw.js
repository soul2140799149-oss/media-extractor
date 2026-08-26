"use strict";

const CACHE_NAME = "media-extractor-static-v18";
const PREVIOUS_CACHE_NAMES = ["media-extractor-static-v3", "media-extractor-static-v4", "media-extractor-static-v5", "media-extractor-static-v6", "media-extractor-static-v7", "media-extractor-static-v8", "media-extractor-static-v9", "media-extractor-static-v10", "media-extractor-static-v11", "media-extractor-static-v12", "media-extractor-static-v13", "media-extractor-static-v14", "media-extractor-static-v15", "media-extractor-static-v16", "media-extractor-static-v17"];
const STATIC_ASSETS = [
  "/",
  "/static/style.css?v=18",
  "/static/app.js?v=18",
  "/static/manifest.webmanifest",
  "/static/icons/apple-touch-icon.png",
  "/static/icons/icon-192.png",
  "/static/icons/icon-512.png",
  "/static/icons/icon-maskable-512.png"
];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(STATIC_ASSETS)));
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((key) => key !== CACHE_NAME).map((key) => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  const networkOnly = (
    url.origin !== self.location.origin ||
    url.pathname.startsWith("/api/") ||
    url.pathname.startsWith("/media/") ||
    url.pathname.startsWith("/download/") ||
    url.pathname.startsWith("/tasks/") ||
    url.pathname === "/ios-photo-callback" ||
    url.searchParams.has("token") ||
    url.pathname.endsWith(".mobileconfig")
  );
  if (networkOnly || event.request.method !== "GET") return;

  event.respondWith(
    caches.match(event.request).then((cached) => {
      if (cached) return cached;
      return fetch(event.request).then((response) => {
        const cacheable = response.ok && (url.pathname === "/" || url.pathname.startsWith("/static/"));
        if (cacheable) {
          const copy = response.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(event.request, copy));
        }
        return response;
      });
    })
  );
});
