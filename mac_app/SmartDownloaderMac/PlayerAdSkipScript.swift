import Foundation

/// Mac 播放页贴片广告跳过（只在 Mac 壳启用）。
///
/// 贴片广告不是 DOM 浮层，而是正片前强制播的一段视频，`PlayerPopupGuardScript` 管不到。
/// 通用做法：像用户一样点站点自己的「跳过广告 / Skip Ad」按钮，不改写视频元素，
/// 让站点的切正片逻辑照常走。不硬编码任何站点地址或 DOM 结构。
///
/// 判据：可见、可点、文案短且命中「跳过广告 / 跳过片头 / Skip Ad / Skip」；
/// 带倒计时（「跳过广告 5s」）也照点——站点的跳过就是这样工作的。
/// 点完若按钮仍在（说明被拦/换了一个），按代际重试，最多 20 次后放弃，留日志。
enum PlayerAdSkipScript {
    static let source = #"""
    (function () {
      if (window.__sdAdSkipLoaded) return;
      window.__sdAdSkipLoaded = true;

      function say(text) {
        try {
          var w = window.webkit;
          if (w && w.messageHandlers && w.messageHandlers.adSkip) {
            w.messageHandlers.adSkip.postMessage(text);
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
        var t = '';
        try { t = String(el.innerText || el.textContent || '').replace(/\s+/g, '').slice(0, 24); } catch (e) {}
        return '<' + String(el.tagName).toLowerCase() + id + cls + '>' + (t ? '"' + t + '"' : '');
      }

      // 站点的跳过按钮常带倒计时（「广告 15s 后自动关闭」「跳过广告 5」），
      // 倒计时期间点了无效——必须耐心等到可点，绝不能点几次就放弃。
      var SKIP = /跳过广告|跳过片头|跳过片尾|跳过 opening|skip\s*ad|skip\s*intro|^跳过$|^skip$|秒后.{0,4}关闭|秒后.{0,4}自动|倒计时|关闭广告/i;
      var NEG = /不跳过|不可跳过|会员跳过|vip.*跳过|开通.*跳过/i;
      var MAX_TRIES = 240;   // 每 500ms 一次 = 最多等 2 分钟
      // 「广告 5 秒后自动关闭」这种不是按钮，是站点贴片广告的状态标签，
      // 点到天亮也不会跳过——只能把标签所在的广告容器整块藏掉。
      var AD_COUNTDOWN = /广告\s*\d+\s*秒后(自动)?关闭|\d+\s*秒后(自动)?关闭|秒后自动关闭/;
      var adHidden = null;

      function shown(el) {
        try {
          if (!el || !el.isConnected) return false;
          var cs = getComputedStyle(el);
          if (cs.display === 'none' || cs.visibility === 'hidden') return false;
          if (cs.pointerEvents === 'none') return false;
          if (parseFloat(cs.opacity || '1') < 0.35) return false;
          var r = el.getBoundingClientRect();
          return r.width > 16 && r.height > 12;
        } catch (e) { return false; }
      }
      function label(el) {
        var t = '';
        try { t = el.innerText || el.value || el.textContent || ''; } catch (e) {}
        return String(t).replace(/\s+/g, '');
      }
      function eligible(el) {
        if (!shown(el)) return false;
        if (el.disabled || el.getAttribute('aria-disabled') === 'true') return false;
        var cls = String(el.className || '');
        if (/disable|disabled|gray|grey/.test(cls)) return false;
        var t = label(el);
        if (!t || t.length > 30) return false;
        if (NEG.test(t)) return false;
        return SKIP.test(t);
      }
      function candidates() {
        var out = [], seen = [];
        function add(el) {
          if (!el || el.nodeType !== 1 || seen.indexOf(el) >= 0) return;
          seen.push(el);
          out.push(el);
        }
        try {
          var sel = 'button,[role="button"],a,[onclick],div,span,li';
          var nodes = document.querySelectorAll(sel);
          for (var i = 0; i < nodes.length && i < 4000; i++) add(nodes[i]);
        } catch (e) {}
        return out;
      }

      var state = { tries: 0, last: null, gave: false, busy: false };

      // 「广告 5 秒后自动关闭」是贴片广告的状态标签，不是可点的跳过按钮。
      // 找到这段文案所在的最小容器并整块藏掉；切集重建后靠 60ms 钉住定时器压回去。
      function hiddenAdLayer() {
        if (!adHidden || !adHidden.isConnected || !adHidden.parentNode) return;
        try {
          adHidden.style.setProperty('display', 'none', 'important');
          adHidden.style.setProperty('visibility', 'hidden', 'important');
        } catch (e) {}
      }
      function sweepAdLabel() {
        hiddenAdLayer();
        if (!document.querySelector('video') && !/\.m3u8(\?|#|$)/i.test(location.href)) return;
        var all;
        try { all = document.querySelectorAll('div,span,p,li'); } catch (e) { return; }
        for (var i = 0; i < all.length && i < 4000; i++) {
          var el = all[i];
          var own = '';
          var kids = el.children.length;
          // 只看「文字就在本节点、子节点很少」的最小标签，避免一藏藏掉整个播放器
          try { own = el.childNodes.length ? Array.prototype.map.call(el.childNodes, function (n) {
            return n.nodeType === 3 ? (n.nodeValue || '') : '';
          }).join('') : (el.innerText || ''); } catch (e) { continue; }
          own = String(own).replace(/\s+/g, '');
          if (!AD_COUNTDOWN.test(own)) continue;
          var r;
          try { r = el.getBoundingClientRect(); } catch (e) { continue; }
          if (r.width < 40 || r.height < 12) continue;
          // 向上找一层合适的容器：标签本身往往只是个 span，藏它没用，
          // 找「宽度接近整屏/高度 ≥ 60」的那一层才盖得住整条广告条。
          var layer = el;
          for (var up = 0; up < 4 && layer.parentElement; up++) {
            var pr;
            try { pr = layer.getBoundingClientRect(); } catch (e) { break; }
            if (pr.width >= (window.innerWidth || 1) * 0.5 || pr.height >= 60) break;
            layer = layer.parentElement;
          }
          if (layer === document.body || layer === document.documentElement) continue;
          adHidden = layer;
          hiddenAdLayer();
          say('hidAdLabel ' + sig(layer) + ' text=' + own.slice(0, 30));
          return;
        }
      }

      function attempt() {
        if (state.busy || state.gave) return;
        sweepAdLabel();
        var list = candidates();
        var target = null, text = '';
        for (var i = 0; i < list.length; i++) {
          var el = list[i];
          if (!eligible(el)) continue;
          // 优先文案最短的（「跳过广告」比整句推广里夹一个「跳过」更像按钮）
          if (!target || label(el).length < text.length) { target = el; text = label(el); }
        }
        if (!target) return;
        if (state.last === target) {
          if (state.tries >= MAX_TRIES) {
            state.gave = true;
            say('gaveUp tries=' + state.tries + ' ' + sig(target));
            return;
          }
          // 倒计时未完时按钮可能点了没反应：每 3 次打一条日志即可，别刷屏。
          if (state.tries % 3 !== 1) return;
        } else {
          state.last = target;
          state.tries = 0;
        }
        if (state.busy) return;
        state.busy = true;
        state.tries++;
        var how = 'click';
        try {
          if (target.click) target.click(); else {
            var r = target.getBoundingClientRect();
            var o = { bubbles: true, cancelable: true, composed: true, view: window,
                      clientX: Math.round(r.left + r.width / 2), clientY: Math.round(r.top + r.height / 2) };
            target.dispatchEvent(new MouseEvent('click', o));
            how = 'dispatch';
          }
        } catch (e) { how = 'error:' + e; }
        say('click #' + state.tries + ' via=' + how + ' ' + sig(target));
        setTimeout(function () { state.busy = false; }, 500);
      }

      setInterval(attempt, 500);
      setInterval(hiddenAdLayer, 60);   // 切集重建后立刻把广告条压回去
      try {
        new MutationObserver(function () { attempt(); })
          .observe(document.documentElement, { childList: true, subtree: true });
      } catch (e) {}
      attempt();
    })();
    """#
}
