import Foundation
import WebKit
import SwiftDownloadCore

// MARK: - WebKit 网络栈兜底通道
//
// 部分视频资源站点的 WAF 按客户端 TLS 指纹掐连接：WKWebView(Safari 栈) 能过，URLSession 在部分
// 真机网络下握手即被 RST，表现为 -1200 "TLS错误导致安全连接失败"。
// App 浏览页(WKWebView)实测可正常加载站点，故下载请求降级走同一网络栈(WKDownload)。
//
// 载体选择（真机实测）：iOS 上脱离视图树、未加载任何内容的隐藏 WKWebView 发起的
// WKDownload 会直接以 "DownloadFailed" 失败（无活跃页面上下文/前台网络会话），
// 因此优先复用浏览页那个真实附加在视图树里的 WKWebView，仅在其不可用时
// 退回隐藏 webview（Mac 冒烟测试场景）。
//
// 实现说明（GCD 版）:
// - fetch 是同步阻塞接口，只允许在后台工作线程调用：主线程发起下载，
//   工作线程用信号量等结果（120s 超时兜底；WKDownload 本身无超时回调）
// - startDownload(using:) 只有 async API（Apple 无 completion 变体），
//   是代码库两处 async 岛之一（另一处：PlaybackPlayerService 资产加载）；
//   每次请求独立完成闸门；超时清掉 WKDownload 与临时文件。
// - 所有可变状态只在主线程访问（WebKit 固定在主线程回调）

final class WebKitFetcher: NSObject {
    static let shared = WebKitFetcher()

    /// 浏览页真实附加在视图树上的 WKWebView（真机蜂窝网络下被证实可过 WAF）
    private weak var hostWebView: WKWebView?
    /// 备用隐藏 webview（无 host 时的兜底，如 Mac 冒烟测试）
    private var webView: WKWebView?
    private typealias DownloadResult = Result<(Data, URLResponse), Error>

    // 工作线程和主线程共同使用唯一结束闸门；超时与结果恰好竞争时也仅有一个赢家。
    private final class Request {
        let id = UUID()
        let semaphore = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result: DownloadResult?
        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }
        func finish(_ value: DownloadResult) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = value
            lock.unlock()
            semaphore.signal()
        }
        func outcome() throws -> (Data, URLResponse) {
            lock.lock(); defer { lock.unlock() }
            return try (result ?? .failure(URLError(.timedOut))).get()
        }
    }
    // 全部 WebKit 对象与临时文件路径索引限定在主线程。
    private var active: [UUID: (Request, WKDownload)] = [:]
    private var requestIDs: [ObjectIdentifier: UUID] = [:]
    private var paths: [ObjectIdentifier: (URL, URLResponse)] = [:]
    private static let maxBytes = 128 * 1024 * 1024

    /// 浏览页创建 WKWebView 时注册，下载请求优先复用它发起（主线程调用）
    func setHostWebView(_ view: WKWebView) {
        hostWebView = view
    }

    /// 用 WebKit 网络栈拉取资源（Safari TLS 指纹，可过 WAF）。
    /// 同步阻塞：只允许在后台工作线程调用，主线程调用会死锁。
    func fetch(url: URL, byteRange: DownloadEngine.ByteRange?, isCancelled: () -> Bool = { false }) throws -> Data {
        guard !isCancelled() else { throw URLError(.cancelled) }
        let request = Request()
        DispatchQueue.main.async { self.start(url: url, byteRange: byteRange, request: request) }
        let deadline = DispatchTime.now() + 120
        while request.semaphore.wait(timeout: .now() + 0.25) == .timedOut {
            if isCancelled() || DispatchTime.now() >= deadline {
                request.finish(.failure(URLError(isCancelled() ? .cancelled : .timedOut)))
                DispatchQueue.main.async { self.cancel(request.id) }
                break
            }
        }
        let (data, response) = try request.outcome()
        let range = byteRange.map { SDByteRange(length: $0.length, offset: $0.offset) }
        return try SDURLSessionFetcher.normalizeRange(data, response: response, range: range)
    }

    private func start(url: URL, byteRange: DownloadEngine.ByteRange?, request: Request) {
        guard !request.isFinished else { return }
        let view: WKWebView
        if let host = hostWebView { view = host }
        else {
            do { view = try ensureWebView() }
            catch { request.finish(.failure(error)); return }
        }
        var urlRequest = URLRequest(url: url)
        for (field, value) in DownloadEngine.browserHeaders {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        if let range = byteRange, let offset = range.offset {
            guard range.length > 0, offset >= 0 else { request.finish(.failure(URLError(.badServerResponse))); return }
            let (end, overflow) = offset.addingReportingOverflow(range.length - 1)
            guard !overflow else {
                request.finish(.failure(URLError(.badServerResponse))); return
            }
            urlRequest.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        }
        Task { @MainActor in
            let download = await view.startDownload(using: urlRequest)
            // startDownload 可能在工作线程超时之后才返回；这时绝不登记孤儿任务。
            guard !request.isFinished else { _ = await download.cancel(); return }
            let key = ObjectIdentifier(download)
            active[request.id] = (request, download)
            requestIDs[key] = request.id
            download.delegate = self
        }
    }

    private func cancel(_ id: UUID) {
        guard let (_, download) = active.removeValue(forKey: id) else { return }
        let key = ObjectIdentifier(download)
        requestIDs.removeValue(forKey: key)
        let path = paths.removeValue(forKey: key)?.0
        download.delegate = nil
        download.cancel { _ in
            if let path { try? FileManager.default.removeItem(at: path) }
        }
        if let path {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
                try? FileManager.default.removeItem(at: path)
            }
        }
    }

    /// 备用隐藏 webview：不加入视图树也可发起下载（macOS 冒烟实测可用；iOS 真机不可用）
    private func ensureWebView() throws -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView = view
        return view
    }

    private func finish(_ key: ObjectIdentifier, _ result: DownloadResult) {
        guard let id = requestIDs.removeValue(forKey: key),
              let (request, _) = active.removeValue(forKey: id) else { return }
        request.finish(result)
    }

}

// WKDownloadDelegate 回调固定在主线程（与可变状态同一线程，无需额外同步）
extension WebKitFetcher: WKDownloadDelegate {
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename filename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let key = ObjectIdentifier(download)
        guard let id = requestIDs[key], let (request, _) = active[id],
              !request.isFinished else { completionHandler(nil); return }
        guard response.expectedContentLength <= Int64(Self.maxBytes) else {
            completionHandler(nil)
            finish(key, .failure(URLError(.dataLengthExceedsMaximum)))
            return
        }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("wkdl_\(UUID().uuidString)")
        paths[ObjectIdentifier(download)] = (path, response)
        completionHandler(path)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let (path, response) = paths.removeValue(forKey: key) else { return }
        DispatchQueue.global(qos: .utility).async {
            let result: DownloadResult
            do {
                let bytes = (try FileManager.default.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard bytes <= Int64(Self.maxBytes) else { throw URLError(.dataLengthExceedsMaximum) }
                let data = try Data(contentsOf: path)
                guard !data.isEmpty else { throw DownloadError.badStatus(-1) }
                result = .success((data, response))
            } catch { result = .failure(error) }
            try? FileManager.default.removeItem(at: path)
            DispatchQueue.main.async { self.finish(key, result) }
        }
    }

    func download(_ download: WKDownload,
                  didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        if let (path, _) = paths.removeValue(forKey: key) {
            try? FileManager.default.removeItem(at: path)
        }
        finish(key, .failure(error))
    }
}