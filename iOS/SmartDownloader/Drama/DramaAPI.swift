import Foundation
import SwiftDownloadCore

// MARK: - 视频资源站剧集接口（iOS 侧适配器）
//
// 协议、登录、AES-128-CBC 解密、token 缓存、错误诊断全部在共享包
// `SwiftDownloadCore.SDDramaSession`（与 Mac 共用一份）。这里只剩三件事：
//   1. 线程：核心接口是**同步阻塞**的（内部信号量等网络），必须挪到后台队列，
//      完成后回主线程——主线程直接调会卡死界面；
//   2. 模型：核心的 `SDAPIErrorEpisode` / `SDDramaAPIError` → iOS 的
//      `ApiDramaEpisode` / `DramaError`；
//   3. iOS 独有的调试钩子：`dumpDramaMeta` 整包落盘、网页抓包解密。
//
// 站点地址仍从输入 URL 推导；账号/AES 常量由核心从随包 video_auto.py 解析。

/// 一次选集下载的会话：登录一次，之后每集下载前重调接口保证 auth_key 新鲜。
/// 主线程约定：对外接口可在主线程调用，completion 一律回主线程。
final class DramaSession {
    let target: DramaTarget

    /// 核心会话：token 缓存沿用 iOS 历史键前缀，升级后不需要重新登录。
    private let core: SDDramaSession
    /// 核心接口同步阻塞，统一放后台；并发调用由核心的「局部 token」实现保证安全。
    private static let queue = DispatchQueue(label: "com.firefish.drama-api",
                                             qos: .userInitiated,
                                             attributes: .concurrent)

    init(target: DramaTarget) {
        self.target = target
        self.core = SDDramaSession(
            target: SDDramaTarget(site: target.site, dramaID: target.dramaID, episodeNumber: 1),
            logPrefix: "PLAYER_DBG",
            tokenKeyPrefix: "DramaAPI.token.")
    }

    // MARK: 拉取剧集信息 / 新鲜直链

    func fetchInfo(completion: @escaping (Result<DramaInfo, Error>) -> Void) {
        Self.queue.async {
            do {
                // iOS 的剧集页自己合并落库（要保留已下载标记与 DOM 收割的标签），核心只拉不写。
                let info = try self.core.fetchInfo(persist: false)
                if ProcessInfo.processInfo.arguments.contains("dumpDramaMeta"),
                   let data = try? JSONSerialization.jsonObject(with: Data(info.rawJSON.utf8)) as? [String: Any] {
                    Self.dumpMeta(data, target: self.target)
                }
                let episodes = info.episodes.map {
                    ApiDramaEpisode(id: $0.id, sort: $0.sort, playable: $0.playable)
                }
                let mapped = DramaInfo(name: info.name, updateStatus: info.updateStatus, episodes: episodes)
                DispatchQueue.main.async { completion(.success(mapped)) }
            } catch {
                let mapped = Self.map(error)
                DispatchQueue.main.async { completion(.failure(mapped)) }
            }
        }
    }

    /// 每集下载前重调接口取新鲜直链（auth_key 有时效）
    func freshVideoURL(for episode: ApiDramaEpisode, completion: @escaping (Result<String, Error>) -> Void) {
        Self.queue.async {
            do {
                let url = try self.core.freshVideoURL(for: episode.id)
                DispatchQueue.main.async { completion(.success(url)) }
            } catch {
                let mapped = Self.map(error)
                DispatchQueue.main.async { completion(.failure(mapped)) }
            }
        }
    }

    // MARK: 核心错误 → iOS 错误

    private static func map(_ error: Error) -> Error {
        guard let api = error as? SDDramaAPIError else { return error }
        switch api {
        case .configMissing: return DramaError.configMissing
        case .badRequest: return DramaError.badRequest
        case .badResponse: return DramaError.badResponse
        case .emptyEpisodes: return DramaError.emptyEpisodes
        case .apiError(let text): return DramaError.apiError(text)
        case .episodeMissing: return DramaError.episodeMissing
        case .noVideoURL: return DramaError.noVideoURL
        case .decryptFailed: return DramaError.decryptFailed
        case .badBody(let status, let contentType, let bytes, let snippet):
            return DramaError.badBody(status: status, contentType: contentType,
                                      bytes: bytes, snippet: snippet)
        @unknown default:
            return error
        }
    }

    // MARK: iOS 调试钩子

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

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DramaMeta", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("raw_\(target.dramaID).json")
        if let json = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) {
            try? json.write(to: url)
            NSLog("DRAMAMETA raw 已写入 \(url.lastPathComponent)（\(json.count) 字节）")
        }
    }

    /// 捕获模式解密：web 端 detail 响应可能与 App 接口同协议——加密信封
    /// （errcode=0 + data base64）。复用随包常量与核心解密；非信封返回 nil。
    static func decryptCapturedBody(_ body: String) -> [String: Any]? {
        guard let envelope = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              (envelope["errcode"] as? Int) == 0,
              let payload = envelope["data"] as? String,
              let url = Bundle.main.url(forResource: "video_auto", withExtension: "py"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let keyString = SDDramaSession.sourceConstant("AES_KEY", in: source),
              let ivString = SDDramaSession.sourceConstant("AES_IV", in: source) else { return nil }
        return try? SDDramaSession.decryptPayload(payload, keyString: keyString, ivString: ivString)
    }

    // MARK: 兼容保留的纯函数（实现已归核心）

    static func sourceConstant(_ name: String, in text: String) -> String? {
        SDDramaSession.sourceConstant(name, in: text)
    }

    static func snippet(_ text: String, limit: Int = 200) -> String {
        SDDramaSession.snippet(text, limit: limit)
    }

    static func isTrue(_ value: Any?) -> Bool {
        SDDramaSession.isTrue(value)
    }

    static func decryptPayload(_ base64: String, keyString: String,
                               ivString: String) throws -> [String: Any] {
        try SDDramaSession.decryptPayload(base64, keyString: keyString, ivString: ivString)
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
        let seriesName = DramaCache.storageName(for: seriesName, target: target)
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
