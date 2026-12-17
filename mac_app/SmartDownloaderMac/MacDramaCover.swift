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
    /// 有效期（语义与实现都在共享包 `SDPosterCache`，这里只保留常量兼容调用点）
    static let maxAge: TimeInterval = SDPosterCache.maxAge

    /// Mac 侧缓存配置：Application Support/SmartDownloader/covers/*.jpg
    /// （文件名是 site#dramaID 的 SHA256，由核心统一算）
    private static var config: SDPosterCache.Config {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartDownloader", isDirectory: true)
            .appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return SDPosterCache.Config(root: base, fileExtension: "jpg")
    }

    static var dir: URL { config.root }

    /// 有效期内的本地封面（过期顺手删）
    static func validURL(site: String, dramaID: String) -> URL? {
        SDPosterCache.validURL(site: site, dramaID: dramaID, config: config)
    }

    /// 写入（覆盖旧图：站点换图后一次收割就能纠正）
    @discardableResult
    static func store(_ data: Data, site: String, dramaID: String) -> URL? {
        SDPosterCache.store(data, site: site, dramaID: dramaID, config: config)
    }

    /// 当前封面缓存占用（张数 + 字节，设置页「清空缓存」显示用）
    static func usage() -> (count: Int, bytes: Int64) {
        SDPosterCache.usage(config)
    }

    /// 清空封面缓存（返回清前的张数/字节，用于提示）。
    /// 只删 `covers/` 下的 jpg；DB 里 drama_related.cover 存的是路径，图片没了卡片会
    /// 自动退回占位底图，下次进剧集页重收时再写回，不需要动库。
    @discardableResult
    static func clearAll() -> (count: Int, bytes: Int64) {
        SDPosterCache.clearAll(config)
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
    /// 正在收割的 key → 等待回调：收割完成时一并回给同时发起的调用方
    /// （下载落盘补封面与剧集页/列表页可能同时要同一张图，后到者必须等结果而不是拿 nil）。
    private static var inFlight: [String: [(URL?) -> Void]] = [:]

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
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            print("MAC_DBG [Cover] harvest wait inflight id=\(target.dramaID) waiters=\(inFlight[key]?.count ?? 0)")
            return
        }
        guard !harvestedKeys.contains(key) else {
            print("MAC_DBG [Cover] SKIP alreadyHarvested id=\(target.dramaID)")
            completion(nil)
            return
        }
        harvestedKeys.insert(key)
        inFlight[key] = [completion]
        let harvester = MacCoverHarvester()
        active.append(harvester)
        harvester.begin(target: target) { url in
            let callbacks = inFlight.removeValue(forKey: key) ?? []
            active.removeAll { $0 === harvester }
            for callback in callbacks { callback(url) }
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
            let diag = dict["coverDiag"] as? String ?? "nil"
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

    /// 收割脚本：与 iOS 共用 `SDDramaMetaScript.metaJS`（合并了「排除别的剧卡片 /
    /// 排除模糊背景 / 竖版优先 / alt 命中剧名 / 宽图延后放行」全部判据）。
    /// 前 4 轮把 `window.__sdAllowWide` 置 false，等海报位懒加载完再允许宽图兜底。
    private static let coverJS = SDDramaMetaScript.metaJS
}
