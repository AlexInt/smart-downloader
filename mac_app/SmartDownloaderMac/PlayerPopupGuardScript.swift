import Foundation

/// Mac 播放页推广浮层清理（只在 Mac 壳启用，iOS 侧 `AdCleanerScript` 不动）。
///
/// 背景：iOS 的 `AdCleanerScript` 只处理「空浮层」和词表命中的广告，带真实图文的
/// 「下载 APP / 领 VIP / 扫码关注」推广层会被当成真实内容放过。Mac 浏览页直接就是
/// 网页播放器，这类推广层会盖在视频上，所以这里加一道通用判据：
/// 页面有 video（或 URL 是 m3u8）+ 大面积 fixed/absolute 浮层 + 推广文案/二维码图片
/// → 隐藏。不硬编码任何站点地址，不碰视频容器本身与其控制条，也不碰年龄门。
enum PlayerPopupGuardScript {
    static let source = #"""
    (function () {
      if (window.__sdPlayerGuardLoaded) return;
      window.__sdPlayerGuardLoaded = true;

      function say(text) {
        try {
          var w = window.webkit;
          if (w && w.messageHandlers && w.messageHandlers.playerGuard) {
            w.messageHandlers.playerGuard.postMessage(text);
          }
        } catch (e) {}
      }
      function sig(el) {
        if (!el) return 'null';
        var id = el.id ? ('#' + el.id) : '';
        var cls = '';
        try {
          if (el.className && typeof el.className === 'string') {
            cls = '.' + el.className.trim().split(/\s+/).slice(0, 3).join('.');
          }
        } catch (e) {}
        return '<' + String(el.tagName).toLowerCase() + id + cls + '>';
      }

      var PROMO = /下载|安装|打开.{0,3}APP|客户端|VIP|会员|福利|红包|领取|优惠|扫码|二维码|关注|公众号|推广|赞助|广告|立即体验|免费领/i;
      var IMG_HINT = /qr|二维码|下载|app/i;

      function isPlayerPage() {
        if (document.querySelector('video')) return true;
        if (/\.m3u8(\?|#|$)/i.test(location.href)) return true;
        return false;
      }
      function visible(el) {
        try {
          var cs = getComputedStyle(el);
          if (cs.display === 'none' || cs.visibility === 'hidden') return false;
          if (parseFloat(cs.opacity || '1') < 0.05) return false;
          var r = el.getBoundingClientRect();
          return r.width > 40 && r.height > 40;
        } catch (e) { return false; }
      }
      function isLargeOverlay(el) {
        try {
          var cs = getComputedStyle(el);
          if (cs.position !== 'fixed' && cs.position !== 'absolute') return false;
          var r = el.getBoundingClientRect();
          var vw = window.innerWidth || 1, vh = window.innerHeight || 1;
          if (r.width < vw * 0.42 || r.height < vh * 0.32) return false;
          var z = parseInt(cs.zIndex || '0', 10);
          if (z && z < 10) return false;
          return true;
        } catch (e) { return false; }
      }
      // 视频容器本身与其内部控件一律放过；只处理盖在视频上面的额外浮层。
      function protectedByPlayer(el) {
        var v = document.querySelector('video');
        if (!v) return false;
        if (el.contains && el.contains(v)) return true;
        var pc = v.parentElement;
        return !!(pc && pc !== document.body && pc.contains(el));
      }
      function promoText(el) {
        var t = '';
        try { t = el.innerText || el.textContent || ''; } catch (e) {}
        t = String(t).replace(/\s+/g, '');
        return (PROMO.test(t) && t.length <= 240) ? t : '';
      }
      function promoImage(el) {
        var imgs;
        try { imgs = el.querySelectorAll('img'); } catch (e) { return false; }
        for (var i = 0; i < imgs.length; i++) {
          var s = (imgs[i].src || '') + ' ' + (imgs[i].alt || '') + ' ' + (imgs[i].title || '');
          if (IMG_HINT.test(s)) return true;
        }
        return false;
      }
      // 站点每次切集/换片源都可能重建整个播放器 DOM（连带把推广层重新插回来），
      // 所以已隐藏的元素要记住：重插后立刻再压下去，绝不给它露出的机会。
      var pinned = [];
      function suppress(el, why) {
        try {
          if (pinned.indexOf(el) < 0) pinned.push(el);
          el.setAttribute('data-sd-promo', '1');
          el.style.setProperty('display', 'none', 'important');
          el.style.setProperty('visibility', 'hidden', 'important');
          el.style.setProperty('pointer-events', 'none', 'important');
          say('hidden ' + sig(el) + ' via ' + why);
        } catch (e) {}
      }
      function repinAll() {
        for (var i = pinned.length - 1; i >= 0; i--) {
          var el = pinned[i];
          if (!el || !el.isConnected || !el.parentNode) {
            pinned.splice(i, 1);
            continue;
          }
          try {
            el.style.setProperty('display', 'none', 'important');
            el.style.setProperty('visibility', 'hidden', 'important');
            el.style.setProperty('pointer-events', 'none', 'important');
          } catch (e) {}
        }
      }
      function sweep() {
        repinAll();
        if (!isPlayerPage()) return;
        var list = [], seen = [];
        function add(el) {
          if (!el || el.nodeType !== 1 || seen.indexOf(el) >= 0) return;
          seen.push(el);
          list.push(el);
        }
        try {
          var roles = document.querySelectorAll('[role="dialog"],[role="alertdialog"]');
          for (var r = 0; r < roles.length && r < 8; r++) add(roles[r]);
        } catch (e) {}
        var kids = document.body ? document.body.children : [];
        for (var k = 0; k < kids.length; k++) {
          add(kids[k]);
          var gk = kids[k].children || [];
          for (var m = 0; m < gk.length && m < 30; m++) add(gk[m]);
        }
        for (var i = 0; i < list.length; i++) {
          var el = list[i];
          if (el.getAttribute && el.getAttribute('data-sd-promo') === '1') {
            suppress(el, 'repin');
            continue;
          }
          if (!visible(el) || !isLargeOverlay(el)) continue;
          if (protectedByPlayer(el)) continue;
          var t = promoText(el);
          if (t) { suppress(el, 'text=' + t.slice(0, 40)); continue; }
          if (promoImage(el)) suppress(el, 'promoImage');
        }
      }

      var started = false;
      function kick() {
        if (started) return;
        started = true;
        sweep();
        // 切集/换源时推广层可能晚于 MutationObserver 一帧插入，200ms 再补一刀。
        setInterval(sweep, 200);
        setInterval(repinAll, 60);
        try {
          new MutationObserver(function () { sweep(); })
            .observe(document.documentElement, { childList: true, subtree: true });
        } catch (e) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', kick);
      } else {
        kick();
      }
      // 视频常是后插入的：首屏没有 video 时继续盯最多 30s。
      var ticks = 0;
      var poll = setInterval(function () {
        ticks++;
        if (isPlayerPage()) { clearInterval(poll); kick(); }
        if (ticks > 60) clearInterval(poll);
      }, 500);
    })();
    """#
}
