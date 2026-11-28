import Foundation

// MARK: - 视频资源站剧集接口（站点特有逻辑独立文件，勿混入 Downloader 通用核心）
//
// 与 CLI(video_auto.py) / 冒烟(videocli.swift) 同一套协议：
//   剧集页 URL (https://<站点>/drama/{video|detail}/<剧ID>[/ep-N]/)
//   -> 登录 -> playlet 接口 -> AES-128-CBC 解密响应 -> 剧名 + 全集列表
//   每集下载前重新调接口取新鲜 auth_key 直链（与 CLI 行为一致）。
// 站点地址一律从输入 URL 推导；账号/AES 常量不硬编码、不打印，
// 运行时从随包携带的 video_auto.py 解析（与 videocli 读仓库根文件同一思路）。

/// 一次选集下载的会话：登录一次，之后每集下载前重调接口保证 auth_key 新鲜
/// 主线程约定：本类只在主线程调用，completion 统一回主线程（UserDefaults 读写同线程）
final class DramaSession {
    let target: DramaTarget
    private var token = ""
    private var cachedConstants: Constants?

    init(target: DramaTarget) {
        self.target = target
    }

    private struct Constants {
        let username: String
        let password: String
        let aesKey: String
        let aesIV: String
    }

    // MARK: 拉取剧集信息 / 新鲜直链

    func fetchInfo(completion: @escaping (Result<DramaInfo, Error>) -> Void) {
        do {
            let constants = try self.constants()
            login(constants) { token in
                self.token = token
                self.fetchDramaData(constants) { result in
                    completion(result.flatMap { data in
                        if ProcessInfo.processInfo.arguments.contains("dumpDramaMeta") {
                            Self.dumpMeta(data, target: self.target)
                        }
                        guard let name = data["drama_name"] as? String,
                              let episodeAll = data["episodeAll"] as? [[String: Any]] else {
                            return .failure(DramaError.badResponse)
                        }
                        var accessNotes: [String] = []
                        let episodes = episodeAll
                            .filter { !Self.isTrue($0["is_adv"]) }
                            .sorted { ($0["sort"] as? Int ?? 0) < ($1["sort"] as? Int ?? 0) }
                            .map { ep -> ApiDramaEpisode in
                                let access = ep["access"] as? [String: Any]
                                let canPlay = Self.isTrue(access?["can_play"])
                                // [CHECK] 下载接口每集权限原值：can_play=false 时看 state 定性
                                //（站点锁定/试看用尽 vs access 字段缺失解析问题）
                                accessNotes.append("s\(ep["sort"] as? Int ?? 0)/id\(ep["id"] as? Int ?? 0)=\(access?["state"] as? String ?? "nil"),can_play=\(canPlay)")
                                return ApiDramaEpisode(id: ep["id"] as? Int ?? 0,
                                                    sort: ep["sort"] as? Int ?? 0,
                                                    playable: canPlay)
                            }
                        print("PLAYER_DBG [CHECK] fetchInfo \(name) access [\(accessNotes.joined(separator: " "))]")
                        // 空集列表按失败处理：调用方（批量更新检查 / SWR 对账）会保留本地数据，
                        // 绝不能拿它去覆盖 latest_sort 或删掉 drama_episodes 里的已下载集
                        guard !episodes.isEmpty else {
                            print("PLAYER_DBG [CHECK] fetchInfo FAIL reason=emptyEpisodes name=\(name) raw=\(episodeAll.count)")
                            return .failure(DramaError.emptyEpisodes)
                        }
                        return .success(DramaInfo(name: name, updateStatus: data["update_status"] as? String, episodes: episodes))
                    })
                }
            }
        } catch {
            completion(.failure(error))
        }
    }

    /// 每集下载前重调接口取新鲜直链（auth_key 有时效）
    func freshVideoURL(for episode: ApiDramaEpisode, completion: @escaping (Result<String, Error>) -> Void) {
        do {
            let constants = try self.constants()
            fetchDramaData(constants) { result in
                completion(result.flatMap { data in
                    guard let episodeAll = data["episodeAll"] as? [[String: Any]],
                          let fresh = episodeAll.first(where: { ($0["id"] as? Int) == episode.id && !Self.isTrue($0["is_adv"]) }) else {
                        return .failure(DramaError.episodeMissing)
                    }
                    let url = (fresh["video_url"] as? String) ?? (fresh["video_url_h265"] as? String) ?? ""
                    guard url.hasPrefix("http") else { return .failure(DramaError.noVideoURL) }
                    return .success(url)
                })
            }
        } catch {
            completion(.failure(error))
        }
    }

    /// 调查用：启动参数 dumpDramaMeta 时——①完整字段结构写系统日志（idevicesyslog 可采）
    /// ②完整原始 JSON 落盘 Documents/DramaMeta/raw_<剧ID>.json（Finder 文件共享可拷出）
    static func dumpMeta(_ data: [String: Any], target: DramaTarget) {
        NSLog("DRAMAMETA ===== BEGIN =====")
        for key in data.keys.sorted() {
            let v = data[key]!
            if let s = v as? String {
                NSLog("DRAMAMETA \(key) = \(s.prefix(300))")
            } else if let n = v as? NSNumber {
                NSLog("DRAMAMETA \(key) = \(n)")
            } else if let d = v as? [String: Any] {
                NSLog("DRAMAMETA \(key) dict keys=\(d.keys.sorted())")
            } else if let arr = v as? [[String: Any]] {
                NSLog("DRAMAMETA \(key) list len=\(arr.count)")
                if let first = arr.first {
                    for k in first.keys.sorted() {
                        NSLog("DRAMAMETA \(key)[0].\(k) = \(String(describing: first[k]).prefix(220))")
                    }
                }
            } else {
                NSLog("DRAMAMETA \(key) = \(type(of: v))")
            }
        }
        NSLog("DRAMAMETA ===== END =====")

        // 完整原始 JSON 落盘（Finder 文件共享可拷出）
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DramaMeta", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("raw_\(target.dramaID).json")
        if let json = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) {
            try? json.write(to: url)
            NSLog("DRAMAMETA raw 已写入 \(url.lastPathComponent)（\(json.count) 字节）")
        }
    }

    // MARK: 常量解析（随包 video_auto.py，单一事实源在仓库根）

    private func constants() throws -> Constants {
        if let cachedConstants { return cachedConstants }
        guard let url = Bundle.main.url(forResource: "video_auto", withExtension: "py"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let username = Self.sourceConstant("USERNAME", in: source),
              let password = Self.sourceConstant("PASSWORD", in: source),
              let keyString = Self.sourceConstant("AES_KEY", in: source),
              let ivString = Self.sourceConstant("AES_IV", in: source) else {
            throw DramaError.configMissing
        }
        let parsed = Constants(username: username, password: password, aesKey: keyString, aesIV: ivString)
        cachedConstants = parsed
        return parsed
    }

    static func sourceConstant(_ name: String, in text: String) -> String? {
        guard let keyRange = text.range(of: name + " = ") else { return nil }
        var rest = text[keyRange.upperBound...]
        if rest.hasPrefix("b") { rest = rest.dropFirst() }  // Python 字节串 b"..."
        guard rest.hasPrefix("\"") else { return nil }
        rest = rest.dropFirst()
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[rest.startIndex..<end])
    }

    // MARK: 协议实现（与 videocli.swift 同逻辑）

    /// 登录失败/响应无 token 一律回 ""（游客模式）
    private func login(_ constants: Constants, completion: @escaping (String) -> Void) {
        // token 30 天有效：按站点缓存，避免每次开面板都打登录接口（站点 WAF 对高频登录敏感）
        let tokenKey = "DramaAPI.token.\(target.site)"
        if let cached = UserDefaults.standard.string(forKey: tokenKey), !cached.isEmpty {
            print("DRAMA: 使用缓存 token")
            completion(cached)
            return
        }
        apiPost(path: "api/account/login", token: "",
                extra: ["username": constants.username, "password": constants.password],
                constants: constants) { result in
            switch result {
            case .success(let response):
                if let data = response["data"] as? [String: Any], let t = data["token"] as? String {
                    UserDefaults.standard.set(t, forKey: tokenKey)
                    print("DRAMA: 登录成功")
                    completion(t)
                } else {
                    print("DRAMA: 游客模式（响应无 token）")
                    completion("")
                }
            case .failure:
                completion("")
            }
        }
    }

    private func fetchDramaData(_ constants: Constants, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        apiPost(path: "api/playlet/play", token: token,
                extra: ["playlet_id": target.dramaID,
                        "video_id": target.dramaID,
                        "episode_id": "0"],
                constants: constants) { result in
            completion(result.flatMap { decrypted in
                guard let data = decrypted["data"] as? [String: Any] else { return .failure(DramaError.badResponse) }
                return .success(data)
            })
        }
    }

    private func apiPost(path: String, token: String, extra: [String: String],
                         constants: Constants, completion: @escaping (Result<[String: Any], Error>) -> Void) {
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

        guard let apiURL = URL(string: "\(target.site)/api.php/\(path)") else {
            completion(.failure(DramaError.badRequest))
            return
        }
        var request = URLRequest(url: apiURL)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("\(target.site)/", forHTTPHeaderField: "Origin")
        request.setValue("\(target.site)/", forHTTPHeaderField: "Referer")
        for (field, value) in DownloadEngine.browserHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let session = URLSession(configuration: .ephemeral,
                                 delegate: DownloadEngine.TrustAllSessionDelegate(),
                                 delegateQueue: nil)
        session.dataTask(with: request) { data, response, error in
            // 每个请求一个 ephemeral session：用完必须显式 invalidate，
            // 否则按 Apple 文档 session 会持有 delegate 直到 App 退出（批量检查下会持续累积）。
            // finishTasksAndInvalidate 让当前 task 正常收尾后再失效，不影响本次回调。
            session.finishTasksAndInvalidate()
            // 网络层的原始事实先落日志：状态码 / 类型 / 长度 / 传输错误。
            // 「未能读取数据，因为它的格式不正确」这类系统文案只有配上这些才有排障价值
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? -1
            let contentType = http?.value(forHTTPHeaderField: "Content-Type")
            let bytes = data?.count ?? 0
            print("PLAYER_DBG [API] POST \(path) status=\(status) "
                  + "type=\(contentType ?? "nil") bytes=\(bytes) "
                  + "error=\(error?.localizedDescription ?? "nil")")
            // 回主线程再碰 UserDefaults / 回调调用方
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(error))
                    return
                }
                guard let data else {
                    completion(.failure(DramaError.badBody(
                        status: status, contentType: contentType, bytes: 0, snippet: "空响应体")))
                    return
                }
                let bodyText = String(data: data, encoding: .utf8) ?? ""
                do {
                    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        // 合法 JSON 但不是对象（数组 / 字符串 / 数字），同样按「不是接口数据」报
                        throw DramaError.badBody(status: status, contentType: contentType,
                                                 bytes: bytes, snippet: Self.snippet(bodyText))
                    }
                    guard (envelope["errcode"] as? Int) == 0 else {
                        // 接口错误（含 token 失效）：清缓存，下次开面板重新登录
                        UserDefaults.standard.removeObject(forKey: "DramaAPI.token.\(self.target.site)")
                        print("PLAYER_DBG [CHECK] API errcode=\(envelope["errcode"] ?? "nil") "
                              + "msg=\(envelope["msg"] ?? "nil") status=\(status) "
                              + "body=<\(Self.snippet(bodyText, limit: 400))>")
                        throw DramaError.apiError("HTTP \(status) errcode=\(envelope["errcode"] ?? "nil") "
                                                  + "\(envelope["msg"] ?? "")")
                    }
                    guard let payload = envelope["data"] as? String else {
                        throw DramaError.badBody(status: status, contentType: contentType,
                                                 bytes: bytes, snippet: Self.snippet(bodyText))
                    }
                    completion(.success(try Self.decryptPayload(payload, keyString: constants.aesKey, ivString: constants.aesIV)))
                } catch let error as DramaError {
                    print("PLAYER_DBG [CHECK] API FAIL \(path) error=\(error.diagnostic)")
                    completion(.failure(error))
                } catch {
                    // JSONSerialization 抛的就是 NSDebugDescription「格式不正确」：
                    // 把状态码 + 响应片段换成可读的 badBody，别让用户只看到系统文案
                    let ns = error as NSError
                    print("PLAYER_DBG [CHECK] API decode FAIL status=\(status) "
                          + "type=\(contentType ?? "nil") domain=\(ns.domain) code=\(ns.code) "
                          + "debug=\(ns.userInfo[NSDebugDescriptionErrorKey] ?? "-")")
                    print("PLAYER_DBG [CHECK] API decode body=<\(Self.snippet(bodyText, limit: 400))>")
                    completion(.failure(DramaError.badBody(
                        status: status, contentType: contentType, bytes: bytes,
                        snippet: Self.snippet(bodyText))))
                }
            }
        }.resume()
    }

    /// 响应体片段：空白压成单空格、超长截断。错误态与日志都要能一眼看出
    /// 站点到底返回了什么（WAF 拦截页通常是 HTML，网关错误页通常是一段 JSON/纯文本）
    static func snippet(_ text: String, limit: Int = 200) -> String {
        let collapsed = text
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "(空响应体)" }
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }

    /// base64(空格还原+) -> AES-128-CBC -> PKCS7 去填充 -> JSON（与 video_auto.py 同逻辑）
    static func decryptPayload(_ base64: String, keyString: String, ivString: String) throws -> [String: Any] {
        let cleaned = base64.replacingOccurrences(of: " ", with: "+")
        guard let raw = Data(base64Encoded: cleaned),
              let key = keyString.data(using: .utf8),
              let iv = ivString.data(using: .utf8),
              key.count == 16, iv.count == 16 else { throw DramaError.decryptFailed }
        var plain = try DownloadEngine.aesDecrypt(raw, key: key, iv: iv)
        guard let pad = plain.last, Int(pad) > 0, Int(pad) <= 16, plain.count >= Int(pad) else {
            throw DramaError.decryptFailed
        }
        plain.removeLast(Int(pad))
        guard let json = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw DramaError.decryptFailed
        }
        return json
    }

    /// 捕获模式解密：web 端 detail 响应可能与 App 接口同协议——加密信封
    /// （errcode=0 + data base64）。复用随包常量与 decryptPayload；非信封返回 nil。
    static func decryptCapturedBody(_ body: String) -> [String: Any]? {
        guard let envelope = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              (envelope["errcode"] as? Int) == 0,
              let payload = envelope["data"] as? String,
              let url = Bundle.main.url(forResource: "video_auto", withExtension: "py"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let keyString = sourceConstant("AES_KEY", in: source),
              let ivString = sourceConstant("AES_IV", in: source) else { return nil }
        return try? decryptPayload(payload, keyString: keyString, ivString: ivString)
    }

    static func isTrue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let int = value as? Int { return int != 0 }
        if let string = value as? String { return string == "1" || string == "true" }
        return false
    }
}

// MARK: - 多集下载调度
//
// 选集下载的队列：每集下载前重调接口取新鲜直链；同时最多 2 个集任务在跑
// （每个任务内部仍 6 并发切片），其余排队「等待中」。用户删掉的等待任务自动跳过。

/// 主线程约定：调度状态只在主线程访问（GCD 版，无线程标注）
final class SeriesDownloadCoordinator {
    /// 全 App 同时下载的**集数**上限（不是每个入口各算一份）。
    /// 以前是「每个 coordinator 2 集」，剧集页 + 播放页各开一个就变成 4 集，
    /// 再来第三个入口能到 6 集 —— 实际并发不可预期。现在统一按全局预算分配：
    /// 单部剧最多 4 集并行，多个入口共用这 4 个名额（每集内部仍是 6 切片并发）。
    static let maxConcurrentEpisodes = 4
    /// 全局在跑集数（只在主线程读写；跨 coordinator 共用）
    private static var runningTotal = 0
    /// 保活：进行中的调度器（全部集结束/被删光后自动移除）
    private static var active: [SeriesDownloadCoordinator] = []

    private struct Plan {
        let episode: ApiDramaEpisode
        let taskID: UUID
    }

    private let session: DramaSession
    private let manager: DownloadManager
    private var pending: [Plan] = []
    private var running = 0

    private init(session: DramaSession, manager: DownloadManager) {
        self.session = session
        self.manager = manager
    }

    /// 选集下载入口：登记全部集任务（等待中）后开始调度；集按 sort 升序排队。
    /// 已在队列中的集直接剔除，连点「下载所选」也不会重复建任务 / 重复起调度器。
    static func start(target: DramaTarget, seriesName: String,
                      episodes: [ApiDramaEpisode], manager: DownloadManager, session: DramaSession) {
        let queued = manager.queuedEpisodeSorts(forSeries: seriesName)
        var seen = Set<Int>()
        let fresh = episodes
            .filter { !queued.contains($0.sort) && seen.insert($0.sort).inserted }
            .sorted { $0.sort < $1.sort }
        guard !fresh.isEmpty else { return }

        let coordinator = SeriesDownloadCoordinator(session: session, manager: manager)
        for ep in fresh.reversed() {  // tasks 头插，反序插入使「正在下载」列表保持升序
            let task = manager.registerEpisode(title: String(format: "第%02d集", ep.sort),
                                               seriesName: seriesName,
                                               sort: ep.sort)
            coordinator.pending.append(Plan(episode: ep, taskID: task.id))
        }
        active.append(coordinator)
        coordinator.pump()
    }

    private func pump() {
        while Self.runningTotal < Self.maxConcurrentEpisodes, !pending.isEmpty {
            let plan = pending.removeFirst()
            guard let task = manager.task(withID: plan.taskID), task.state == .waiting else {
                continue  // 用户已删掉该等待任务，直接跳过
            }
            running += 1
            Self.runningTotal += 1
            print("PLAYER_DBG [Download] globalStart sort=\(plan.episode.sort) global=\(Self.runningTotal)/\(Self.maxConcurrentEpisodes) local=\(running)")
            let manager = self.manager
            session.freshVideoURL(for: plan.episode) { [weak self] result in
                switch result {
                case .success(let url):
                    guard manager.containsTask(id: plan.taskID) else {
                        self?.finishOne()  // 取到直链前任务被删
                        return
                    }
                    task.url = url
                    manager.run(task) {
                        // 下载完成：该集"已下载 + 落盘目录名"记入缓存
                        if task.state == .done, let self,
                           let folder = task.outputURL?.deletingLastPathComponent().lastPathComponent {
                            DramaCache.markDownloaded(site: self.session.target.site,
                                                      dramaID: self.session.target.dramaID,
                                                      episodeID: plan.episode.id,
                                                      folder: folder)
                        }
                        self?.finishOne()
                    }
                case .failure(let error):
                    task.state = .failed("获取第\(plan.episode.sort)集地址失败: \(error.localizedDescription)")
                    if let drama = error as? DramaError {
                        print("PLAYER_DBG [CHECK] episode \(plan.episode.sort) url FAIL\n\(drama.diagnostic)")
                    } else {
                        print("PLAYER_DBG [CHECK] episode \(plan.episode.sort) url FAIL error=\(error.localizedDescription)")
                    }
                    self?.finishOne()
                }
            }
        }
        if pending.isEmpty, running == 0 {
            Self.active.removeAll { $0 === self }
        }
    }

    private func finishOne() {
        running -= 1
        Self.runningTotal = max(0, Self.runningTotal - 1)
        print("PLAYER_DBG [Download] globalSlotFree global=\(Self.runningTotal)/\(Self.maxConcurrentEpisodes) local=\(running)")
        // 空出来的名额让其它入口的排队集补上（全局预算，先完成的不独占）
        let others = Self.active.filter { $0 !== self }
        for other in others { other.pump() }
        if pending.isEmpty, running == 0 {
            Self.active.removeAll { $0 === self }
        } else {
            pump()
        }
    }
}
