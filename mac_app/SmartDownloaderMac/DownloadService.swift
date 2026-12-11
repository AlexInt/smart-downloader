import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载走 SDDownloadQueue（全局 4 集并行、切片预算 12）；完成后后台导出单文件 MP4。
final class DownloadService {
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
        guard !url.isEmpty else { return false }
        let task = SDDownloadTask(url: url, title: title)
        let ids = queue.enqueue([task])
        guard let id = ids.first else { return false }
        lock.lock(); titles[id] = title; lock.unlock()
        print("MAC_DBG [Download] enqueue url=\(url) title=\(title) id=\(id)")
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

    private func handle(id: String, snapshot: SDTaskSnapshot) {
        // 先于 handleEpisode 取判定（终态会把 episodeTasks[id] 移除）
        lock.lock()
        let isEpisodeTask = episodeTasks[id] != nil
        lock.unlock()
        handleEpisode(id: id, snapshot: snapshot)
        switch snapshot.state {
        case .waiting, .parsing:
            // review Bug B（2026-12-11 用户实报「浮层卡开始下载...」）：排队/解析期
            // 原本不发布（default: return），浮层按钮停在点击时的「开始下载...」
            // 且 current 残留旧任务终态，JS 轮询 state!==lastState 不成立 → 永不刷新。
            // 排队也要给可见状态（waiting/parsing 进顶栏管道，剧集任务仍走状态环）。
            guard !isEpisodeTask else { return }
            publish(["state": snapshot.state == .waiting ? "waiting" : "parsing",
                     "current": 0, "total": 0, "message": "", "output": lastOutput],
                    finished: false)
        case .downloading:
            // 剧集下载的状态走 onEpisodeStatus（剧集页状态环），不进浏览器顶栏的全局管道——
            // 否则只下载一集，回到网页顶栏会一直钉着「下载中/下载完成」（2026-12-11 用户实报）
            guard !isEpisodeTask else { return }
            publish(["state": "downloading", "current": snapshot.current, "total": snapshot.total,
                     "message": "", "output": lastOutput], finished: false)
        case .done:
            let playlist = snapshot.outputURL?.path ?? ""
            lastOutput = playlist
            if !isEpisodeTask {
                publish(["state": "done", "current": snapshot.current, "total": snapshot.total,
                         "message": "", "output": playlist], finished: true)
            }
            lock.lock(); let title = titles[id] ?? "download"; lock.unlock()
            exportMP4(playlist: snapshot.outputURL, title: title,
                      current: snapshot.current, total: snapshot.total, episode: isEpisodeTask)
        case .failed(let message):
            guard !isEpisodeTask else { return }
            publish(["state": "error", "current": 0, "total": 0,
                     "message": message, "output": ""], finished: true)
        default:
            return
        }
    }

    private func handleEpisode(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        let episode = episodeTasks[id]
        if snapshot.state.isFinished { episodeTasks[id] = nil }
        lock.unlock()
        guard let episode else { return }
        if case .done = snapshot.state, let playlist = snapshot.outputURL {
            // review M2（2026-12-11）：markDownloaded 必须记「还活着的路径」。
            // HLS 目录在 MP4 导出成功后会被删（MP4-only 布局），存它的路径 →
            // revealEpisode NSWorkspace.open 打开一个不存在的目录，静默扑空。
            // 终态优先 MP4 单文件；无 MP4（导出失败等）才回退集目录。
            let folder = playlist.deletingLastPathComponent()
            let mp4 = SDEpisodeIndex.playableSingleFile(folder, fileManager: .default)
            let recordPath = (mp4 ?? folder).path
            SDDramaCache.markDownloaded(site: episode.site, dramaID: episode.dramaID,
                                        episodeID: episode.episodeID, folder: recordPath)
            print("MAC_DBG [Drama] done ep=\(episode.sort) id=\(episode.episodeID) "
                  + "folder=\(recordPath)\(mp4 == nil ? "（HLS 目录，导出未成功）" : "")")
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
    /// episode = 剧集选集任务：导出完成不再回发全局 done（否则顶栏会再钉一次「下载完成」）。
    private func exportMP4(playlist: URL?, title: String, current: Int, total: Int, episode: Bool = false) {
        guard let playlist else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                // MP4 文件名与 HLS 目录同名（目录名已含 剧名_s季ep集，Engine 落盘时定好）——
                // 只换扩展名；title 兜底（散装嗅探任务没有 seriesName）。
                let base = playlist.deletingLastPathComponent().lastPathComponent
                let mp4 = try SDMP4Exporter.export(playlist: playlist, preferredName: base.isEmpty ? title : base)
                print("MAC_DBG [Download] MP4 导出完成 \(mp4.path)")
                // 导出成功 → 删除 HLS 目录（playlist.m3u8 + 切片），只留 MP4。
                let hlsDir = playlist.deletingLastPathComponent()
                do {
                    try FileManager.default.removeItem(at: hlsDir)
                    print("MAC_DBG [Download] HLS 切片已清理 \(hlsDir.path)")
                } catch {
                    print("MAC_DBG [Download] HLS 清理失败（保留切片）: \(error.localizedDescription)")
                }
                if !episode {
                    self.publish(["state": "done", "current": current, "total": total,
                                  "message": "", "output": mp4.path], finished: true)
                }
            } catch {
                print("MAC_DBG [Download] MP4 导出失败（HLS 仍可用）: \(error.localizedDescription)")
            }
        }
    }

    private func publish(_ next: [String: Any], finished: Bool) {
        lock.lock()
        current = next
        lock.unlock()
        DispatchQueue.main.async { self.onStatus?(next) }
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
