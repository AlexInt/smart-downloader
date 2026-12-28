import Foundation
import WebKit
import SwiftDownloadCore

// MARK: - 猜你喜欢（Mac）
//
// 数据源以**标签列表页**为主：`{site}/tag/{剧自己的第一个标签}/`。
//
// 为什么不直接抓详情页的「猜你喜欢」区块（2026-12-12 查清的坑）：
// 那个区块是「服务端渲染一份 + 客户端再绑一份」，两份列表**可能完全是不同的剧**——
// 同一张卡上「文字/海报」属于 A 剧，`href` 却指向 B 剧（实测卡面「姨见钟情」的 href
// 是 4665，而 4665 的剧名是「神豪外挂」）。用户看到的是卡面，点进去的是 href，
// 于是出现「点卡片进到另外一个剧集」。对比测试证明**标签页/列表页是自洽的**
// （id ↔ 卡面标题 ↔ 海报三者一致，抽 4 张核对全部命中）。
//
// 所以：
//   1) 主路径：用剧自己的标签打开标签列表页 → 卡片的 id/标题/海报天然一致；
//   2) 兜底路径：没有标签（老缓存行）时仍抓详情页「猜你喜欢」，但**只用接口剧名
//      对齐卡片文字**，对不上的卡直接丢掉（宁缺毋滥，绝不让点开的剧和卡面不符）。
//
// 封面依旧只能从 blob 导出：图床下发密文，站点 JS 解密成 blob:，再 canvas 缩 JPEG。
// 滚动到底是为了触发 IntersectionObserver 懒加载（不滚就全是 1px 占位图）。
//
// 主线程约定：收割器状态只在主线程访问（WebKit 回调本来就在主线程）。

enum MacRelatedHarvester {
    /// 进行中的收割器保活：闭包返回即释放会连带回收 webview，delegate 全部落空
    private static var active: [Core] = []
    /// 同一次运行内已收割过的 key（来回切页不重复开 webview）
    private static var harvestedKeys: Set<String> = []

    /// 清缓存后允许重新收割（推荐卡海报也在 covers/ 里，被清掉就要能补回来）
    static func forgetHarvested() {
        harvestedKeys.removeAll()
        print("MAC_DBG [Related] forgetHarvested")
    }
    /// 推荐条数上限（卡片一屏 6 张够用，多了也没人横着划到底）
    static let maxCards = 10

    /// 入口。- Parameter completion: 主线程回调，返回写库后的推荐列表（失败给空数组）
    static func harvest(target: SDDramaTarget, completion: @escaping ([SDRecommendation]) -> Void) {
        let key = "\(target.site)#\(target.dramaID)"
        guard !harvestedKeys.contains(key) else {
            print("MAC_DBG [Related] SKIP alreadyHarvested id=\(target.dramaID)")
            completion(SDDramaCache.relatedDramas(site: target.site, dramaID: target.dramaID))
            return
        }
        harvestedKeys.insert(key)
        let tag = firstTag(for: target)
        print("MAC_DBG [Related] harvest begin id=\(target.dramaID) tag=\(tag ?? "nil")")
        let core = Core(target: target, tag: tag)
        active.append(core)
        core.run { saved in
            active.removeAll { $0 === core }
            completion(saved)
        }
    }

    /// 剧自己的第一个标签（接口 tags 是空格分隔的字符串，库里就有，离线可取）。
    /// 标签页地址 = `{site}/tag/{百分号编码的标签}/`。
    static func firstTag(for target: SDDramaTarget) -> String? {
        guard let entry = SDDramaCache.load(site: target.site, dramaID: target.dramaID),
              let tags = entry.tags, !tags.isEmpty else { return nil }
        let first = tags.split(whereSeparator: { $0 == " " || $0 == "、" || $0 == "," })
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first, !first.isEmpty else { return nil }
        return first.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
    }

    /// 单次收割：一行隐藏窗口 + WKWebView，用完即弃
    private final class Core: NSObject, WKNavigationDelegate {
        private let target: SDDramaTarget
        private let tag: String?
        private let window: NSWindow
        private let webView: WKWebView
        private var completion: (([SDRecommendation]) -> Void)?
        private var finished = false
        /// 清单页 → 详情页兜底 的切换标记
        private var usingDetailFallback = false

        init(target: SDDramaTarget, tag: String?) {
            self.target = target
            self.tag = tag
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
            let url = listURL
            print("MAC_DBG [Related] load \(url)")
            webView.load(URLRequest(url: URL(string: url)!))
            // 兜底收尾（finish 幂等）：翻页 + 懒加载 + 兜底路径的接口查名都在这个窗口内
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.finish(items: [])
            }
        }

        /// 主路径是标签列表页；没有标签就走详情页「猜你喜欢」兜底
        private var listURL: String {
            if let tag { return "\(target.site)/tag/\(tag)/" }
            return "\(target.site)/drama/detail/\(target.dramaID)/"
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // 等首屏渲染 → 滚到底触发懒加载 → 再等解密/解码
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self else { return }
                self.scrollThenCollect(rounds: 2)
            }
        }

        /// 列表页一屏放不下多少张，滚两次把后面的卡催出来
        private func scrollThenCollect(rounds: Int) {
            webView.evaluateJavaScript("window.scrollTo(0, document.body.scrollHeight); 1") { [weak self] _, _ in
                guard let self else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if rounds > 1 {
                        self.scrollThenCollect(rounds: rounds - 1)
                    } else {
                        self.collect()
                    }
                }
            }
        }

        private func collect() {
            webView.evaluateJavaScript(Self.collectJS(ownID: target.dramaID, isTagPage: tag != nil)) { [weak self] result, error in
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
                print("MAC_DBG [Related] diag=\(root["diag"] as? String ?? "-") items=\(rawItems.count) "
                      + "source=\(self.tag == nil ? "detail" : "tag")")
                let cards: [Card] = rawItems.compactMap { raw in
                    guard let idText = raw["id"] as? String, let title = raw["title"] as? String,
                          !title.isEmpty else { return nil }
                    let cover = (raw["cover"] as? String).flatMap(Self.decodeDataURL)
                    return Card(hrefID: idText, title: title,
                                play: raw["play"] as? String,
                                badge: raw["badge"] as? String,
                                cover: cover)
                }
                if self.tag != nil {
                    // 标签页 id/标题/海报自洽，直接落库
                    self.persist(cards: cards.map {
                        Binding(videoID: $0.hrefID, title: $0.title, play: $0.play,
                                badge: $0.badge, cover: $0.cover)
                    })
                    return
                }
                // 兜底：详情页「猜你喜欢」的卡面与 href 可能不是同一部剧，用接口剧名对齐
                DispatchQueue.global(qos: .userInitiated).async {
                    let ids = Array(Set(cards.map(\.hrefID)))
                    let names = SDDramaSession(target: self.target).fetchNames(playletIDs: ids)
                    let bindings = Self.bindByTitle(cards: cards, names: names)
                    print("MAC_DBG [Related] bind cards=\(cards.count) names=\(names.count) "
                          + "kept=\(bindings.count) dropped=\(cards.count - bindings.count)")
                    DispatchQueue.main.async { self.persist(cards: bindings) }
                }
            }
        }

        /// 落封面 + 写 `drama_related`（主线程调用）
        private func persist(cards: [Binding]) {
            var saved: [SDRecommendation] = []
            // 标签列表中的成员确实属于该标签；详情兜底或页面重定向不得推断标签。
            let decodedTag = tag?.removingPercentEncoding
            let verifiedTag = webView.url?.path.contains("/tag/") == true
                && webView.url?.lastPathComponent == decodedTag ? decodedTag : nil
            for card in cards {
                // 推荐卡海报落与主封面同一套哈希缓存（site#dramaID），点开那部剧也能直接复用
                var coverPath: String?
                if let bytes = card.cover,
                   let file = MacCoverCache.store(bytes, site: target.site, dramaID: card.videoID) {
                    coverPath = file.path
                }
                saved.append(SDRecommendation(
                    videoID: Int(card.videoID),
                    title: card.title,
                    cover: coverPath,
                    tags: verifiedTag,
                    playCount: SDDramaCardMetadata.parseCount(card.play),
                    playCountText: card.play,
                    serializeStatusText: card.badge,
                    contentAccessType: nil))
            }
            finish(items: saved)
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

        // MARK: - 数据整形（纯函数，便于推演）

        /// 页面上看到的一张卡：海报 + 卡片文字；`hrefID` 在标签页里可信，
        /// 在详情页「猜你喜欢」里只作兜底线索。
        struct Card {
            let hrefID: String
            let title: String
            let play: String?
            let badge: String?
            let cover: Data?
        }

        struct Binding {
            let videoID: String
            let title: String
            let play: String?
            let badge: String?
            let cover: Data?
        }

        /// 剧名比对口径：去空白/标点、小写化（「荒岛求生：离队赢家」=「荒岛求生 离队赢家」），
        /// 与 iOS `DramaMetaHarvester.titleKey` 同一套。
        /// 归一化口径在共享包（`SDTitleMatch`）：iOS 的 bindRecCovers 与这里的 bindByTitle
        /// 是同一套规则，不能再各写一份（两边各踩过一次错配）。
        static func titleKey(_ raw: String?) -> String {
            SDTitleMatch.normalize(raw)
        }

        /// 卡片文字 ↔ 接口剧名对齐（纯函数，无 IO）：剧号取接口那一个，照片/播放量取卡片那一个。
        /// 对不上就丢——详情页那套卡面与 href 不同源，宁可少几张也不能点错剧。
        static func bindByTitle(cards: [Card], names: [String: String]) -> [Binding] {
            guard !names.isEmpty else {
                print("MAC_DBG [Related] 无接口剧名 → 兜底路径放弃（不按 href 硬绑，避免点错剧）")
                return []
            }
            let entries = names
                .compactMap { id, name -> (id: String, name: String, key: String)? in
                    let key = titleKey(name)
                    return key.count >= 2 ? (id, name, key) : nil
                }
                .sorted { $0.name.count > $1.name.count }
            var usedCard = Set<Int>()
            var result: [Binding] = []
            for entry in entries {
                guard let index = SDTitleMatch.firstMatch(candidates: cards.map(\.title),
                                                          wanted: entry.name,
                                                          used: usedCard) else { continue }
                usedCard.insert(index)
                let card = cards[index]
                result.append(Binding(videoID: entry.id, title: card.title, play: card.play,
                                      badge: card.badge, cover: card.cover))
            }
            return result
        }

        private static func decodeDataURL(_ text: String) -> Data? {
            guard let comma = text.firstIndex(of: ",") else { return nil }
            return Data(base64Encoded: String(text[text.index(after: comma)...]))
        }

        /// 抓卡片的 JS。主路径（标签页）扫整页；兜底路径（详情页）先定位「猜你喜欢」区块。
        /// 标题/播放量从卡片 innerText 里按站点文案拆：实测形如 `11W播放 时间停止`、
        /// `完结5.8W播放 杭州东渡…`、`新6.6W播放 舅妈的寒假`。
        private static func collectJS(ownID: String, isTagPage: Bool) -> String {
            """
            (function(){
              var ownID = "\(ownID)";
              var TAG_PAGE = \(isTagPage ? "true" : "false");
              var diag = [];
              var scope = document.body;
              // 详情页兜底：定位「猜你喜欢」区块（文本以它开头、且内部有多张剧集卡）
              if (!TAG_PAGE) {
                var cands = document.querySelectorAll('section, div');
                var found = null;
                for (var i = 0; i < cands.length; i++) {
                  var el = cands[i];
                  if ((el.innerText || '').trim().indexOf('猜你喜欢') !== 0) continue;
                  if (el.querySelectorAll('a[href*="/drama/detail/"]').length < 3) continue;
                  if (!found || el.innerText.length < found.innerText.length) found = el;
                }
                if (found) { scope = found; diag.push('scope:' + found.tagName); }
                else { diag.push('noScope'); }
              }
              function cover(img) {
                try {
                  var nw = img.naturalWidth || 0, nh = img.naturalHeight || 0;
                  if (!nw || !nh || nw < 120 || nh < 120) return null;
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
              for (var j = 0; j < anchors.length; j++) {
                var a = anchors[j];
                var m = (a.getAttribute('href') || '').match(/\\/drama\\/detail\\/(\\d+)/);
                if (!m) continue;
                var id = m[1];
                if (id === ownID || seen[id]) continue;
                var img = a.querySelector('img');
                if (!img) continue;
                seen[id] = 1;
                var raw = (a.innerText || '').replace(/\\s+/g, ' ').trim();
                if (!raw) continue;
                var badge = null;
                var bm = raw.match(/^(完结|连载|更新至[^ ]*|全集|新)/);
                if (bm) { badge = bm[1]; raw = raw.slice(badge.length).trim(); }
                var play = null;
                var pm = raw.match(/([\\d.]+\\s*[Ww万万]?)\\s*播放/);
                if (pm) { play = pm[1].replace(/\\s+/g, '') + '播放'; raw = raw.replace(pm[0], ' ').trim(); }
                var title = raw.replace(/\\s+/g, ' ').trim();
                if (!title) continue;
                out.push({ id: id, title: title, play: play, badge: badge, cover: cover(img) });
                if (out.length >= 10) break;
              }
              diag.push('cards:' + out.length);
              return JSON.stringify({ items: out, diag: diag.join(' ') });
            })()
            """
        }
    }
}
