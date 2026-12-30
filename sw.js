/* 이앤티명지(주) PWA 서비스 워커
 * - Supabase API·인증 요청은 절대 캐시하지 않고 network-only로 통과시킵니다.
 * - HTML 문서는 network-first(항상 최신 페이지 우선, 오프라인일 때만 캐시 폴백).
 * - 아이콘·이미지(/images/)·manifest 등 정적 자산만 cache-first로 보관합니다.
 */
var CACHE_VERSION = 'entmg-pwa-v23';
var STATIC_CACHE = CACHE_VERSION + '-static';
var PRECACHE_URLS = [
  '/',
  '/index.html',
  '/privacy/',
  '/manifest.json',
  '/icons/icon-192.png',
  '/icons/icon-512.png',
  '/icons/icon-maskable-192.png',
  '/icons/icon-maskable-512.png',
  '/icons/apple-touch-icon.png',
  '/icons/favicon-32.png',
  '/images/location-map.png',
  '/images/hero-2027-newyear.jpg?v=23'
];

self.addEventListener('install', function (event) {
  event.waitUntil(
    caches.open(STATIC_CACHE).then(function (cache) {
      return Promise.all(PRECACHE_URLS.map(function (url) {
        return cache.add(new Request(url, { cache: 'reload' })).catch(function () {});
      }));
    }).then(function () {
      return self.skipWaiting();
    })
  );
});

self.addEventListener('activate', function (event) {
  event.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(keys.filter(function (key) {
        return key.indexOf(CACHE_VERSION) !== 0;
      }).map(function (key) {
        return caches.delete(key);
      }));
    }).then(function () {
      return self.clients.claim();
    })
  );
});

function isSupabaseRequest(url) {
  if (url.hostname === 'zvsufyoeslaupprpivgg.supabase.co') return true;
  if (url.hostname.indexOf('supabase.') === 0 || url.hostname.indexOf('.supabase.') !== -1) return true;
  if (/^\/(auth|rest|functions|realtime|storage)\/v1(\/|$)/.test(url.pathname)) return true;
  return false;
}

function isStaticAsset(url) {
  return url.pathname === '/manifest.json' || url.pathname.indexOf('/icons/') === 0 || url.pathname.indexOf('/images/') === 0;
}

self.addEventListener('fetch', function (event) {
  var request = event.request;
  if (request.method !== 'GET') return;

  var url;
  try { url = new URL(request.url); } catch (err) { return; }

  // Supabase(로그인·인증·DB·Edge Function) 요청은 가로채지 않음 = 네트워크 전용, 캐시 없음
  if (isSupabaseRequest(url)) return;

  // 조달·입찰 전체페이지(/bid/)는 캐시 예외 — 항상 최신본을 네트워크에서 직접 받는다
  if (url.pathname === '/bid' || url.pathname.indexOf('/bid/') === 0) {
    event.respondWith(fetch(request, { cache: 'no-store' }));
    return;
  }

  // 외부 CDN 등 다른 출처 요청도 가로채지 않음
  if (url.origin !== self.location.origin) return;

  // HTML 문서: network-first (최신 내용 우선, 실패 시에만 캐시 폴백)
  var accept = request.headers.get('accept') || '';
  if (request.mode === 'navigate' || accept.indexOf('text/html') !== -1) {
    event.respondWith(
      fetch(request).then(function (response) {
        // 최신 HTML만 캐시 (OAuth 콜백 등 쿼리스트링이 붙은 주소는 캐시에 남기지 않음)
        var cacheable = (url.pathname === '/' || url.pathname === '/index.html') && !url.search;
        if (cacheable && response && response.ok) {
          var copy = response.clone();
          caches.open(STATIC_CACHE).then(function (cache) {
            cache.put(request, copy);
          }).catch(function () {});
        }
        return response;
      }).catch(function () {
        return caches.match(request).then(function (cached) {
          return cached || caches.match('/index.html');
        });
      })
    );
    return;
  }

  // 정적 자산(아이콘·manifest): cache-first + 백그라운드 갱신
  if (isStaticAsset(url)) {
    event.respondWith(
      caches.match(request).then(function (cached) {
        var network = fetch(request).then(function (response) {
          if (response && response.ok) {
            var copy = response.clone();
            caches.open(STATIC_CACHE).then(function (cache) {
              cache.put(request, copy);
            }).catch(function () {});
          }
          return response;
        }).catch(function () {
          return cached;
        });
        return cached || network;
      })
    );
  }
});
