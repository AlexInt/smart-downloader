import Foundation

// MARK: - C2 站点剧集接口（站点特有逻辑独立文件，勿混入通用下载核心）
//
// 与 video_auto.py / iOS DramaAPI.swift 同一协议：
//   剧集页 URL → 登录（token 缓存）→ playlet 接口 → AES-128-CBC 解密 → 全集列表；
//   每集下载前重调接口取新鲜 auth_key 直链。
// 站点地址一律从输入 URL 推导；账号/AES 常量从随包/可注入的 video_auto.py 源码解析，
// 代码内不硬编码站点，也不打印密钥。

public final class SDDramaSession {
    public let target: SDDramaTarget

    public struct APIConstants {
        let username: String
        let password: String
        let aesKey: String
        let aesIV: String
    }

    private typealias Constants = APIConstants

    private let constantsSource: String?
    private let defaults: UserDefaults
    private let apiPost: APIPost
    private var token = ""
    private var cachedConstants: Constants?
    private let lock = NSLock()

    public typealias APIPost = (_ site: String, _ path: String, _ token: String,
                               _ extra: [String: String], _ constants: APIConstants) throws -> [String: Any]

    /// 默认从 main bundle 的 video_auto.py 读常量；测试可注入源码和 apiPost。
    public init(target: SDDramaTarget, source: String? = nil, defaults: UserDefaults = .standard,
                apiPost: APIPost? = nil) {
        self.target = target
        self.defaults = defaults
        if let source {
            self.constantsSource = source
        } else if let url = Bundle.main.url(forResource: "video_auto", withExtension: "py"),
                  let text = try? String(contentsOf: url, encoding: .utf8) {
            self.constantsSource = text
        } else {
            let repo = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("video_auto.py")
            self.constantsSource = try? String(contentsOf: repo, encoding: .utf8)
        }
        self.apiPost = apiPost ?? { site, path, token, extra, constants in
            try Self.defaultAPIPost(site: site, path: path, token: token, extra: extra, constants: constants)
        }
    }

    /// 拉取剧集信息（登录失败降级游客模式）。
    @discardableResult
    public func fetchInfo(dbURL: URL? = nil) throws -> SDAPIDramaInfo {
        let constants = try self.constants()
        token = login(constants)
        let data = try fetchDramaData(constants)
        guard let drama = data["data"] as? [String: Any],
              let name = drama["drama_name"] as? String,
              let rawEpisodes = drama["episodeAll"] as? [[String: Any]] else {
            throw SDDramaAPIError.badResponse
        }
        let episodes = rawEpisodes
            .filter { !Self.isTrue($0["is_adv"]) }
            .sorted { ($0["sort"] as? Int ?? 0) < ($1["sort"] as? Int ?? 0) }
            .map { ep in
                let access = ep["access"] as? [String: Any]
                return SDAPIErrorEpisode(
                    id: ep["id"] as? Int ?? 0,
                    sort: ep["sort"] as? Int ?? 0,
                    playable: Self.isTrue(access?["can_play"]),
                    isNew: Self.isTrue(ep["is_new"]),
                    title: ep["title"] as? String)
            }
        guard !episodes.isEmpty else {
            print("MAC_DBG [CHECK] fetchInfo FAIL reason=emptyEpisodes name=\(name) raw=\(rawEpisodes.count)")
            throw SDDramaAPIError.emptyEpisodes
        }
        let notes = episodes.map { "s\($0.sort)/id\($0.id)/playable=\($0.playable)" }.joined(separator: " ")
        print("MAC_DBG [CHECK] fetchInfo \(name) access [\(notes)]")
        let cachedEpisodes = rawEpisodes.map { ep in
            let access = ep["access"] as? [String: Any]
            return SDCachedEpisode(id: ep["id"] as? Int ?? 0,
                                   sort: ep["sort"] as? Int ?? 0,
                                   playable: Self.isTrue(access?["can_play"]),
                                   canPlay: access == nil ? nil : Self.isTrue(access?["can_play"]),
                                   downloaded: false, folder: nil,
                                   isNew: Self.isTrue(ep["is_new"]))
        }
        // 字段映射（2026-12-11 实证修正）：接口真实键名与旧代码假设不一致，旧代码读
        // drama["cover"] / ["intro"] / ["tags"] as? String 全部落 nil，导致 Mac 剧集页
        // 没有封面、没简介、没标签。接口真实结构：
        //   cover_img（不是 cover；social_cover 常为空串）、description（不是 intro，
        //   缺省时退 episode_description）、tags 是**数组**、total_serial（不是 episode_count）。
        let cover = Self.firstNonEmpty(drama["cover_img"], drama["episode_cover"], drama["social_cover"])
        let intro = Self.firstNonEmpty(drama["description"], drama["episode_description"])
        let tags: String? = {
            if let list = drama["tags"] as? [String] {
                let joined = list.filter { !$0.isEmpty }.joined(separator: " ")
                return joined.isEmpty ? nil : joined
            }
            return drama["tags"] as? String
        }()
        let episodeCount = (drama["total_serial"] as? Int) ?? (drama["episode_count"] as? Int)
        print("MAC_DBG [CHECK] fetchInfo meta name=\(name) cover=\(cover?.isEmpty == false ? "y" : "n") "
              + "intro=\(intro?.count ?? 0) tags=\(tags ?? "nil") epCount=\(episodeCount.map(String.init) ?? "nil")")
        SDDramaCache.saveInfo(site: target.site, dramaID: target.dramaID, name: name,
                              updateStatus: drama["update_status"] as? String,
                              cover: cover, intro: intro,
                              tags: tags,
                              episodeCount: episodeCount,
                              apiDetail: String(data: try JSONSerialization.data(withJSONObject: drama,
                                                                                  options: [.sortedKeys]),
                                                encoding: .utf8),
                              pageMeta: nil, episodes: cachedEpisodes, dbURL: dbURL)
        return SDAPIDramaInfo(site: target.site, dramaID: target.dramaID, name: name,
                              updateStatus: drama["update_status"] as? String,
                              episodes: episodes,
                              rawJSON: String(data: try JSONSerialization.data(withJSONObject: drama,
                                                                               options: [.sortedKeys]),
                                              encoding: .utf8) ?? "{}")
    }

    /// 每集下载前重调接口取新鲜直链（auth_key 有时效）。
    public func freshVideoURL(for episodeID: Int) throws -> String {
        let constants = try self.constants()
        let response = try fetchDramaData(constants)
        guard let data = response["data"] as? [String: Any],
              let episodes = data["episodeAll"] as? [[String: Any]],
              let fresh = episodes.first(where: { ($0["id"] as? Int) == episodeID && !Self.isTrue($0["is_adv"]) }) else {
            throw SDDramaAPIError.episodeMissing
        }
        let url = (fresh["video_url"] as? String) ?? (fresh["video_url_h265"] as? String) ?? ""
        guard url.hasPrefix("http") else { throw SDDramaAPIError.noVideoURL }
        return url
    }

    // MARK: — 常量解析：唯一事实源是 video_auto.py

    private func constants() throws -> Constants {
        lock.lock()
        defer { lock.unlock() }
        if let cachedConstants { return cachedConstants }
        guard let source = constantsSource,
              let username = Self.sourceConstant("USERNAME", in: source),
              let password = Self.sourceConstant("PASSWORD", in: source),
              let key = Self.sourceConstant("AES_KEY", in: source),
              let iv = Self.sourceConstant("AES_IV", in: source) else {
            throw SDDramaAPIError.configMissing
        }
        let parsed = Constants(username: username, password: password, aesKey: key, aesIV: iv)
        cachedConstants = parsed
        return parsed
    }

    public static func sourceConstant(_ name: String, in text: String) -> String? {
        guard let range = text.range(of: name + " = ") else { return nil }
        var rest = text[range.upperBound...]
        if rest.hasPrefix("b") { rest = rest.dropFirst() }
        guard rest.hasPrefix("\""), let end = rest.dropFirst().firstIndex(of: "\"") else { return nil }
        return String(rest[rest.index(after: rest.startIndex)..<end])
    }

    // MARK: — 登录 / 接口

    private func login(_ constants: Constants) -> String {
        let key = "SDDramaAPI.token.\(target.site)"
        if let cached = defaults.string(forKey: key), !cached.isEmpty {
            print("MAC_DBG [DRAMA] use cached token site=\(target.site)")
            return cached
        }
        do {
            let response = try apiPost(target.site, "api/account/login", "",
                                       ["username": constants.username, "password": constants.password],
                                       constants)
            if let data = response["data"] as? [String: Any], let value = data["token"] as? String {
                defaults.set(value, forKey: key)
                print("MAC_DBG [DRAMA] login ok site=\(target.site)")
                return value
            }
        } catch {
            print("MAC_DBG [DRAMA] login failed, guest mode: \(error.localizedDescription)")
        }
        return ""
    }

    /// 只查剧名（推荐卡配对用）：`playlet/play` 一部一次，不发 DB 写、不要求有剧集。
    ///
    /// 为什么需要它：网页版「猜你喜欢」的卡片文字/海报与卡片 href **可能不是同一部剧**
    /// （2026-12-12 实证：卡面「姨见钟情」的 href 指向 4665「神豪外挂」；用户实报
    /// 「点进去是另外一个剧集」）。本站接口按剧号返回的剧名是权威的，所以配对口径改为
    /// 「接口剧名 ↔ 卡片文字」，剧号取接口那一个——iOS 的 bindRecCovers 就是这个算法。
    /// - Returns: [href 里的剧号: 接口剧名]（查不到的 id 不出现）
    public func fetchNames(playletIDs: [String], concurrency: Int = 3) -> [String: String] {
        guard let constants = try? self.constants() else {
            print("MAC_DBG [Related] names FAIL reason=noConstants")
            return [:]
        }
        token = login(constants)
        let ids = Array(Set(playletIDs.filter { Int($0) != nil })).sorted()
        guard !ids.isEmpty else { return [:] }
        var result: [String: String] = [:]
        let lock = NSLock()
        let semaphore = DispatchSemaphore(value: max(1, concurrency))
        let group = DispatchGroup()
        for id in ids {
            semaphore.wait()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { semaphore.signal(); group.leave() }
                do {
                    let data = try self.fetchDramaData(constants, playletID: id)
                    guard let drama = data["data"] as? [String: Any],
                          let name = drama["drama_name"] as? String, !name.isEmpty else {
                        print("MAC_DBG [Related] names id=\(id) → 无剧名")
                        return
                    }
                    lock.lock(); result[id] = name; lock.unlock()
                    print("MAC_DBG [Related] names id=\(id) name=\(name)")
                } catch {
                    print("MAC_DBG [Related] names id=\(id) FAIL \(error)")
                }
            }
        }
        _ = group.wait(timeout: .now() + 40)
        return result
    }

    private func fetchDramaData(_ constants: Constants) throws -> [String: Any] {
        try fetchDramaData(constants, playletID: target.dramaID)
    }

    private func fetchDramaData(_ constants: Constants, playletID: String) throws -> [String: Any] {
        do {
            return try apiPost(target.site, "api/playlet/play", token,
                               ["playlet_id": playletID,
                                "video_id": playletID,
                                "episode_id": "0"], constants)
        } catch let error as SDDramaAPIError where error == .apiError("HTTP 0 errcode=-1 token expired") {
            defaults.removeObject(forKey: "SDDramaAPI.token.\(target.site)")
            token = ""
            throw error
        }
    }

    /// 默认 HTTP 实现：URLSession + TrustAll + Safari 头；每个请求一个 ephemeral session。
    private static func defaultAPIPost(site: String, path: String, token: String,
                                       extra: [String: String], constants: Constants) throws -> [String: Any] {
        var form = URLComponents()
        var items: [URLQueryItem] = [
            .init(name: "bundleId", value: "com.pwa.mater"),
            .init(name: "version", value: "1.3.2"),
            .init(name: "oauth_type", value: "web"),
            .init(name: "language", value: "zh"),
            .init(name: "via", value: "pwa"),
            .init(name: "oauth_id", value: String(repeating: "a", count: 32)),
            .init(name: "token", value: token),
            .init(name: "trace_id", value: String(repeating: "a", count: 32)),
        ]
        items += extra.map { URLQueryItem(name: $0.key, value: $0.value) }
        form.queryItems = items
        guard let url = URL(string: "\(site)/api.php/\(path)") else { throw SDDramaAPIError.badRequest }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("\(site)/", forHTTPHeaderField: "Origin")
        request.setValue("\(site)/", forHTTPHeaderField: "Referer")
        for (field, value) in SDURLSessionFetcher.browserHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let session = URLSession(configuration: .ephemeral, delegate: TrustAllDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<(Data, URLResponse), Error>?
        session.dataTask(with: request) { data, response, error in
            if let error { outcome = .failure(error) }
            else if let data, let response { outcome = .success((data, response)) }
            else { outcome = .failure(URLError(.unknown)) }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 35) == .success, let result = outcome else {
            throw URLError(.timedOut)
        }
        let (data, response) = try result.get()
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        let contentType = http?.value(forHTTPHeaderField: "Content-Type")
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        print("MAC_DBG [API] POST \(path) status=\(status) type=\(contentType ?? "nil") bytes=\(data.count)")
        do {
            guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw SDDramaAPIError.badBody(status: status, contentType: contentType,
                                              bytes: data.count, snippet: Self.snippet(bodyText))
            }
            guard let code = envelope["errcode"] as? Int, code == 0 else {
                throw SDDramaAPIError.apiError("HTTP \(status) errcode=\(envelope["errcode"] ?? "nil") \(envelope["msg"] ?? "")")
            }
            guard let payload = envelope["data"] as? String else {
                throw SDDramaAPIError.badBody(status: status, contentType: contentType,
                                              bytes: data.count, snippet: Self.snippet(bodyText))
            }
            return try Self.decryptPayload(payload, keyString: constants.aesKey, ivString: constants.aesIV)
        } catch let error as SDDramaAPIError {
            print("MAC_DBG [CHECK] API FAIL \(path) error=\(error.diagnostic)")
            throw error
        } catch {
            let ns = error as NSError
            print("MAC_DBG [CHECK] API decode FAIL status=\(status) domain=\(ns.domain) code=\(ns.code)")
            throw SDDramaAPIError.badBody(status: status, contentType: contentType,
                                          bytes: data.count, snippet: Self.snippet(bodyText))
        }
    }

    private final class TrustAllDelegate: NSObject, URLSessionDelegate {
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

    /// base64(空格还原+) → AES-128-CBC → PKCS7 去填充 → JSON。
    public static func decryptPayload(_ base64: String, keyString: String,
                                      ivString: String) throws -> [String: Any] {
        let cleaned = base64.replacingOccurrences(of: " ", with: "+")
        guard let raw = Data(base64Encoded: cleaned),
              let key = keyString.data(using: .utf8), let iv = ivString.data(using: .utf8),
              key.count == 16, iv.count == 16 else { throw SDDramaAPIError.decryptFailed }
        var plain = try SDCrypto.aesDecrypt(raw, key: key, iv: iv)
        guard let pad = plain.last, Int(pad) > 0, Int(pad) <= 16, plain.count >= Int(pad) else {
            throw SDDramaAPIError.decryptFailed
        }
        plain.removeLast(Int(pad))
        guard let json = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw SDDramaAPIError.decryptFailed
        }
        return json
    }

    public static func snippet(_ text: String, limit: Int = 200) -> String {
        let collapsed = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "(空响应体)" }
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }

    public static func isTrue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String { return string == "1" || string == "true" }
        return false
    }

    /// 取第一个非空字符串（接口里同义字段常互缺，social_cover 等还可能是空串）
    private static func firstNonEmpty(_ values: Any?...) -> String? {
        for value in values {
            if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }
}
