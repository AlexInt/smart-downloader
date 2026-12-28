import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载走 SDDownloadQueue（全局 4 集并行、切片预算 12）；完成后后台导出单文件 MP4。
final class DownloadService: ObservableObject {
    /// 侧栏只观察数量变化，不随每个切片重绘整个窗口。
    @Published private(set) var activeCount = 0
    struct EpisodeTask {
        let site: String
        let dramaID: String
        let episodeID: Int
        let sort: Int
        let title: String
    }

    struct EpisodeStatus {
        let episode: EpisodeTask
        let snapshot: SDTaskSnapshot
    }

    /// 「下载中」页的一条任务（Mac 下载页「下载中」分段用）。
    struct ActiveTask: Identifiable, Equatable {
        let id: String
        let title: String
        let seriesName: String?
        let state: SDTaskSnapshot.State
        let current: Int
        let total: Int

        /// 进度比例（0...1；总量未知时 0）
        var progress: Double {
            total > 0 ? min(1, Double(current) / Double(total)) : 0
        }

        var isFailed: Bool {
            if case .failed = state { return true }
            return false
        }

        var errorMessage: String {
            if case .failed(let message) = state { return message }
            return ""
        }
    }

    var onStatus: (([String: Any]) -> Void)?
    var onEpisodeStatus: ((EpisodeStatus) -> Void)?

    private let queue: SDDownloadQueue
    private let lock = NSLock()
    private var current: [String: Any] = ["state": "idle", "current": 0, "total": 0,
                                          "message": "", "output": ""]
    private var titles: [String: String] = [:]   // id -> title（MP4 命名）
    private var activeSnapshots: [String: SDTaskSnapshot] = [:]
    private var taskOrder: [String: Int] = [:]
    private var nextOrder = 0
    private let globalRelay = MacDownloadProgressRelay<Int, [String: Any]>()
    private let episodeRelay = MacDownloadProgressRelay<String, EpisodeStatus>()
    // 重封装会读写大量切片；不要随下载速度无限启动 ffmpeg 进程。
    private let exportQueue = DispatchQueue(label: "smartdownloader.mp4-export", qos: .utility)
    private var episodeTasks: [String: EpisodeTask] = [:]
    private var lastOutput: String = ""

    init(fetcher: any SDFetching = SDURLSessionFetcher()) {
        queue = SDDownloadQueue(fetcher: fetcher)
        queue.onStatus { [weak self] id, snap in
            self?.handle(id: id, snapshot: snap)
        }
    }

    /// 调用方已持锁；按实际入队顺序登记，避免 Set 顺序变化造成列表跳动。
    private func register(id: String, title: String, episode: EpisodeTask? = nil) {
        let before = activeSnapshots.count
        titles[id] = title
        taskOrder[id] = nextOrder
        nextOrder += 1
        activeSnapshots[id] = SDTaskSnapshot(state: .waiting)
        episodeTasks[id] = episode
        notifyCountChange(previous: before)
        if let episode {
            deliverEpisode(id: id, episode: episode, snapshot: SDTaskSnapshot(state: .waiting))
        }
    }

    /// 调用方已持锁，主队列按登记顺序接收数量更新。
    private func notifyCountChange(previous: Int) {
        let count = activeSnapshots.count
        guard count != previous else { return }
        DispatchQueue.main.async { [weak self] in self?.activeCount = count }
    }

    @discardableResult
    func start(url: String, title: String) -> Bool {
        startTask(SDDownloadTask(url: url, title: title))
    }

    /// 嗅探浮层下载（可带剧集上下文：剧集播放页的浮层下载走剧集布局落盘）
    @discardableResult
    func startTask(_ task: SDDownloadTask) -> Bool {
        guard !task.url.isEmpty else { return false }
        // 核心异步回调可能早于 enqueue 返回；持锁到登记完成，确保身份与进度不丢。
        lock.lock()
        guard let id = queue.enqueue([task]).first else { lock.unlock(); return false }
        register(id: id, title: task.title)
        lock.unlock()
        print("MAC_DBG [Download] enqueue url=\(task.url.prefix(60))… title=\(task.title) "
              + "series=\(task.seriesName ?? "-") ep=\(task.episodeSort.map(String.init) ?? "-") id=\(id)")
        return true
    }

    /// 批量入队（剧集页批量下载用；当前仅嗅探单条，预留）
    @discardableResult
    func enqueue(_ items: [(url: String, title: String)]) -> Int {
        items.reduce(0) { count, item in
            count + (start(url: item.url, title: item.title) ? 1 : 0)
        }
    }

    /// 剧集页专用入队：同一队列承担嗅探下载与选集下载，保证全局 4 集并发不超。
    @discardableResult
    func startEpisode(url: String, title: String, seriesName: String, episodeSort: Int,
                      site: String, dramaID: String, episodeID: Int) -> Bool {
        guard !url.isEmpty else { return false }
        let task = SDDownloadTask(url: url, title: title,
                                  seriesName: seriesName, episodeSort: episodeSort)
        let episode = EpisodeTask(site: site, dramaID: dramaID,
                                  episodeID: episodeID, sort: episodeSort, title: title)
        lock.lock()
        guard let id = queue.enqueue([task]).first else { lock.unlock(); return false }
        register(id: id, title: title, episode: episode)
        lock.unlock()
        print("MAC_DBG [Drama] enqueue ep=\(episodeSort) id=\(episodeID) drama=\(seriesName) id=\(id)")
        return true
    }

    func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// 在飞 + 排队的任务快照（下载页「下载中」分段）。
    /// 一次加锁取缓存快照，避免主线程对每条任务反复加锁。
    func activeTasks() -> [ActiveTask] {
        lock.lock()
        let snapshots = activeSnapshots
        let order = taskOrder
        let taskTitles = titles
        let episodes = episodeTasks
        lock.unlock()
        return snapshots.keys.sorted { order[$0, default: 0] < order[$1, default: 0] }.compactMap { id in
            guard let snapshot = snapshots[id] else { return nil }
            return ActiveTask(id: id, title: taskTitles[id] ?? "下载", seriesName: episodes[id]?.title,
                              state: snapshot.state, current: snapshot.current, total: snapshot.total)
        }
    }

    /// failed 的 message 提取（handle 统一管道用）
    private func errorMessage(of state: SDTaskSnapshot.State) -> String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    private func handle(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        let previousCount = activeSnapshots.count
        let title = titles[id] ?? "download"
        let episode = episodeTasks[id]
        let episodeSort = episode?.sort
        let output = lastOutput
        if snapshot.state.isFinished {
            activeSnapshots.removeValue(forKey: id)
            taskOrder.removeValue(forKey: id)
            titles.removeValue(forKey: id)
            episodeTasks.removeValue(forKey: id)
        } else {
            activeSnapshots[id] = snapshot
        }
        notifyCountChange(previous: previousCount)
        lock.unlock()
        handleEpisode(id: id, episode: episode, snapshot: snapshot)
        // 剧集任务也进全局管道（2026-12-11 三处状态不一致修复）：
        // 顶栏 statusText 与嗅探浮层按钮都只读这份 current——此前剧集任务
        // guard return，两者永远收不到状态（顶栏钉旧「下载完成」、浮层卡
        // 「开始下载...」），只有选集格（onEpisodeStatus）是对的。
        // 带 episodeSort 让顶栏显示「第N集 下载中」，嗅探浮层据此忽略。
        let globalState: String
        switch snapshot.state {
        case .waiting: globalState = "waiting"
        case .parsing: globalState = "parsing"
        case .downloading: globalState = "downloading"
        case .saving: globalState = "parsing"
        case .done: globalState = "done"
        case .failed: globalState = "error"
        }
        var payload: [String: Any] = ["state": globalState,
                                      "current": snapshot.current, "total": snapshot.total,
                                      "message": errorMessage(of: snapshot.state) ?? "",
                                      "output": snapshot.outputURL?.path ?? output]
        if let episodeSort { payload["episodeSort"] = episodeSort }
        publish(payload, progress: snapshot.state == .downloading && snapshot.current > 0)
        switch snapshot.state {
        case .done:
            exportMP4(playlist: snapshot.outputURL, title: title,
                      current: snapshot.current, total: snapshot.total, episode: episode)
        default:
            break
        }
    }

    private func deliverEpisode(id: String, episode: EpisodeTask, snapshot: SDTaskSnapshot) {
        episodeRelay.submit(EpisodeStatus(episode: episode, snapshot: snapshot), key: id,
                            progress: snapshot.state == .downloading && snapshot.current > 0) { [weak self] status in
            self?.onEpisodeStatus?(status)
        }
    }

    private func handleEpisode(id: String, episode: EpisodeTask?, snapshot: SDTaskSnapshot) {
        guard let episode else { return }
        if case .done = snapshot.state, let playlist = snapshot.outputURL {
            // done 时先记 HLS 目录（此刻 MP4 还没导出）；exportMP4 成功后会
            // 用 markDownloaded 回写最终 MP4 路径（见 exportMP4 注释）。
            // 这里记 HLS 目录保证「导出失败」时 reveal 仍能打开 HLS 产物。
            let folder = playlist.deletingLastPathComponent()
            let recordPath = folder.path
            SDDramaCache.markDownloaded(site: episode.site, dramaID: episode.dramaID,
                                        episodeID: episode.episodeID, folder: recordPath)
            // 下载文件所在文件夹（季目录 + 剧目录）落一张 cover.jpg（缺图/换图都走同一入口）
            MacDownloadCovers.install(site: episode.site, dramaID: episode.dramaID,
                                      downloadedPath: recordPath)
            print("MAC_DBG [Drama] done ep=\(episode.sort) id=\(episode.episodeID) "
                  + "folder(暂记 HLS)=\(recordPath)（导出成功后会回写 MP4 路径）")
        }
        if case .failed(let message) = snapshot.state {
            print("MAC_DBG [Drama] FAIL ep=\(episode.sort) id=\(episode.episodeID) error=\(message)")
        }
        deliverEpisode(id: id, episode: episode, snapshot: snapshot)
    }

    /// 后台把本地 HLS 导出为单文件 MP4；成功后删除 HLS 切片目录，只留 MP4
    /// （2026-12-11 用户拍板：Mac App 无内置播放器，TS 切片是纯占位垃圾，
    /// 与 CLI 行为对齐——产物就是单文件 MP4）。
    /// 失败仅记日志，保留 HLS 产物与成功态。
    /// episode = 剧集选集任务：导出完成不回发全局 done，但**回写最终路径**
    /// （done 时先记了 HLS 目录，导出成功后目录已删，缓存必须改指 MP4——
    /// 否则「点已下载的集打开」扑空，2026-12-11 用户实报「下到哪里了找不到」）。
    private func exportMP4(playlist: URL?, title: String, current: Int, total: Int,
                           episode: EpisodeTask? = nil) {
        guard let playlist else { return }
        exportQueue.async {
            do {
                // MP4 文件名与 HLS 目录同名（目录名已含 剧名_s季ep集，Engine 落盘时定好）——
                // 只换扩展名；title 兜底（散装嗅探任务没有 seriesName）。
                let base = playlist.deletingLastPathComponent().lastPathComponent
                let mp4 = try SDMP4Exporter.export(playlist: playlist, preferredName: base.isEmpty ? title : base)
                // 【关键】MP4Exporter 把 MP4 写在 HLS 目录**里面**（与切片同目录），
                // 必须先把 MP4 移到 HLS 目录外，否则下面删 HLS 目录会把 MP4 一起删掉
                // ——2026-12-11 用户实报「下载完成之后一直找不到 MP4」的真凶：
                //    每个下载成功的 MP4 都在导出后 2 秒内被自己删除。
                let hlsDir = playlist.deletingLastPathComponent()
                let parent = hlsDir.deletingLastPathComponent()
                let finalMP4: URL
                let sameDir = mp4.deletingLastPathComponent().standardizedFileURL
                    == hlsDir.standardizedFileURL
                if sameDir {
                    let dest = parent.appendingPathComponent(mp4.lastPathComponent)
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.moveItem(at: mp4, to: dest)
                    finalMP4 = dest
                    print("MAC_DBG [Download] MP4 移出 HLS 目录 → \(dest.path)")
                } else {
                    finalMP4 = mp4
                }
                do {
                    try FileManager.default.removeItem(at: hlsDir)
                    print("MAC_DBG [Download] HLS 切片已清理 \(hlsDir.path)")
                } catch {
                    print("MAC_DBG [Download] HLS 清理失败（保留切片）: \(error.localizedDescription)")
                }
                print("MAC_DBG [Download] 最终产物 \(finalMP4.path)")
                if let episode {
                    // 最终路径回写：缓存/VM 里的 folder 从 HLS 目录改指 MP4 文件
                    SDDramaCache.markDownloaded(site: episode.site, dramaID: episode.dramaID,
                                                episodeID: episode.episodeID, folder: finalMP4.path)
                    print("MAC_DBG [Drama] export done ep=\(episode.sort) folder 回写=\(finalMP4.path)")
                    DispatchQueue.main.async {
                        self.onEpisodeStatus?(EpisodeStatus(
                            episode: episode,
                            snapshot: SDTaskSnapshot(state: .done(output: ""), current: current,
                                                     total: total, outputURL: finalMP4)))
                    }
                } else {
                    self.publish(["state": "done", "current": current, "total": total,
                                  "message": "", "output": finalMP4.path], progress: false)
                }
            } catch {
                print("MAC_DBG [Download] MP4 导出失败（HLS 仍可用）: \(error.localizedDescription)")
            }
        }
    }

    private func publish(_ next: [String: Any], progress: Bool) {
        lock.lock()
        current = next  // JS 主动查询始终读真实最新值；仅主动推送节流。
        if let output = next["output"] as? String, !output.isEmpty { lastOutput = output }
        globalRelay.submit(next, key: 0, progress: progress) { [weak self] status in
            guard let self else { return }
            print("MAC_DBG [Download] publish state=\(status["state"] ?? "-") cur=\(status["current"] ?? "-")/\(status["total"] ?? "-")")
            self.onStatus?(status)
        }
        lock.unlock()
    }

    /// 取消当前活跃任务（sniffer 浮层「取消」按钮；B4）
    func cancelActive() {
        lock.lock()
        let active = Array(activeSnapshots.keys)
        lock.unlock()
        for id in active { queue.cancel(id: id) }
        print("MAC_DBG [Download] cancel requested active=\(active.count)")
    }

    /// 按集号取消（选集格右键「取消下载」；对齐 iOS 逐集取消）
    func cancelEpisode(site: String, dramaID: String, sort: Int) {
        lock.lock()
        let ids = episodeTasks.filter {
            $0.value.site == site && $0.value.dramaID == dramaID &&
            $0.value.sort == sort && activeSnapshots[$0.key] != nil
        }.map(\.key)
        lock.unlock()
        for id in ids { queue.cancel(id: id) }
        print("MAC_DBG [Drama] cancel ep=\(sort) ids=\(ids.count)")
    }

    /// 保留旧接口名以防外部调用。
    func cancel(id: String) { queue.cancel(id: id) }
}
