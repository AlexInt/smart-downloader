import Foundation
import CryptoKit
import WebKit
import SwiftDownloadCore

// MARK: - 剧集封面（Mac）
//
// 本站图床 pic.* 下发的封面是**密文**（curl 实证 HTTP 200、`image/png` 头但字节非任何图片格式），
// 站点 JS 解密后转 blob: 展示——URLSession / AsyncImage 直拉必失败（iOS 侧 2026-11-13 已实证，
// 算法逆不出来，AES 常量与重复 XOR 都不对）。因此 Mac 走与 iOS 同一条路：
//   隐藏 WKWebView 打开剧集详情页 → 页面自己把图解密成 blob → canvas 导出 JPEG → 落盘。
//
// 两个角色：
//   MacCoverCache      —— 本地封面文件（按 site#dramaID 哈希键控，15 天有效期）
//   MacCoverHarvester  —— 一次性隐藏 WKWebView 收割器
//
// 主线程约定：缓存读写任意线程（纯文件 IO）；收割器状态只在主线程访问（WebKit 回调本来在主线程）。

enum MacCoverCache {
    static let maxAge: TimeInterval = 15 * 24 * 3600

    static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartDownloader", isDirectory: true)
            .appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func fileURL(site: String, dramaID: String) -> URL {
        let digest = SHA256.hash(data: Data("\(site)#\(dramaID)".utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined() + ".jpg"
        return dir.appendingPathComponent(name)
    }

    /// 有效期内的本地封面；过期文件顺手删掉（下次收割重来）
    static func validURL(site: String, dramaID: String) -> URL? {
        let url = fileURL(site: site, dramaID: dramaID)
        guard let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attr[.modificationDate] as? Date else { return nil }
        if Date().timeIntervalSince(modified) > maxAge {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    /// 当前封面缓存占用（张数 + 字节，设置页「清空缓存」显示用）
    static func usage() -> (count: Int, bytes: Int64) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var count = 0
        var bytes: Int64 = 0
        for file in files where file.pathExtension.lowercased() == "jpg" {
            count += 1
            bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (count, bytes)
    }

    /// 清空封面缓存（返回清前的张数/字节，用于提示）。
    /// 只删 `covers/` 下的文件；DB 里 drama_related.cover 存的是路径，图片没了卡片会
    /// 自动退回占位底图，下次进剧集页重收时再写回，不需要动库。
    @discardableResult
    static func clearAll() -> (count: Int, bytes: Int64) {
        let before = usage()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
        return before
    }

    /// 写入（覆盖旧图：站点换图后一次收割就能纠正）
    @discardableResult
    static func store(_ data: Data, site: String, dramaID: String) -> URL? {
        let url = fileURL(site: site, dramaID: dramaID)
        do {
            try data.write(to: url, options: .atomic)
            print("MAC_DBG [Cover] STORED id=\(dramaID) bytes=\(data.count) → \(url.lastPathComponent)")
            return url
        } catch {
            print("MAC_DBG [Cover] STORE FAIL id=\(dramaID) error=\(error.localizedDescription)")
            return nil
        }
    }
}

/// 剧集海报的**全 App 唯一入口**（2026-12-12 用户要求「封面/标题/简介一次缓存，其他地方可用」）。
///
/// 为什么不需要在库里存封面路径：文件名就是 `sha256("site#dramaID")`，
/// 只要剧集页收割过一次，任何列表页（我的收藏/历史/追更/点赞）都能按同一个键算出本地文件，
/// 于是「一处收割、处处可见」。标题/简介/标签/集数在 `drama_cache` 表里，本来就已共享。
enum MacDramaPoster {
    /// 已收割且未过期的本地封面（纯文件 IO，任意线程可用）
    static func cached(site: String, dramaID: String) -> URL? {
        MacCoverCache.validURL(site: site, dramaID: dramaID)
    }

    /// 列表页补封面：对缺封面的剧**串行**各收割一次（一次只开一个隐藏 WebView，避免批量开窗），
    /// 每补到一张回调一次（主线程），调用方自行刷新对应卡片。
    /// - Parameter keys: [(site, dramaID)]
    /// - Parameter onChange: 主线程，参数是刚补好的 (site, dramaID, 本地文件)
    static func fillMissing(_ keys: [(site: String, dramaID: String)],
                            onChange: @escaping (String, String, URL) -> Void) {
        let pending = keys.filter { cached(site: $0.site, dramaID: $0.dramaID) == nil }
        guard !pending.isEmpty else { return }
        print("MAC_DBG [Cover] fillMissing count=\(pending.count) \(pending.map(\.dramaID).joined(separator: ","))")
        harvestNext(Array(pending), onChange: onChange)
    }

    private static func harvestNext(_ queue: [(site: String, dramaID: String)],
                                    onChange: @escaping (String, String, URL) -> Void) {
        guard let next = queue.first else { return }
        let rest = Array(queue.dropFirst())
        let target = SDDramaTarget(site: next.site, dramaID: next.dramaID, episodeNumber: 1)
        MacCoverHarvester.harvest(target: target) { url in
            if let url {
                print("MAC_DBG [Cover] fillMissing OK id=\(next.dramaID) \(url.lastPathComponent)")
                onChange(next.site, next.dramaID, url)
            } else {
                print("MAC_DBG [Cover] fillMissing 未拿到 id=\(next.dramaID)")
            }
            // 主线程：WebKit 回调本来在主线程，这里再去排下一部
            harvestNext(rest, onChange: onChange)
        }
    }
}

/// 一次性隐藏 WKWebView 收割器：加载剧集详情页，等站点把封面解密成 blob，再 canvas 导出 JPEG。
///
/// 为什么不用 URLSession：见文件头（密文）。
/// 为什么必须挂进真实窗口：完全脱离视图树时 WebKit 不渲染，站点的懒加载/解密链路不跑，
/// 拿到的只是占位图（iOS 侧真机实证；Mac 用 alpha 0.01 的离屏窗口规避）。
final class MacCoverHarvester: NSObject, WKNavigationDelegate {
    /// 进行中的收割器保活：闭包返回即释放会导致 webview 被连带回收，delegate 全部落空
    private static var active: [MacCoverHarvester] = []
    /// 同一次运行内已经收割过的 key，避免来回切页重复开 webview
    private static var harvestedKeys: Set<String> = []

    /// 清缓存后要能重新收割（去重表是「本次运行已抓过」，不清就永远不再抓）
    static func forgetHarvested() {
        harvestedKeys.removeAll()
        print("MAC_DBG [Cover] forgetHarvested（本次运行已抓记录已清，之后进页面会重新收割）")
    }

    /// 收割入口：命中新鲜缓存直接回调，不发请求。
    /// - Parameter completion: 主线程回调，成功给本地文件 URL
    static func harvest(target: SDDramaTarget, completion: @escaping (URL?) -> Void) {
        let key = "\(target.site)#\(target.dramaID)"
        if let cached = MacCoverCache.validURL(site: target.site, dramaID: target.dramaID) {
            print("MAC_DBG [Cover] hit cache id=\(target.dramaID)")
            completion(cached)
            return
        }
        guard !harvestedKeys.contains(key) else {
            print("MAC_DBG [Cover] SKIP alreadyHarvested id=\(target.dramaID)")
            completion(nil)
            return
        }
        harvestedKeys.insert(key)
        let harvester = MacCoverHarvester()
        active.append(harvester)
        harvester.begin(target: target) { url in
            completion(url)
            active.removeAll { $0 === harvester }
        }
    }

    private var window: NSWindow?
    private var webView: WKWebView?
    private var target: SDDramaTarget?
    private var completion: ((URL?) -> Void)?
    private var finished = false
    private var pollRound = 0
    private var pollTimer: Timer?

    private func begin(target: SDDramaTarget, completion: @escaping (URL?) -> Void) {
        self.target = target
        self.completion = completion

        let frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        let window = NSWindow(contentRect: frame,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01            // 不可见但不被 WebKit 判成「不渲染」
        window.ignoresMouseEvents = true
        window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // 与浏览页共享登录态/COOKIE
        let view = WKWebView(frame: frame, configuration: config)
        view.navigationDelegate = self
        window.contentView = view
        window.orderBack(nil)

        self.window = window
        self.webView = view

        guard let pageURL = URL(string: "\(target.site)/drama/detail/\(target.dramaID)/") else {
            finish(nil)
            return
        }
        print("MAC_DBG [Cover] harvest begin id=\(target.dramaID) url=\(pageURL.absoluteString)")
        view.load(URLRequest(url: pageURL))

        // 兜底超时：20 秒后按已有结果收尾（finish 幂等）
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.finish(MacCoverCache.validURL(site: target.site, dramaID: target.dramaID))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print("MAC_DBG [Cover] harvest provisional FAIL id=\(target?.dramaID ?? "?") err=\(error.localizedDescription)")
        finish(nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        print("MAC_DBG [Cover] harvest didFinish id=\(target?.dramaID ?? "?") → 开始轮询封面")
        poll()
    }

    /// 每 1.5s 一轮、最多 8 轮；拿到已解密的封面就收尾
    private func poll() {
        guard !finished else { return }
        pollRound += 1
        if pollRound > 8 {
            print("MAC_DBG [Cover] harvest TIMEOUT rounds=\(pollRound - 1) id=\(target?.dramaID ?? "?")")
            finish(nil)
            return
        }
        webView?.evaluateJavaScript("window.__sdAllowWide = \(pollRound >= 5 ? "true" : "false");" + Self.coverJS) { [weak self] result, error in
            guard let self, !self.finished else { return }
            if let error {
                print("MAC_DBG [Cover] harvest JS err round=\(self.pollRound) \(error.localizedDescription)")
            }
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                self.scheduleNextPoll()
                return
            }
            let diag = dict["diag"] as? String ?? "nil"
            let coverData = dict["coverData"] as? String ?? ""
            if coverData.hasPrefix("data:image"),
               let comma = coverData.firstIndex(of: ","),
               let bytes = Data(base64Encoded: String(coverData[coverData.index(after: comma)...])),
               let target = self.target,
               let stored = MacCoverCache.store(bytes, site: target.site, dramaID: target.dramaID) {
                print("MAC_DBG [Cover] harvest OK id=\(target.dramaID) round=\(self.pollRound) diag=\(diag)")
                self.finish(stored)
                return
            }
            print("MAC_DBG [Cover] harvest round=\(self.pollRound) 未拿到 coverData diag=\(diag)")
            self.scheduleNextPoll()
        }
    }

    private func scheduleNextPoll() {
        guard !finished else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.poll()
        }
    }

    private func finish(_ url: URL?) {
        guard !finished else { return }
        finished = true
        pollTimer?.invalidate()
        pollTimer = nil
        let handler = completion
        completion = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
        webView = nil
        handler?(url)
    }

    /// 收割 JS（判据 2026-12-11 在真实剧集页 dump 全部 img 后定的）：
    /// 主海报 = 竖版、不在别的剧卡片里、**不是页面自带的那张模糊背景图**、alt 命中剧名的那张。
    /// 实测该站点每页有两张同一张封面的 img：
    ///   #4 铺满整页的模糊背景（class 含 `blur`、shown 1320×1100）、#6 海报位 156×208；
    /// 老规则「可见面积最大」会挑到模糊那张，拿来做封面就是一片糊，必须显式排除 blur。
    private static let coverJS = """
    (function () {
      function idFromHref(h) {
        if (!h) return '';
        var m = String(h).match(/\\/drama\\/(?:detail|video)\\/(\\d+)/);
        return m ? m[1] : '';
      }
      function linkVideoId(im) {
        var a = im.closest ? im.closest('a[href]') : null;
        if (!a) return '';
        var h = a.getAttribute('href') || '';
        if (h.indexOf('/drama/') < 0) return '';
        return idFromHref(h);
      }
      function shownArea(im) {
        var r = im.getBoundingClientRect ? im.getBoundingClientRect() : { width: 0, height: 0 };
        return Math.max(0, r.width) * Math.max(0, r.height);
      }
      function clsOf(im) {
        var own = String(im.className || '');
        var p = im.parentElement ? String(im.parentElement.className || '') : '';
        return (own + ' ' + p).toLowerCase();
      }
      var nodes = document.querySelectorAll('img');
      var ownId = idFromHref(location.pathname);
      var title = document.title || '';
      var coverData = '';
      var diag = 'none';
      try {
        var portrait = [], plain = [], anyBig = [];
        for (var i = 0; i < nodes.length; i++) {
          var im = nodes[i];
          if (!im.complete || im.naturalWidth < 200) continue;
          var vid = linkVideoId(im);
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
        // 只有竖版（海报位）才算数：本页有宽幅 banner 的大图（品牌条 440×126，
        // alt 也是站点名、会被剧名命中），先让它等着，避免把 logo 条当封面存下来。
        // 等到第 5 轮（≈7s）还没有竖版图，才允许退而求其次用其它大图。
        var allowWide = !!window.__sdAllowWide;
        var chosen = pick(portrait, true) || pick(portrait, false);
        if (!chosen && allowWide) chosen = pick(plain, true) || pick(plain, false) || pick(anyBig, false);
        diag = 'cand portrait:' + portrait.length + ' plain:' + plain.length
          + ' all:' + anyBig.length + ' allowWide:' + (allowWide ? 1 : 0);
        if (chosen) {
          var cv = document.createElement('canvas');
          cv.width = chosen.w; cv.height = chosen.h;
          cv.getContext('2d').drawImage(chosen.im, 0, 0);
          coverData = cv.toDataURL('image/jpeg', 0.85);
          diag = 'pick ' + chosen.w + 'x' + chosen.h
            + ' shown:' + Math.round(chosen.area)
            + ' alt:' + chosen.altHit
            + ' blob:' + ((chosen.im.currentSrc || chosen.im.src || '').indexOf('blob:') === 0 ? 1 : 0)
            + ' | ' + diag;
        }
      } catch (e) {
        diag = 'err:' + (e && e.name ? e.name : 'e');
      }
      return JSON.stringify({ coverData: coverData, diag: diag, title: title });
    })()
    """
}
