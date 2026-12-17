import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载走 SDDownloadQueue（全局 4 集并行、切片预算 12）；完成后后台导出单文件 MP4。
final class DownloadService: ObservableObject {
    /// 顶栏状态（SwiftUI 订阅：下载页/顶栏跟着变）。
    /// 状态口径与旧 Python 桥一致，sniffer.js 一行不用改。
    @Published private(set) var publishedStatus: [String: Any] = ["state": "idle", "current": 0,
                                                                    "total": 0, "message": "", "output": ""]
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
    struct ActiveTask: Identifiable {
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

    private let queue = SDDownloadQueue(fetcher: SDURLSessionFetcher())
    private let lock = NSLock()
    private var current: [String: Any] = ["state": "idle", "current": 0, "total": 0,
                                          "message": "", "output": ""]
    private var titles: [String: String] = [:]   // id -> title（MP4 命名）
    private var activeIDs: Set<String> = []      // 排队 + 飞行中的任务 id（取消用）
    private var episodeTasks: [String: EpisodeTask] = [:]
    private var lastOutput: String = ""

    init() {
        queue.onStatus { [weak self] id, snap in
            self?.trackActive(id: id, snapshot: snap)
            self?.handle(id: id, snapshot: snap)
        }
    }

    private func trackActive(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        if snapshot.state.isFinished { activeIDs.remove(id) } else { activeIDs.insert(id) }
        lock.unlock()
    }

    @discardableResult
    func start(url: String, title: String) -> Bool {
        startTask(SDDownloadTask(url: url, title: title))
    }

    /// 嗅探浮层下载（可带剧集上下文：剧集播放页的浮层下载走剧集布局落盘）
    @discardableResult
    func startTask(_ task: SDDownloadTask) -> Bool {
        guard !task.url.isEmpty else { return false }
        let ids = queue.enqueue([task])
        guard let id = ids.first else { return false }
        lock.lock(); titles[id] = task.title; lock.unlock()
        print("MAC_DBG [Download] enqueue url=\(task.url.prefix(60))… title=\(task.title) "
              + "series=\(task.seriesName ?? "-") ep=\(task.episodeSort.map(String.init) ?? "-") id=\(id)")
        return true
    }

    /// 批量入队（剧集页批量下载用；当前仅嗅探单条，预留）
    @discardableResult
    func enqueue(_ items: [(url: String, title: String)]) -> Int {
        let tasks = items.map { SDDownloadTask(url: $0.url, title: $0.title) }
        let ids = queue.enqueue(tasks)
        lock.lock()
        for (index, id) in ids.enumerated() { titles[id] = items[index].title }
        lock.unlock()
        return ids.count
    }

    /// 剧集页专用入队：同一队列承担嗅探下载与选集下载，保证全局 4 集并发不超。
    @discardableResult
    func startEpisode(url: String, title: String, seriesName: String, episodeSort: Int,
                      site: String, dramaID: String, episodeID: Int) -> Bool {
        guard !url.isEmpty else { return false }
        let task = SDDownloadTask(url: url, title: title,
                                  seriesName: seriesName, episodeSort: episodeSort)
        let ids = queue.enqueue([task])
        guard let id = ids.first else { return false }
        let episode = EpisodeTask(site: site, dramaID: dramaID,
                                  episodeID: episodeID, sort: episodeSort, title: title)
        lock.lock()
        titles[id] = title
        episodeTasks[id] = episode
        lock.unlock()
        if let snapshot = queue.status(id: id) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onEpisodeStatus?(EpisodeStatus(episode: episode, snapshot: snapshot))
            }
        }
        print("MAC_DBG [Drama] enqueue ep=\(episodeSort) id=\(episodeID) drama=\(seriesName) id=\(id)")
        return true
    }

    func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// 在飞 + 排队的任务快照（下载页「下载中」分段）。
    /// 状态从 queue 拿，标题/剧名从本地账本补（queue 不保存标题）。
    func activeTasks() -> [ActiveTask] {
        let ids: [String]
        lock.lock()
        ids = Array(activeIDs)
        lock.unlock()
        return ids.compactMap { id in
            guard let snapshot = queue.status(id: id) else { return nil }
            lock.lock()
            let title = titles[id] ?? "下载"
            let series = episodeTasks[id]?.title
            lock.unlock()
            return ActiveTask(id: id, title: title, seriesName: series,
                              state: snapshot.state, current: snapshot.current, total: snapshot.total)
        }
    }

    /// failed 的 message 提取（handle 统一管道用）
    private func errorMessage(of state: SDTaskSnapshot.State) -> String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    private func handle(id: String, snapshot: SDTaskSnapshot) {
        // 先于 handleEpisode 取判定（终态会把 episodeTasks[id] 移除）
        lock.lock()
        let isEpisodeTask = episodeTasks[id] != nil
        let episodeSort = episodeTasks[id]?.sort
        lock.unlock()
        handleEpisode(id: id, snapshot: snapshot)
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
                                      "output": snapshot.outputURL?.path ?? lastOutput]
        if isEpisodeTask, let episodeSort { payload["episodeSort"] = episodeSort }
        publish(payload, finished: snapshot.state.isFinished)
        switch snapshot.state {
        case .done:
            lock.lock()
            let title = titles[id] ?? "download"
            let epTask = episodeTasks[id]   // handleEpisode 已清，这里从终态快照前取
            lock.unlock()
            // handleEpisode 里 episodeTasks[id] 已被移除；重新取一次（lock 已放）。
            // 直接传 episode 任务（含 site/dramaID/episodeID），导出完成后回写最终路径。
            let episodeForExport: EpisodeTask? = epTask ?? lastFinishedEpisode(id: id)
            exportMP4(playlist: snapshot.outputURL, title: title,
                      current: snapshot.current, total: snapshot.total, episode: episodeForExport)
        default:
            break
        }
    }

    /// done 时 handleEpisode 已把 episodeTasks[id] 移除——导出回写需要任务身份，
    /// 在移除前留一份（handleEpisode 与 handle 同一次回调内先后执行，顺序固定）。
    private var finishedEpisodeTasks: [String: EpisodeTask] = [:]
    private func lastFinishedEpisode(id: String) -> EpisodeTask? {
        lock.lock(); defer { lock.unlock() }
        return finishedEpisodeTasks.removeValue(forKey: id)
    }

    private func handleEpisode(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        let episode = episodeTasks[id]
        if snapshot.state.isFinished {
            episodeTasks[id] = nil
            if let episode { finishedEpisodeTasks[id] = episode }
        }
        lock.unlock()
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
        DispatchQueue.main.async { [weak self] in
            self?.onEpisodeStatus?(EpisodeStatus(episode: episode, snapshot: snapshot))
        }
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
        DispatchQueue.global(qos: .utility).async {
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
                                  "message": "", "output": finalMP4.path], finished: true)
                }
            } catch {
                print("MAC_DBG [Download] MP4 导出失败（HLS 仍可用）: \(error.localizedDescription)")
            }
        }
    }

    private func publish(_ next: [String: Any], finished: Bool) {
        lock.lock()
        current = next
        let hasSink = onStatus != nil
        lock.unlock()
        print("MAC_DBG [Download] publish state=\(next["state"] ?? "-") cur=\(next["current"] ?? "-")/\(next["total"] ?? "-") ep=\(next["episodeSort"] ?? "-") sink=\(hasSink)")
        // SwiftUI 侧：publishedStatus 是 @Published，主线程赋值
        DispatchQueue.main.async {
            self.publishedStatus = next
            self.onStatus?(next)
        }
    }

    /// 取消当前活跃任务（sniffer 浮层「取消」按钮；B4）
    func cancelActive() {
        lock.lock()
        let active = activeIDs
        lock.unlock()
        for id in active { queue.cancel(id: id) }
        print("MAC_DBG [Download] cancel requested active=\(active.count)")
    }

    /// 按集号取消（选集格右键「取消下载」；对齐 iOS 逐集取消）
    func cancelEpisode(sort: Int) {
        lock.lock()
        let ids = episodeTasks.filter { $0.value.sort == sort && activeIDs.contains($0.key) }.map(\.key)
        lock.unlock()
        for id in ids { queue.cancel(id: id) }
        print("MAC_DBG [Drama] cancel ep=\(sort) ids=\(ids.count)")
    }

    /// 保留旧接口名以防外部调用。
    func cancel(id: String) { queue.cancel(id: id) }
}
