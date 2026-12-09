(function () {
  var ENDPOINT = 'https://api.holoapp.cn/v1/web/hit';

  function sendHit(kind) {
    try {
      navigator.sendBeacon(
        ENDPOINT,
        new Blob(
          [JSON.stringify({ kind: kind, path: location.pathname, referrer: (document.referrer || '').slice(0, 300) })],
          { type: 'text/plain' }
        )
      );
    } catch (e) {}
  }

  if (document.documentElement.dataset.noHit !== '1') {
    sendHit('view');
  }

  function showAndroidNotice(targetHref) {
    var existing = document.getElementById('holo-android-notice');
    if (existing) existing.remove();

    var isEn = (document.documentElement.lang || '').toLowerCase().indexOf('en') === 0;
    var overlay = document.createElement('div');
    overlay.id = 'holo-android-notice';
    overlay.className = 'android-modal-backdrop';
    overlay.setAttribute('role', 'dialog');
    overlay.setAttribute('aria-modal', 'true');
    overlay.setAttribute('aria-labelledby', 'holo-android-title');

    var title = isEn ? 'Available for Apple devices' : 'Holo 目前仅支持苹果设备';
    var desc = isEn
      ? 'Holo is built for iPhone, iPad, and Mac with native iCloud sync. An Android version is not available yet.'
      : 'Holo 面向 iPhone、iPad 与 Mac 打造，通过你的 iCloud 私有同步，暂未上线安卓版。如果你也有 iPad 或 Mac，仍可前往 App Store 查看。';
    var closeLabel = isEn ? 'Got it' : '知道了';
    var openLabel = isEn ? 'View on App Store anyway' : '仍去 App Store 查看';

    overlay.innerHTML =
      '<div class="android-modal">' +
      '<h2 id="holo-android-title">' + title + '</h2>' +
      '<p>' + desc + '</p>' +
      '<div class="android-modal-actions">' +
      '<button type="button" class="store-link android-modal-close">' + closeLabel + '</button>' +
      '<a class="text-link" href="' + targetHref.replace(/"/g, '&quot;') + '" rel="noopener">' + openLabel + '</a>' +
      '</div>' +
      '</div>';

    function close() {
      overlay.remove();
      document.removeEventListener('keydown', onKey);
    }
    function onKey(ev) {
      if (ev.key === 'Escape') close();
    }

    overlay.addEventListener('click', function (ev) {
      if (ev.target === overlay || ev.target.classList.contains('android-modal-close')) close();
    });
    document.addEventListener('keydown', onKey);
    document.body.appendChild(overlay);
  }

  var isAndroid = /Android/i.test(navigator.userAgent || '');

  document.querySelectorAll('[data-hit="download"]').forEach(function (link) {
    link.addEventListener('click', function (ev) {
      sendHit('download');
      if (isAndroid) {
        ev.preventDefault();
        showAndroidNotice(link.getAttribute('href') || 'https://apps.apple.com/cn/app/id6770199832');
      }
    });
  });
})();
