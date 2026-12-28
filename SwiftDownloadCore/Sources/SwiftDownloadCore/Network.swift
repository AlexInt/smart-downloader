import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - 网络抽象：平台相关兜底由宿主注入，核心只认这个协议

/// 同步拉取数据（只允许在后台工作线程调用）。`byteRange` 为 nil 表示整段。
public protocol SDFetching: Sendable {
    func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data
}

/// 默认 URLSession 实现：TrustAll + Safari 头 + Range 截取 + IP 直连降级。
/// WebKit 兜底由宿主通过 `fallback` 注入（iOS = WKDownload，Mac 可留 nil）。
public final class SDURLSessionFetcher: SDFetching, @unchecked Sendable {
    public var fallback: (any SDFetching)?
    public var isCancelled: (@Sendable () -> Bool)?

    public static let browserHeaders: [(String, String)] = [
        ("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/26.0 Safari/605.1.15"),
        ("Accept", "*/*"),
        ("Accept-Language", "zh-CN,zh;q=0.9"),
    ]

    private let session: URLSession
    private let lock = NSLock()
    private var ipDirectHosts: Set<String> = []
    private var dnsCache: [String: [String]] = [:]

    public init(configuration config: URLSessionConfiguration = .default) {
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config, delegate: TrustAllDelegate(), delegateQueue: nil)
    }

    final class TrustAllDelegate: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    private func isConnectionLevelError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .secureConnectionFailed, .networkConnectionLost, .timedOut,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private func httpData(for request: URLRequest, cancelled: () -> Bool) throws -> (Data, URLResponse) {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<(Data, URLResponse), Error>?
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                outcome = .failure(error)
            } else if let data, let response {
                do {
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw SDDownloadError.badStatus(http.statusCode)
                    }
                    outcome = .success((data, response))
                } catch { outcome = .failure(error) }
            } else {
                outcome = .failure(SDDownloadError.network("空响应"))
            }
            semaphore.signal()
        }
        task.resume()
        let deadline = Date().addingTimeInterval(35)
        while semaphore.wait(timeout: .now() + 0.1) != .success {
            if cancelled() { task.cancel(); throw SDDownloadError.cancelled }
            if Date() >= deadline { task.cancel(); throw URLError(.timedOut) }
        }
        if cancelled() { throw SDDownloadError.cancelled }
        guard let result = outcome else { throw SDDownloadError.network("空响应") }
        return try result.get()
    }

    private func makeRequest(_ url: URL, byteRange: SDByteRange?) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        for (field, value) in Self.browserHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let range = byteRange {
            let offset = range.offset ?? 0
            let (end, overflow) = offset.addingReportingOverflow(range.length)
            guard offset >= 0, range.length > 0, !overflow else { throw SDDownloadError.notMediaPlaylist }
            request.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
        }
        return request
    }

    /// 206 需要请求区间一致；忽略 Range 的 200 必须从绝对偏移截取。
    public static func normalizeRange(_ payload: Data, response: URLResponse, range: SDByteRange?) throws -> Data {
        guard let range else { return payload }
        let offset = range.offset ?? 0
        let (end, overflow) = offset.addingReportingOverflow(range.length)
        guard offset >= 0, range.length > 0, !overflow else { throw SDDownloadError.notMediaPlaylist }
        if let http = response as? HTTPURLResponse, http.statusCode == 206 {
            let expected = "bytes \(offset)-\(end - 1)/"
            guard http.value(forHTTPHeaderField: "Content-Range")?.lowercased().hasPrefix(expected) == true,
                  payload.count == range.length else { throw SDDownloadError.network("服务器返回了错误的切片范围") }
            return payload
        }
        guard payload.count >= end else { throw SDDownloadError.shortSegment(expected: end, got: payload.count) }
        return Data(payload.dropFirst(offset).prefix(range.length))
    }

    public func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
        try fetchData(url, byteRange: byteRange, retries: retries, cancelled: { self.isCancelled?() == true })
    }

    public func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int, cancelled taskCancelled: () -> Bool) throws -> Data {
        func cancelled() -> Bool { taskCancelled() || isCancelled?() == true }
        if cancelled() { throw SDDownloadError.cancelled }
        if let host = url.host, hostIsIPDirect(host),
           let data = try? fetchIPDirect(url, byteRange: byteRange, host: host, cancelled: cancelled) {
            return data
        }
        var lastError: Error = SDDownloadError.network("未知")
        for attempt in 0...retries {
            if cancelled() { throw SDDownloadError.cancelled }
            do {
                let request = try makeRequest(url, byteRange: byteRange)
                let (payload, response) = try httpData(for: request, cancelled: cancelled)
                return try Self.normalizeRange(payload, response: response, range: byteRange)
            } catch {
                lastError = error
                if cancelled() { throw SDDownloadError.cancelled }
                if isConnectionLevelError(error) {
                    if let host = url.host,
                       let data = try? fetchIPDirect(url, byteRange: byteRange, host: host, cancelled: cancelled) {
                        lock.lock(); ipDirectHosts.insert(host); lock.unlock()
                        return data
                    }
                    if let fallback, let data = try? fallback.fetchData(url, byteRange: byteRange, retries: 0) {
                        return data
                    }
                }
                if cancelled() { throw SDDownloadError.cancelled }
                if attempt == retries { throw lastError }
                let delay = min(20.0, pow(2.0, Double(attempt + 1)))
                let deadline = Date().addingTimeInterval(delay)
                while Date() < deadline {
                    if cancelled() { throw SDDownloadError.cancelled }
                    Thread.sleep(forTimeInterval: max(0, min(0.25, deadline.timeIntervalSinceNow)))
                }
            }
        }
        throw lastError
    }

    // MARK: IP 直连（域名解析成 IP，无 SNI，Host 头回填）

    private func hostIsIPDirect(_ host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ipDirectHosts.contains(host)
    }

    private func isLiteralIP(_ host: String) -> Bool {
        var v4 = in_addr(); var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    private func resolveHost(_ host: String) -> [String] {
        lock.lock()
        let cached = dnsCache[host]
        lock.unlock()
        if let cached, !cached.isEmpty { return cached }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var all: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            defer { cursor = node.pointee.ai_next }
            guard let sa = node.pointee.ai_addr else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if sa.pointee.sa_family == sa_family_t(AF_INET) {
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                if inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                    let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    all.append(String(decoding: bytes, as: UTF8.self))
                }
            } else if sa.pointee.sa_family == sa_family_t(AF_INET6) {
                var addr = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                if inet_ntop(AF_INET6, &addr.sin6_addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                    let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    all.append(String(decoding: bytes, as: UTF8.self))
                }
            }
        }
        let ipv4 = all.filter { !$0.contains(":") }
        let ips = ipv4.isEmpty ? all : ipv4
        if !ips.isEmpty {
            lock.lock(); dnsCache[host] = ips; lock.unlock()
        }
        return ips
    }

    private func fetchIPDirect(_ url: URL, byteRange: SDByteRange?, host: String, cancelled: () -> Bool) throws -> Data {
        guard !isLiteralIP(host) else { throw SDDownloadError.badStatus(-3) }
        let ips = resolveHost(host)
        guard !ips.isEmpty else { throw SDDownloadError.badStatus(-3) }
        var lastError: Error = SDDownloadError.badStatus(-3)
        for ip in ips.prefix(3) {
            if cancelled() { throw SDDownloadError.cancelled }
            guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            comps.host = ip.contains(":") ? "[\(ip)]" : ip
            guard let ipURL = comps.url else { continue }
            do {
                var request = try makeRequest(ipURL, byteRange: byteRange)
                request.setValue(host, forHTTPHeaderField: "Host")
                let (payload, response) = try httpData(for: request, cancelled: cancelled)
                return try Self.normalizeRange(payload, response: response, range: byteRange)
            } catch { lastError = error; continue }
        }
        throw lastError
    }
}
