import Foundation

// MARK: - 剧集页 DOM 收割（共享脚本 + 纯函数）
//
// 站点封面是密文图床，必须由页面自己的 JS 解密成 `blob:` 后再 canvas 导出——所以两端都要
// 「隐藏 WKWebView 打开详情页 → 轮询 → 导出 JPEG」。这里只放**与平台无关**的部分：
//   1. 收割脚本（选主封面 / 抓元数据 / 导出推荐卡封面）；
//   2. 推荐封面与剧名的绑定算法；
//   3. 调查数据的落盘。
// WKWebView 的创建、挂窗、轮询节奏仍留在各自平台（iOS 挂 keyWindow，Mac 用离屏窗口）。
//
// 判据合并（2026-12-12）：iOS 的「排除别的剧卡片 + alt 命中剧名 + 推荐卡文字绑定」
// 与 Mac 的「排除模糊背景 + 竖版优先 + 宽图延后放行」合成一套，两端跑同一份脚本。

public enum SDDramaMetaScript {

    /// 收割脚本。返回 JSON 字符串，字段：
    /// `coverData`（data:image/jpeg;base64,…）、`coverDiag`、`recCovers`、`recCards`、
    /// `recDiag`、`ogImage/ogTitle/keywords/desc/title/url/imgs/text`。
    ///
    /// 选主封面的规则（缺一不可，顺序即优先级）：
    /// - 排除「链接指向别的剧」的图（推荐卡封面），否则推荐模块排前面时主封面会被顶掉；
    /// - 排除 class 含 `blur` 的图（站点用同一张封面做整页模糊背景，面积最大但是一片糊）；
    /// - 竖版（高 > 宽×1.1）优先；宽幅 banner 只在轮询后段（`window.__sdAllowWide`）才放行；
    /// - alt 命中页面标题的图加权（海报上印的剧名是一手证据，面积只是猜测）；
    /// - 最后按可见面积挑，面积封顶避免整页背景压过海报位。
    public static let metaJS = #"""
    (function(){
      var q = function(sel){ var el = document.querySelector(sel); return el ? (el.content || el.src || el.getAttribute('content') || '') : ''; };
      var imgs = [];
      var nodes = document.querySelectorAll('img');
      for (var i = 0; i < nodes.length && i < 40; i++) { var s = nodes[i].currentSrc || nodes[i].src; if (s) imgs.push(s); }
      function idFromHref(h) {
        if (!h) return '';
        var parts = h.split('?')[0].split('#')[0].split('/').filter(function (x) { return x !== ''; });
        for (var i = parts.length - 1; i >= 0; i--) {
          if (/^\d+$/.test(parts[i])) return parts[i];
        }
        return '';
      }
      function pageY() { return window.pageYOffset || document.documentElement.scrollTop || 0; }
      function docTop(node) { var r = node.getBoundingClientRect(); return r.top + pageY(); }
      function shownArea(node) { var r = node.getBoundingClientRect(); return Math.max(0, r.width) * Math.max(0, r.height); }
      function clsOf(im) {
        var own = String(im.className || '');
        var p = im.parentElement ? String(im.parentElement.className || '') : '';
        return (own + ' ' + p).toLowerCase();
      }
      // 这张图所在的链接指向的是哪部剧（'' = 不在剧情链接里）。
      // 推荐/相关模块的卡片图都满足 a[href*=/drama/]，主海报没有这层链接
      // （或链回本剧）——这是把「主封面」和「推荐卡封面」分开的唯一可靠判据。
      function linkVideoId(im) {
        var a = im.closest ? im.closest('a[href]') : null;
        if (!a) return '';
        var h = a.getAttribute('href') || '';
        if (h.indexOf('/drama/') < 0) return '';
        return idFromHref(h);
      }
      var ownId = idFromHref(location.pathname);
      var title = document.title || '';
      // iOS 没有「宽图延后」这一层（默认立即放行）；Mac 前几轮设 false，等海报位加载。
      var allowWide = window.__sdAllowWide;
      if (allowWide === undefined) allowWide = true;

      var coverData = '';
      var coverDiag = 'none';
      try {
        var portrait = [], plain = [], anyBig = [];
        for (var i = 0; i < nodes.length; i++) {
          var im = nodes[i];
          if (!im.complete || im.naturalWidth < 200) continue;
          var vid = linkVideoId(im);
          // ownId 取不到（页面地址不带数字 id）时不做链接排除，只按规则排
          if (ownId && vid && vid !== ownId) continue;
          var blurred = clsOf(im).indexOf('blur') >= 0;
          var isPortrait = im.naturalHeight > im.naturalWidth * 1.1;
          var alt = (im.getAttribute('alt') || '').trim();
          var altHit = alt.length >= 2 && title.indexOf(alt) >= 0 ? 1 : 0;
          var cand = { im: im, blurred: blurred, portrait: isPortrait, altHit: altHit,
                       area: shownArea(im), w: im.naturalWidth, h: im.naturalHeight };
          anyBig.push(cand);
          if (!blurred) {
            plain.push(cand);
            if (isPortrait) portrait.push(cand);
          }
        }
        function pick(list, requireAlt) {
          var best = null, bestScore = -1;
          for (var k = 0; k < list.length; k++) {
            var c = list[k];
            if (requireAlt && !c.altHit) continue;
            var score = c.altHit * 3000 + Math.min(c.area, 600000) + c.w * 2;
            if (score > bestScore) { bestScore = score; best = c; }
          }
          return best;
        }
        var chosen = pick(portrait, true) || pick(portrait, false);
        if (!chosen && allowWide) chosen = pick(plain, true) || pick(plain, false) || pick(anyBig, false);
        coverDiag = 'cand portrait:' + portrait.length + ' plain:' + plain.length
          + ' all:' + anyBig.length + ' allowWide:' + (allowWide ? 1 : 0);
        if (chosen) {
          var cv = document.createElement('canvas');
          cv.width = chosen.w; cv.height = chosen.h;
          cv.getContext('2d').drawImage(chosen.im, 0, 0);
          coverData = cv.toDataURL('image/jpeg', 0.85);
          coverDiag = 'pick ' + chosen.w + 'x' + chosen.h
            + ' shown:' + Math.round(chosen.area)
            + ' alt:' + chosen.altHit
            + ' blob:' + ((chosen.im.currentSrc || chosen.im.src || '').indexOf('blob:') === 0 ? 1 : 0)
            + ' | ' + coverDiag;
        }
      } catch (e) { coverData = ''; coverDiag = 'err:' + (e && e.name ? e.name : 'e'); }

      var recCovers = {};
      var recCards = [];
      var recDiag = { anchors: 0, imgs: 0, ready: 0, nw: [] };
      try {
        var anchors = document.querySelectorAll('a[href*="/drama/"]');
        recDiag.anchors = anchors.length;
        var recCount = 0;
        for (var i = 0; i < anchors.length && recCount < 12; i++) {
          var vid = idFromHref(anchors[i].getAttribute('href'));
          if (!vid || vid === ownId || recCovers[vid]) continue;
          var im = anchors[i].querySelector('img');
          if (!im) continue;
          recDiag.imgs++;
          if (im.complete && im.naturalWidth) recDiag.ready++;
          if (recDiag.nw.length < 6) recDiag.nw.push(im.naturalWidth);
          if (!im.complete || !im.naturalWidth || im.naturalWidth < 60) continue;
          try {
            var w = Math.min(im.naturalWidth, 320);
            var h = Math.round(im.naturalHeight * (w / im.naturalWidth));
            var cv = document.createElement('canvas');
            cv.width = w; cv.height = h;
            cv.getContext('2d').drawImage(im, 0, 0, w, h);
            var durl = cv.toDataURL('image/jpeg', 0.8);
            if (durl.indexOf('data:image') === 0) {
              recCovers[vid] = durl;
              // 卡片上写着的文字（= 这张海报上印的剧名）：Swift 侧按它把图绑到接口的剧名上，
              // 不再只信 href 里的 id——id 口径一变就整片串图。
              var txt = (anchors[i].innerText || '').replace(/\s+/g, ' ').trim();
              if (txt.length < 2) {
                var node = anchors[i];
                for (var k = 0; k < 3 && node.parentElement; k++) {
                  node = node.parentElement;
                  var pt = (node.innerText || '').replace(/\s+/g, ' ').trim();
                  if (pt.length >= 2 && pt.length <= 40 && node.querySelectorAll('img').length <= 1) {
                    txt = pt;
                    break;
                  }
                }
              }
              txt = (txt + ' ' + (anchors[i].getAttribute('title') || '')
                + ' ' + (im.getAttribute('alt') || '')).replace(/\s+/g, ' ').slice(0, 100);
              recCards.push({ id: vid, text: txt });
              recCount++;
            }
          } catch (e2) {}
        }
      } catch (e) {}

      return JSON.stringify({
        url: location.href,
        title: title,
        ogImage: q('meta[property="og:image"]') || q('meta[name="twitter:image"]'),
        ogTitle: q('meta[property="og:title"]'),
        keywords: q('meta[name="keywords"]'),
        desc: q('meta[name="description"]') || q('meta[property="og:description"]'),
        coverData: coverData,
        coverDiag: coverDiag,
        recCovers: recCovers,
        recCards: recCards,
        recDiag: recDiag,
        imgs: imgs,
        text: (document.body.innerText || '').replace(/\s+/g,' ').slice(0, 500)
      });
    })()
    """#
}

// MARK: - 调查数据落盘

/// 调查数据落盘：Documents/DramaMeta/<name>（Finder 文件共享可拷出分析）。
/// 只放页面公开内容（DOM 提取结果）；带账号凭据的接口原始 dump 由启动参数门控，不走这里。
public enum SDDramaMetaDump {
    /// 文件名 sanitize：site 形如 https://<域名>，斜杠会被当成子路径；只替换路径非法字符，
    /// 保留点号与连字符（否则 .json 扩展名也变 _json）。
    public static func sanitized(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return String(raw.map { allowed.contains($0) ? $0 : "_" })
    }

    public static func write(_ string: String, name: String, logPrefix: String = "MAC_DBG") {
        let safeName = sanitized(name)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DramaMeta", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try string.write(to: dir.appendingPathComponent(safeName), atomically: true, encoding: .utf8)
            print("\(logPrefix) [Entry] DramaMetaDump ok name=\(safeName) bytes=\(string.count)")
        } catch {
            print("\(logPrefix) [Entry] DramaMetaDump FAIL name=\(safeName) error=\(error.localizedDescription)")
        }
    }
}

// MARK: - 推荐封面与剧名的绑定（纯函数，无 IO）

/// 收割到的一张推荐卡候选：图 + 那张卡上写着的文字。
public struct SDRecCoverCandidate: Sendable {
    public let videoID: String
    public let text: String
    public let data: Data

    public init(videoID: String, text: String, data: Data) {
        self.videoID = videoID
        self.text = text
        self.data = data
    }
}

public struct SDRecCoverBinding: Sendable {
    public let id: String
    public let data: Data
    /// true = 按卡片文字对齐；false = 退回 href id（老路径）
    public let byTitle: Bool

    public init(id: String, data: Data, byTitle: Bool) {
        self.id = id
        self.data = data
        self.byTitle = byTitle
    }
}

public enum SDRecCoverBinder {

    /// `recCards`（`[{id, text}]`）→ `[id: 卡片文字]`
    public static func cardTexts(from raw: Any?) -> [String: String] {
        guard let list = raw as? [[String: Any]] else { return [:] }
        var result: [String: String] = [:]
        for item in list {
            guard let id = item["id"] as? String else { continue }
            result[id] = item["text"] as? String ?? ""
        }
        return result
    }

    /// 剧名比对口径：去掉空白与标点、小写化（「荒岛求生：离队赢家」=「荒岛求生 离队赢家」）
    public static func titleKey(_ raw: String?) -> String {
        guard let raw else { return "" }
        let dropped: Set<Unicode.Scalar> = [
            " ", "\n", "\t", "\r", "·", ":", "：", ";", "；", ",", "，", "。", "、",
            "!", "！", "?", "？", "(", "（", ")", "）", "[", "【", "]", "】",
            "《", "》", "<", ">", "\"", "'", "“", "”", "‘", "’", "/", "-", "—", "_", "+", "…",
        ]
        return String(String.UnicodeScalarView(raw.unicodeScalars.filter { !dropped.contains($0) })).lowercased()
    }

    /// 把收割到的推荐卡图绑到接口推荐的剧 id 上：
    /// 1) 先按**卡片可见文字**匹配接口剧名（长标题优先，避免短标题恰好是长剧名的一部分）；
    /// 2) 名称匹配不上再退回 href id（老路径，保底）；
    /// 3) 一张候选卡只允许绑一次——两张卡指向同一张图时后来者跳过（宁缺毋滥）；
    /// 4) 没有接口推荐列表时无处对齐，按候选自己的 href id 落盘。
    public static func bind(candidates: [SDRecCoverCandidate],
                            related: [(id: String, title: String)])
        -> (bindings: [SDRecCoverBinding], byTitle: Int, byID: Int, unmatched: [String]) {
        guard !related.isEmpty else {
            let fallback = candidates.map { SDRecCoverBinding(id: $0.videoID, data: $0.data, byTitle: false) }
            return (fallback, 0, fallback.count, [])
        }
        let keys = candidates.map { titleKey($0.text) }
        var bindings: [SDRecCoverBinding] = []
        var used = Set<Int>()
        var byTitle = 0
        var byID = 0
        var unmatched: [String] = []
        for item in related.sorted(by: { $0.title.count > $1.title.count }) {
            let wanted = titleKey(item.title)
            var hit: Int?
            if wanted.count >= 2 {
                for index in candidates.indices where !used.contains(index) && keys[index].contains(wanted) {
                    hit = index
                    break
                }
            }
            if hit == nil,
               let index = candidates.indices.first(where: { !used.contains($0) && candidates[$0].videoID == item.id }) {
                hit = index
            }
            guard let index = hit else {
                unmatched.append(item.id)
                continue
            }
            used.insert(index)
            let byTitleHit = keys[index].contains(wanted) && wanted.count >= 2
            bindings.append(SDRecCoverBinding(id: item.id, data: candidates[index].data, byTitle: byTitleHit))
            if byTitleHit { byTitle += 1 } else { byID += 1 }
        }
        return (bindings, byTitle, byID, unmatched)
    }
}
