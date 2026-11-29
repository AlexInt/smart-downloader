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
      function attempt() {
        if (state.busy || state.gave) return;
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
      try {
        new MutationObserver(function () { attempt(); })
          .observe(document.documentElement, { childList: true, subtree: true });
      } catch (e) {}
      attempt();
    })();
    """#
}
