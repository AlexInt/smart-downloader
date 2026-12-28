import SwiftUI
import WebKit
import SwiftDownloadCore

private func browserLog(_ message: String) {
    print(message)
    NSLog("%@", message)
}

/// 原生浏览器视图。网页嗅探仍由 `sniffer.js` 完成，Swift 只负责 WKWebView、导航与下载桥。
struct BrowserWebView: NSViewRepresentable {
    @Binding var address: String
    @Binding var command: BrowserCommand?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var statusText: String
    var downloads: DownloadService
    /// 剧集链接路由 → 推原生剧集页（架构评审 ④：一个路由策略）。
    /// 默认不拦（设置里开了「Web 剧集页」就放行）。
    var onRouteDrama: (SDDramaTarget) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(downloads: downloads) }

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.web = web
        context.coordinator.parent = self

        let config = web.configuration
        config.userContentController.add(context.coordinator, name: "smartDownloader")
        config.userContentController.add(context.coordinator, name: "adClean")
        config.userContentController.add(context.coordinator, name: "ageGate")
        config.userContentController.add(context.coordinator, name: "playerGuard")
        config.userContentController.add(context.coordinator, name: "adSkip")
        config.userContentController.add(context.coordinator, name: "browserURL")
        config.userContentController.addUserScript(
            WKUserScript(source: PlayerAdSkipScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: Self.browserURLScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: Self.bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // 与 iOS 浏览页同一套弹窗治理：广告浮层预隐藏 + 年龄门自动点确认。
        // 在 documentStart 注入，避免弹窗先闪一帧再被删。
        config.userContentController.addUserScript(
            WKUserScript(source: AdCleanerScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: AgeGateScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // 播放页推广浮层：站点把「下载 APP/领 VIP/扫码」等推广层盖在视频上时自动隐藏。
        // 只在 Mac 壳启用；iOS 侧 AdCleanerScript 不动。
        config.userContentController.addUserScript(
            WKUserScript(source: PlayerPopupGuardScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        downloads.onStatus = { [weak coordinator = context.coordinator] status in
            coordinator?.applyDownloadStatus(status)
        }
        context.coordinator.urlObservation = web.observe(\.url, options: [.initial, .new]) { [weak coordinator = context.coordinator] webView, _ in
            DispatchQueue.main.async {
                coordinator?.syncAddress(webView.url?.absoluteString, source: "kvo")
            }
        }

        let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let home = resources.appendingPathComponent("index.html")
        if FileManager.default.fileExists(atPath: home.path) {
            web.loadFileURL(home, allowingReadAccessTo: resources)
        } else {
            web.load(URLRequest(url: URL(string: "https://example.com")!))
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard let command else { return }
        switch command.kind {
        case .back: web.goBack()
        case .forward: web.goForward()
        case .reload: web.reload()
        case .go(let raw):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = text.range(of: "^https?://", options: .regularExpression) != nil
                ? text : "https://" + text
            if let url = URL(string: normalized) {
                web.load(URLRequest(url: url))
            }
        }
        DispatchQueue.main.async { self.command = nil }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "smartDownloader")
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "adClean")
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "ageGate")
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "playerGuard")
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "adSkip")
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "browserURL")
        coordinator.downloads.onStatus = nil
        coordinator.urlObservation = nil
        coordinator.web = nil
    }

    /// 站点是 Vue/Nuxt SPA，链接切换走 `history.pushState`；KVO 之外再拦一层，
    /// 保证地址栏和「剧集页」判定拿到的是切换后的主文档 URL。
    static let browserURLScript = """
    (() => {
      if (window.__sdBrowserURLHooked) return;
      window.__sdBrowserURLHooked = true;
      const report = () => {
        try {
          window.webkit.messageHandlers.browserURL.postMessage(location.href);
        } catch (_) {}
      };
      for (const name of ['pushState', 'replaceState']) {
        const original = history[name];
        history[name] = function() {
          const result = original.apply(this, arguments);
          report();
          return result;
        };
      }
      window.addEventListener('popstate', report);
      window.addEventListener('hashchange', report);
    })();
    """

    /// 在页面脚本之前注入 pywebview 兼容层：旧 sniffer.js/index.html 不用改调用名。
    static let bridgeJS = """
    (() => {
      if (window.pywebview && window.pywebview.api) return;
      window.__sdNativeShell = true;
      let seq = 0;
      const pending = new Map();
      window.__sdResolve = (id, value) => {
        const p = pending.get(id);
        if (!p) return;
        pending.delete(id);
        p.resolve(value);
      };
      window.__sdReject = (id, message) => {
        const p = pending.get(id);
        if (!p) return;
        pending.delete(id);
        p.reject(new Error(message || 'bridge error'));
      };
      const call = (name, args = []) => new Promise((resolve, reject) => {
        const id = String(++seq);
        pending.set(id, { resolve, reject });
        window.webkit.messageHandlers.smartDownloader.postMessage({ id, name, args });
      });
      window.pywebview = {
        api: {
          navigate: (url) => call('navigate', [url]),
          back: () => call('back', []),
          forward: () => call('forward', []),
          download: (url, title) => call('download', [url, title]),
          get_status: (id, url) => call('get_status', [id || '', url || '']),
          cancel_download: (id) => call('cancel_download', [id || ''])
        }
      };
      window.__sdStatus = { state: 'idle', current: 0, total: 0, message: '', output: '' };
      window.__sdStatusByURL = new Map();
      window.__sdSetStatus = (status) => {
        window.__sdStatus = status;
        if (status.url) {
          window.__sdStatusByURL.delete(status.url);
          window.__sdStatusByURL.set(status.url, status);
          if (window.__sdStatusByURL.size > 128) window.__sdStatusByURL.delete(window.__sdStatusByURL.keys().next().value);
        }
      };
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var web: WKWebView?
        var parent: BrowserWebView?
        let downloads: DownloadService
        var urlObservation: NSKeyValueObservation?

        init(downloads: DownloadService) {
            self.downloads = downloads
        }

        // 与 iOS 一致：不让网页 window.open / target=_blank 另开窗口。
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            print("BROWSER: window.open DROPPED url=\(navigationAction.request.url?.absoluteString ?? "nil")")
            return nil
        }

        // 用户要求 macOS 不弹窗：网页 alert/confirm/prompt 不再交给 WebKit 原生面板。
        // 年龄门由 AgeGateScript 自动点 DOM 按钮；广告浮层由 AdCleanerScript 处理。
        func webView(_ webView: WKWebView,
                     runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            print("BROWSER: JS alert DROPPED \(message.prefix(120))")
            completionHandler()
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            print("BROWSER: JS confirm DROPPED \(message.prefix(120))")
            completionHandler(false)
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            print("BROWSER: JS prompt DROPPED \(prompt.prefix(120))")
            completionHandler(nil)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            syncAddress(webView.url?.absoluteString, source: "didStart")
            parent?.canGoBack = webView.canGoBack
            parent?.canGoForward = webView.canGoForward
        }

        /// 把「本剧已下载集号表」注入给 sniffer.js（主文档加载 + SPA 软导航都调）。
        /// URL 匹配不可靠（每次直链都不同），按「剧名+当前 ep 号」判定。
        /// 「已下载 ✓」判定（2026-12-11 用户拍板「不能检测 url 吗」+ SQLite 实证）：
        /// URL 驱动（browserURL 通道每次上报都调）+ **磁盘是唯一事实**。
        /// SQLite 的 downloaded 标记不可靠（浮层下载管道不写 markDownloaded、
        /// 旧布局迁移后 folder 指向已删目录——实测 drama 3935 sort=9 downloaded=0
        /// 但 ep09.mp4 好好躺在盘上）。改为：缓存拿剧名 → 剥季尾巴 → 扫
        /// tx/<剧名>/S*/ 下真实存在的 epNN.mp4 集号。
        private let diskQueue = DispatchQueue(label: "mac.browser.downloaded-index", qos: .utility)
        private var diskScan: DispatchWorkItem?
        private var diskGeneration = 0
        private var lastDiskURL: String?

        func injectDownloadedSorts(_ webView: WKWebView) {
            let raw = webView.url?.absoluteString ?? ""
            // 页面变化先清旧标记，不等待慢盘；同页更新则保留已有显示。
            if lastDiskURL != raw {
                lastDiskURL = raw
                webView.evaluateJavaScript("window.__sdDownloadedSorts = []; document.dispatchEvent(new Event('sd-downloaded-sorts'));")
            }
            diskGeneration &+= 1
            let generation = diskGeneration
            diskScan?.cancel()
            guard let target = SDDramaTarget.parse(raw) else { return }
            let work = DispatchWorkItem { [weak self, weak webView] in
                let name = SDDramaCache.load(site: target.site, dramaID: target.dramaID)?.name
                let sorts = name.map { SDEpisodeIndex.downloadedSorts(seriesName: SDDramaCache.storageName(for: $0, site: target.site, dramaID: target.dramaID)) } ?? []
                DispatchQueue.main.async {
                    guard let self, let webView, self.diskGeneration == generation,
                          webView.url?.absoluteString == raw else { return }
                    webView.evaluateJavaScript("window.__sdDownloadedSorts = \(sorts); document.dispatchEvent(new Event('sd-downloaded-sorts'));")
                }
            }
            diskScan = work
            diskQueue.asyncAfter(deadline: .now() + 0.05, execute: work)
        }

        /// 路由去重：同一部剧只推一次原生页（iOS 同口径 lastAutoDramaKey）
        private var lastRoutedDramaKey: String = ""

        /// 剧集链接 → 推原生剧集页（架构评审 ④）。
        /// 两条入口共用：① decidePolicy（整页导航）② browserURL 上报（SPA pushState）。
        func routeToDrama(_ target: SDDramaTarget, explicit: Bool = false) {
            let key = "\(target.site)#\(target.dramaID)"
            guard explicit || lastRoutedDramaKey != key else {
                print("MAC_DBG [Route] 剧集 \(key) 已推过，跳过（去重）")
                return
            }
            lastRoutedDramaKey = key
            print("MAC_DBG [Route] 推原生剧集页 \(key)")
            parent?.onRouteDrama(target)
        }

        private func routeCommittedURL(_ webView: WKWebView) {
            guard !MacDramaRoutePreferences.useWebDramaPage,
                  let target = SDDramaTarget.parse(webView.url?.absoluteString ?? "") else {
                lastRoutedDramaKey = ""
                return
            }
            routeToDrama(target)
        }

        /// 磁盘扫描逻辑已下沉 SwiftDownloadCore（SDEpisodeIndex.downloadedSorts）——
        /// 浮层按钮与选集格/已下载面板共用同一事实源。

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent?.canGoBack = webView.canGoBack
            parent?.canGoForward = webView.canGoForward
            syncAddress(webView.url?.absoluteString, source: "didFinish")
            guard webView.url?.scheme != "file" else { return }
            routeCommittedURL(webView)
            injectDownloadedSorts(webView)
            if let js = Bundle.main.url(forResource: "sniffer", withExtension: "js"),
               let source = try? String(contentsOf: js, encoding: .utf8) {
                webView.evaluateJavaScript(source) { result, err in
                    if let err {
                        print("MAC_DBG [Sniffer] 注入失败: \(err.localizedDescription)")
                    } else {
                        print("MAC_DBG [Sniffer] 注入完成 \(webView.url?.path.prefix(60) ?? "?")")
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didSameDocumentNavigation navigation: WKNavigation!) {
            syncAddress(webView.url?.absoluteString, source: "sameDocument")
            routeCommittedURL(webView)
            // SPA 软导航进剧集播放页：重注入已下载集号表（didFinish 只在主文档加载跑一次，
            // 站点是 Vue SPA，首页注入时 sorts=[]，进 ep-N 页不重注入就是「已下载✓」失效的根因）
            injectDownloadedSorts(webView)
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, url.scheme == "file",
               navigationAction.targetFrame?.isMainFrame == true {
                let root = Bundle.main.resourceURL?.standardizedFileURL
                let file = url.standardizedFileURL
                if let root, file.path.hasPrefix(root.path + "/") {
                    decisionHandler(.allow)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            // 剧集链接 → 原生剧集页（架构评审 ④「浏览页路由一个策略」，与 iOS 同口径：
            // 默认拦下并推原生页；设置里开「Web 剧集页」则放行走网页）。
            if navigationAction.targetFrame?.isMainFrame != false,
               let url = navigationAction.request.url,
               let target = SDDramaTarget.parse(url.absoluteString),
               !MacDramaRoutePreferences.useWebDramaPage {
                print("MAC_DBG [Route] 拦截剧集链接 \(target.dramaID) → 推原生剧集页")
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self] in
                    self?.routeToDrama(target, explicit: navigationAction.navigationType == .linkActivated)
                }
                return
            }
            decisionHandler(.allow)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "browserURL" {
                guard message.frameInfo.isMainFrame else { return }
                syncAddress(message.body as? String, source: "js")
                // 剧集链接路由（架构评审 ④）：站点是 Vue SPA，点进剧集页走
                // history.pushState，没有 decidePolicy 回调——URL 上报通道才是
                // SPA 路由的真实触发点。与原生导航拦截共用同一个判定与去重。
                if let raw = message.body as? String,
                   let target = SDDramaTarget.parse(raw),
                   !MacDramaRoutePreferences.useWebDramaPage {
                    routeToDrama(target)
                } else { lastRoutedDramaKey = "" }
                // URL 驱动的已下载判定（2026-12-11 用户拍板「你不能检测 url 吗」）：
                // page 脚本每次 URL 变化都走这条通道（pushState/replaceState/hash
                // 全覆盖，比 WKNavigation 回调可靠），原生收到即推最新已下载集号表。
                if let web = web {
                    injectDownloadedSorts(web)
                }
                return
            }
            if message.name == "adClean" {
                print("BROWSER: adClean \(message.body as? String ?? "?")")
                return
            }
            if message.name == "ageGate" {
                print("BROWSER: ageGate \(message.body as? String ?? "?")")
                return
            }
            if message.name == "playerGuard" {
                print("BROWSER: playerGuard \(message.body as? String ?? "?")")
                return
            }
            if message.name == "adSkip" {
                print("BROWSER: adSkip \(message.body as? String ?? "?")")
                return
            }
            guard message.name == "smartDownloader",
                  let body = message.body as? [String: Any],
                  let id = body["id"] as? String,
                  let name = body["name"] as? String else { return }
            let args = body["args"] as? [Any] ?? []
            switch name {
            case "navigate":
                if let raw = args.first as? String {
                    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    let normalized = text.range(of: "^https?://", options: .regularExpression) != nil
                        ? text : "https://" + text
                    if let url = URL(string: normalized) { web?.load(URLRequest(url: url)) }
                }
                resolve(id, value: true)
            case "back":
                web?.goBack()
                resolve(id, value: true)
            case "forward":
                web?.goForward()
                resolve(id, value: true)
            case "reload":
                web?.reload()
                resolve(id, value: true)
            case "download":
                let url = args.first as? String ?? ""
                let title = args.dropFirst().first as? String ?? ""
                // 浮层下载落在剧集播放页时（/drama/video/<id>/ep-N/），带上剧集上下文：
                // 剧名从网页标题剥掉「第N集…」尾巴，集号从 URL ep-N —— 走剧集布局
                // （剧名/S02/剧名_s02epN.mp4），不再是 tx/<网页标题>/ 散装目录。
                // （2026-12-11 用户实报「我下载的是 s02 的剧集呀」——浮层下载落散装目录）
                let target = SDDramaTarget.parse(web?.url?.absoluteString ?? parent?.address ?? "")
                let pageName = Self.seriesName(fromPageTitle: title)
                diskQueue.async { [weak self] in
                    guard let self else { return }
                    var task = SDDownloadTask(url: url, title: title)
                    var episode: DownloadService.EpisodeTask?
                    if let target, !pageName.isEmpty {
                        let cached = SDDramaCache.load(site: target.site, dramaID: target.dramaID)
                        let name = cached?.name ?? pageName
                        let sort = target.episodeNumber
                        if let entry = cached?.episodes.first(where: { $0.sort == sort }) {
                            episode = DownloadService.EpisodeTask(site: target.site, dramaID: target.dramaID, episodeID: entry.id, sort: sort, title: title, seriesTitle: name)
                        }
                        let storage = SDDramaCache.storageName(for: name, site: target.site, dramaID: target.dramaID)
                        task = SDDownloadTask(url: url, title: title, seriesName: storage,
                                              episodeSort: target.episodeNumber)
                    }
                    let taskID = self.downloads.startTaskID(task, episode: episode) ?? self.downloads.taskID(forURL: url)
                    DispatchQueue.main.async { [weak self] in
                        self?.resolve(id, value: ["ok": taskID != nil, "taskID": taskID ?? ""])
                    }
                }
            case "get_status":
                let taskID = args.first as? String ?? ""
                let url = args.dropFirst().first as? String ?? ""
                resolve(id, value: downloads.status(id: taskID.isEmpty ? downloads.taskID(forURL: url) : taskID))
            case "cancel_download":
                if let taskID = args.first as? String, !taskID.isEmpty { downloads.cancel(id: taskID) }
                resolve(id, value: true)
            default:
                resolve(id, value: NSNull())
            }
        }

        /// 网页标题 → 剧名：「有五个姐姐的我第二季 第9集在线观看 - 野果短剧」
        /// →「有五个姐姐的我第二季」（剥集数尾巴与站点名）。
        static func seriesName(fromPageTitle title: String) -> String {
            var name = title
            if let idx = name.range(of: " 第\\d+集", options: .regularExpression) {
                name = String(name[name.startIndex..<idx.lowerBound])
            }
            if let idx = name.range(of: " - ", options: .regularExpression)?.lowerBound {
                name = String(name[name.startIndex..<idx])
            }
            return name.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        fileprivate func syncAddress(_ raw: String?, source: String) {
            guard let raw,
                  let url = URL(string: raw),
                  url.scheme == "http" || url.scheme == "https" else {
                browserLog("BROWSER: URL[\(source)] ignored raw=\(raw ?? "nil")")
                return
            }
            let current = url.absoluteString
            if parent?.address != current {
                parent?.address = current
            }
            let target = SDDramaTarget.parse(current)
            let detail = target.map { "target=\($0.dramaID) ep=\($0.episodeNumber)" } ?? "target=nil"
            browserLog("BROWSER: URL[\(source)] url=\(current) \(detail)")
        }

        func applyDownloadStatus(_ status: [String: Any]) {
            statusClearWork?.cancel()
            statusClearWork = nil
            let state = status["state"] as? String ?? "idle"
            let current = status["current"] as? Int ?? 0
            let total = status["total"] as? Int ?? 0
            print("MAC_DBG [Status] →顶栏 state=\(state) cur=\(current)/\(total) ep=\(status["episodeSort"] ?? "-")")
            // 剧集任务带 episodeSort（2026-12-11 三处状态不一致修复）：顶栏与浮层
            // 同源（同一份 current），剧集任务也进全局管道，顶栏显示集号。
            let episodeSort = status["episodeSort"] as? Int
            let label = episodeSort.map { "第\($0)集 " } ?? ""
            switch state {
            case "waiting":
                parent?.statusText = "\(label)排队中"
            case "parsing":
                parent?.statusText = "\(label)解析中"
            case "downloading":
                let pct = total > 0 ? current * 100 / total : 0
                parent?.statusText = "\(label)下载中 \(current)/\(total) (\(pct)%)"
            case "saving":
                parent?.statusText = "\(label)正在保存 MP4"
            case "done":
                parent?.statusText = "\(label)下载完成"
                scheduleStatusClear()
            case "error":
                parent?.statusText = "下载失败：\(status["message"] as? String ?? "未知错误")"
                scheduleStatusClear()
            default:
                parent?.statusText = ""
            }
            let json = Self.json(status)
            print("MAC_DBG [Status] →JS __sdSetStatus(\(json.prefix(120))) web=\(web != nil)")
            web?.evaluateJavaScript("window.__sdSetStatus(\(json));") { _, err in
                if let err { print("MAC_DBG [Status] JS 注入失败: \(err)") }
            }
        }

        /// 终态 3s 后自动清顶栏（2026-12-11 用户实报「下载完成」钉死）：
        /// 代际令牌防旧定时器清掉新状态。
        private var statusClearWork: DispatchWorkItem?
        private func scheduleStatusClear() {
            statusClearWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                print("MAC_DBG [Status] 顶栏 3s 到期清空（此前=\(self?.parent?.statusText.prefix(20) ?? "?")）")
                self?.parent?.statusText = ""
            }
            statusClearWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
            print("MAC_DBG [Status] 终态顶栏 3s 后自动清空已排程")
        }

        private func resolve(_ id: String, value: Any) {
            print("MAC_DBG [Bridge] resolve id=\(id) value=\(String(describing: value).prefix(100))")
            web?.evaluateJavaScript("window.__sdResolve(\(Self.json(id)), \(Self.json(value)));") { _, err in
                if let err { print("MAC_DBG [Bridge] resolve 注入失败 id=\(id): \(err.localizedDescription)") }
            }
        }

        private static func json(_ value: Any) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let text = String(data: data, encoding: .utf8) else { return "null" }
            return text
        }
    }
}
