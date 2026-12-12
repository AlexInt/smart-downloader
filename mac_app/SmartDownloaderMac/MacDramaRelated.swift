import Foundation
import WebKit
import SwiftDownloadCore

// MARK: - 猜你喜欢（Mac）
//
// 数据从哪来：**网页 DOM 收割**，不是 App 接口。
// 加密的 App 详情接口（`drama/detail`）响应里没有 related 字段（2026-12-12 实证：
// api_detail 的键里没有 related_list，唯一能给出推荐的是网页版「猜你喜欢」区块）。
// 因此这里和封面收割同一条路：隐藏 WKWebView 打开剧集页 → 滚动到底触发懒加载 →
// 站点 JS 已把图解密成 blob: → canvas 导出缩略 JPEG + 读卡片标题/播放量 →
// 落 `drama_related` 表（SDDramaCache.saveRelated）供剧集页直接读库。
//
// 为什么要滚动到底：推荐区在页面最下面，图片靠 IntersectionObserver 懒加载，
// 不滚到位就只有 1px 占位图（iOS 侧真机实证 rec=0）。
//
// 主线程约定：收割器状态只在主线程访问（WebKit 回调本来就在主线程）。

enum MacRelatedHarvester {
    /// 进行中的收割器保活：闭包返回即释放会连带回收 webview，delegate 全部落空
    private static var active: [Core] = []
    /// 同一次运行内已收割过的 key（来回切页不重复开 webview）
    private static var harvestedKeys: Set<String> = []

    /// 入口。- Parameter completion: 主线程回调，返回写库后的推荐列表（失败给空数组）
    static func harvest(target: SDDramaTarget, completion: @escaping ([SDRecommendation]) -> Void) {
        let key = "\(target.site)#\(target.dramaID)"
        guard !harvestedKeys.contains(key) else {
            print("MAC_DBG [Related] SKIP alreadyHarvested id=\(target.dramaID)")
            completion(SDDramaCache.relatedDramas(site: target.site, dramaID: target.dramaID))
            return
        }
        harvestedKeys.insert(key)
        print("MAC_DBG [Related] harvest begin id=\(target.dramaID)")
        let core = Core(target: target)
        active.append(core)
        core.run { saved in
            active.removeAll { $0 === core }
            completion(saved)
        }
    }

    /// 单次收割：一行隐藏窗口 + WKWebView，用完即弃
    private final class Core: NSObject, WKNavigationDelegate {
        private let target: SDDramaTarget
        private let window: NSWindow
        private let webView: WKWebView
        private var completion: (([SDRecommendation]) -> Void)?
        private var finished = false

        init(target: SDDramaTarget) {
            self.target = target
            // 必须挂进真实窗口：完全脱离视图树时 WebKit 不渲染，懒加载不回调（与封面收割同因）
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 1000),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.alphaValue = 0.01
            window.ignoresMouseEvents = true
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()   // 与浏览页共享登录态
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1400, height: 1000),
                                configuration: config)
            super.init()
            webView.navigationDelegate = self
            window.contentView = webView
            window.orderBack(nil)
        }

        func run(completion: @escaping ([SDRecommendation]) -> Void) {
            self.completion = completion
            let url = "\(target.site)/drama/detail/\(target.dramaID)/"
            print("MAC_DBG [Related] load \(url)")
            webView.load(URLRequest(url: URL(string: url)!))
            // 兜底：16s 后按已拿到的部分收尾（finish 幂等）
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in
                self?.finish(items: [])
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // 等首屏渲染 → 滚到底触发推荐区懒加载 → 再等解密/解码
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self else { return }
                self.webView.evaluateJavaScript("window.scrollTo(0, document.body.scrollHeight); 1") { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                        self.collect()
                    }
                }
            }
        }

        private func collect() {
            webView.evaluateJavaScript(Self.collectJS(ownID: target.dramaID)) { [weak self] result, error in
                guard let self else { return }
                if let error {
                    print("MAC_DBG [Related] JS ERR \(error.localizedDescription)")
                    self.finish(items: [])
                    return
                }
                guard let text = result as? String,
                      let data = text.data(using: .utf8),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let rawItems = root["items"] as? [[String: Any]] else {
                    print("MAC_DBG [Related] parse FAIL raw=\(String(describing: result).prefix(120))")
                    self.finish(items: [])
                    return
                }
                print("MAC_DBG [Related] diag=\(root["diag"] as? String ?? "-") items=\(rawItems.count)")
                var saved: [SDRecommendation] = []
                for raw in rawItems {
                    guard let idText = raw["id"] as? String, let id = Int(idText) else { continue }
                    // 推荐卡封面同样只能从 blob 导出，落与封面同一套哈希缓存（site#dramaID）
                    var coverPath: String?
                    if let dataURL = raw["cover"] as? String,
                       let bytes = Self.decodeDataURL(dataURL),
                       let file = MacCoverCache.store(bytes, site: self.target.site, dramaID: idText) {
                        coverPath = file.path
                    }
                    saved.append(SDRecommendation(
                        videoID: id,
                        title: raw["title"] as? String,
                        cover: coverPath,
                        tags: nil,
                        playCount: nil,
                        playCountText: raw["play"] as? String,
                        serializeStatusText: raw["badge"] as? String,
                        contentAccessType: nil))
                }
                self.finish(items: saved)
            }
        }

        private func finish(items: [SDRecommendation]) {
            guard !finished else { return }
            finished = true
            if !items.isEmpty {
                SDDramaCache.saveRelated(site: target.site, dramaID: target.dramaID, items: items)
            } else {
                print("MAC_DBG [Related] finish EMPTY id=\(target.dramaID)（保留库里旧快照）")
            }
            window.orderOut(nil)
            webView.stopLoading()
            completion?(items)
            completion = nil
        }

        private static func decodeDataURL(_ text: String) -> Data? {
            guard let comma = text.firstIndex(of: ",") else { return nil }
            return Data(base64Encoded: String(text[text.index(after: comma)...]))
        }

        /// 抓「猜你喜欢」区块的卡片。标题/播放量从卡片 innerText 里按站点文案拆：
        /// 实测形如 `11W播放 时间停止`、`完结5.8W播放 杭州东渡…`。
        private static func collectJS(ownID: String) -> String {
            """
            (function(){
              var ownID = "\(ownID)";
              var diag = [];
              // 1) 定位区块：文本以「猜你喜欢」开头且内部有多张剧集卡的容器
              var scope = null;
              var cands = document.querySelectorAll('section, div');
              for (var i = 0; i < cands.length; i++) {
                var el = cands[i];
                var t = (el.innerText || '').trim();
                if (t.indexOf('猜你喜欢') !== 0) continue;
                if (el.querySelectorAll('a[href*="/drama/detail/"]').length < 3) continue;
                if (!scope || el.innerText.length < scope.innerText.length) scope = el;
              }
              if (!scope) { diag.push('noScope'); scope = document.body; }
              // 2) 逐卡提取
              function cover(img) {
                try {
                  var nw = img.naturalWidth || 0, nh = img.naturalHeight || 0;
                  if (!nw || !nh || nw < 120) return null;
                  var tw = 200, th = 267;          // 3:4 缩略，够 116pt 卡显示
                  var cv = document.createElement('canvas');
                  cv.width = tw; cv.height = th;
                  var ctx = cv.getContext('2d');
                  var k = Math.max(tw / nw, th / nh);   // object-fit: cover
                  var dw = nw * k, dh = nh * k;
                  ctx.drawImage(img, (tw - dw) / 2, (th - dh) / 2, dw, dh);
                  return cv.toDataURL('image/jpeg', 0.72);
                } catch (e) { return null; }
              }
              var out = [], seen = {};
              var anchors = scope.querySelectorAll('a[href*="/drama/detail/"]');
              for (var j = 0; j < anchors.length && out.length < 10; j++) {
                var a = anchors[j];
                var m = (a.getAttribute('href') || '').match(/\\/drama\\/detail\\/(\\d+)/);
                if (!m) continue;
                var id = m[1];
                if (id === ownID || seen[id]) continue;
                seen[id] = 1;
                var raw = (a.innerText || '').replace(/\\s+/g, ' ').trim();
                if (!raw) continue;
                var badge = null;
                var bm = raw.match(/^(完结|连载|更新至[^ ]*|全集)/);
                if (bm) { badge = bm[1]; raw = raw.slice(badge.length).trim(); }
                var play = null;
                var pm = raw.match(/([\\d.]+\\s*[Ww万万]?)\\s*播放/);
                if (pm) { play = pm[1].replace(/\\s+/g, '') + '播放'; raw = raw.replace(pm[0], ' ').trim(); }
                var title = raw.replace(/\\s+/g, ' ').trim();
                if (!title) continue;
                var img = a.querySelector('img');
                out.push({ id: id, title: title, play: play, badge: badge,
                           cover: img ? cover(img) : null });
              }
              diag.push('scope:' + (scope === document.body ? 'body' : scope.tagName) + ' cards:' + out.length);
              return JSON.stringify({ items: out, diag: diag.join(' ') });
            })()
            """
        }
    }
}
