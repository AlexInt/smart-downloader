import Foundation
import Darwin
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载走 SDDownloadQueue（全局 4 集并行、切片预算 12）；完成后后台导出单文件 MP4。
final class DownloadService: ObservableObject {
    /// 侧栏只观察数量变化，不随每个切片重绘整个窗口。
    @Published private(set) var activeCount = 0
    struct EpisodeTask: Codable {
        let site: String
        let dramaID: String
        let episodeID: Int
        let sort: Int
        let title: String
        var seriesTitle: String? = nil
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
        let episodeSort: Int?
        let displaySeries: String?
        let site: String?
        let dramaID: String?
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
    private static let idle: [String: Any] = ["state":"idle", "current":0, "total":0, "message":"", "output":""]
    private var current = DownloadService.idle
    private struct Job {
        let task: SDDownloadTask
        let episode: EpisodeTask?
        let order: Int
        var key: String {
            if let team = task.seriesName, let sort = task.episodeSort {
                return "episode:" + SDDownloadEngine.macSeriesStem(team) + ":" +
                    String(SDDownloadEngine.seasonNumber(fromSeriesName: team)) + ":" + String(sort)
            }
            return "url:" + task.url
        }
    }
    private var jobs: [String: Job] = [:]
    private var activeSnapshots: [String: SDTaskSnapshot] = [:]
    private var statuses: [String: [String: Any]] = [:]
    private var recent: [String] = []
    private var failedJobs: [String: Job] = [:]
    private var failedSnapshots: [String: SDTaskSnapshot] = [:]
    private var failedExports: [String: SDTaskSnapshot] = [:]
    private var retrying = Set<String>()
    private var completionRevision = 0
    private let launchedAt = Date()
    private struct Recovery: Codable {
        let id: String
        let title: String
        let seriesName: String?
        let sort: Int?
        let episode: EpisodeTask?
        let date: Date
    }
    private static let recoveryFilename = ".sd-recovery.json"
    func libraryRevision() -> Int { lock.lock(); defer { lock.unlock() }; return completionRevision }
    private var nextOrder = 0
    private var cancelled: Set<String> = []
    private var committing: Set<String> = []
    // WebView polls every 500 ms; keep per-task snapshots current, but limit JS pushes.
    private let globalRelay = MacDownloadProgressRelay<String, [String: Any]>(interval: 0.6)
    private let episodeRelay = MacDownloadProgressRelay<String, EpisodeStatus>()
    private let exportQueue = DispatchQueue(label: "smartdownloader.mp4-export", qos: .utility)
    private let exporter: ((URL, String) throws -> URL)?

    init(fetcher: any SDFetching = SDURLSessionFetcher(),
         exporter: ((URL, String) throws -> URL)? = nil, restoreRecovery: Bool = true) {
        queue = SDDownloadQueue(fetcher: fetcher, layout: .macExportStaging)
        self.exporter = exporter
        queue.onStatus { [weak self] id, snap in self?.handle(id: id, snapshot: snap) }
        if restoreRecovery { DispatchQueue.global(qos: .utility).async { [weak self] in self?.restoreExports() } }
    }

    @discardableResult
    func start(url: String, title: String) -> Bool { startTask(SDDownloadTask(url: url, title: title)) }

    @discardableResult
    func startTask(_ task: SDDownloadTask) -> Bool { startTaskID(task) != nil }

    @discardableResult
    func startTaskID(_ task: SDDownloadTask, episode: EpisodeTask? = nil) -> String? {
        let key = Job(task: task, episode: episode, order: 0).key
        lock.lock()
        let recovered = failedJobs.first { $0.value.key == key && failedExports[$0.key] != nil }?.key
        lock.unlock()
        if let recovered { return retry(id: recovered) ? recovered : nil }
        return register(task, episode: episode)
    }

    /// 按 URL 找到正在下载的任务；页面重新打开时可以恢复原任务。
    func taskID(forURL url: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return jobs.first(where: { $0.value.task.url == url })?.key
    }

    @discardableResult
    func enqueue(_ items: [(url: String, title: String)]) -> Int {
        items.reduce(0) { $0 + (start(url: $1.url, title: $1.title) ? 1 : 0) }
    }

    @discardableResult
    func startEpisode(url: String, title: String, seriesName: String, episodeSort: Int,
                      site: String, dramaID: String, episodeID: Int) -> Bool {
        let storage = SDDramaCache.storageName(for: seriesName, site: site, dramaID: dramaID)
        let task = SDDownloadTask(url: url, title: title, seriesName: storage, episodeSort: episodeSort)
        let episode = EpisodeTask(site: site, dramaID: dramaID, episodeID: episodeID, sort: episodeSort, title: title, seriesTitle: seriesName)
        return register(task, episode: episode) != nil
    }

    /// Native detail registers all episodes immediately; resolve short-lived URL only as a slot becomes available.
    @discardableResult
    func enqueueEpisode(title: String, seriesName: String, episodeSort: Int,
                        site: String, dramaID: String, episodeID: Int, resolvedStorage: String? = nil) -> Bool {
        let storage = resolvedStorage ?? SDDramaCache.storageName(for: seriesName, site: site, dramaID: dramaID)
        let episode = EpisodeTask(site: site, dramaID: dramaID, episodeID: episodeID, sort: episodeSort, title: title, seriesTitle: seriesName)
        let placeholder = SDDownloadTask(url: "sd-episode:" + site + "#" + dramaID + "#" + String(episodeID),
                                         title: title, seriesName: storage, episodeSort: episodeSort)
        lock.lock()
        let existing = failedJobs.first { $0.value.key == Job(task: placeholder, episode: episode, order: 0).key && failedExports[$0.key] != nil }?.key
        lock.unlock()
        if let existing { return retry(id: existing) }
        return register(placeholder, episode: episode, resolve: { try Self.resolve(placeholder, episode) }) != nil
    }

    private static func resolve(_ placeholder: SDDownloadTask, _ episode: EpisodeTask) throws -> SDDownloadTask {
        let target = SDDramaTarget(site: episode.site, dramaID: episode.dramaID, episodeNumber: episode.sort)
        let url = try SDDramaSession(target: target).freshVideoURL(for: episode.episodeID)
        return SDDownloadTask(url: url, title: placeholder.title, seriesName: placeholder.seriesName, episodeSort: placeholder.episodeSort)
    }

    private func register(_ task: SDDownloadTask, episode: EpisodeTask?, resolve: (() throws -> SDDownloadTask)? = nil) -> String? {
        guard !task.url.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        let job = Job(task: task, episode: episode, order: nextOrder)
        guard !jobs.values.contains(where: { $0.key == job.key || $0.task.url == task.url }) else { return nil }
        let queuedID: String?
        if let resolve { queuedID = queue.enqueueResolving(task, resolve: resolve) }
        else { queuedID = queue.enqueue([task]).first }
        guard let id = queuedID else { return nil }
        // A fresh attempt replaces earlier failure rows, not their recoverable files.
        let superseded = failedJobs.filter { $0.value.key == job.key && failedExports[$0.key] == nil }.map(\.key)
        for old in superseded { failedJobs.removeValue(forKey: old); failedSnapshots.removeValue(forKey: old) }
        nextOrder += 1
        jobs[id] = job
        activeSnapshots[id] = SDTaskSnapshot(state: .waiting)
        publishLocked(id: id, job: job, snapshot: activeSnapshots[id]!)
        notifyCountLocked()
        return id
    }

    private func notifyCountLocked() {
        let count = activeSnapshots.count
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeCount != count else { return }
            self.activeCount = count
        }
    }

    func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func status(id: String?) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return id.flatMap { statuses[$0] } ?? Self.idle
    }

    func activeTasks() -> [ActiveTask] {
        lock.lock()
        let snapshots = activeSnapshots.merging(failedSnapshots) { active, _ in active }
        let metadata = jobs.merging(failedJobs) { active, _ in active }
        lock.unlock()
        return snapshots.keys.sorted { (metadata[$0]?.order ?? 0) < (metadata[$1]?.order ?? 0) }.compactMap { id in
            guard let snapshot = snapshots[id], let job = metadata[id] else { return nil }
            return ActiveTask(id: id, title: job.task.title, seriesName: job.task.seriesName, episodeSort: job.task.episodeSort,
                              displaySeries: job.episode?.seriesTitle, site: job.episode?.site, dramaID: job.episode?.dramaID,
                              state: snapshot.state, current: snapshot.current, total: snapshot.total)
        }
    }

    func episodeStatuses(site: String, dramaID: String) -> [EpisodeStatus] {
        lock.lock(); defer { lock.unlock() }
        return jobs.merging(failedJobs) { active, _ in active }.compactMap { id, job in
            guard let episode = job.episode, episode.site == site, episode.dramaID == dramaID,
                  let snapshot = activeSnapshots[id] ?? failedSnapshots[id] else { return nil }
            return EpisodeStatus(episode: episode, snapshot: snapshot)
        }
    }

    private func handle(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        guard let job = jobs[id] else { lock.unlock(); return }
        if case .done = snapshot.state {
            // 核心完成的是 HLS，不是 MP4；保持该任务/身份直到重封装真正结束。
            let saving = SDTaskSnapshot(state: .saving, current: snapshot.current, total: snapshot.total)
            activeSnapshots[id] = saving
            publishLocked(id: id, job: job, snapshot: saving)
            lock.unlock()
            persistExport(id: id, job: job, snapshot: snapshot)
            exportQueue.async { [weak self] in self?.exportMP4(id: id, job: job, snapshot: snapshot) }
        } else if snapshot.state.isFinished {
            finishLocked(id: id, job: job, snapshot: snapshot)
            lock.unlock()
        } else {
            activeSnapshots[id] = snapshot
            publishLocked(id: id, job: job, snapshot: snapshot)
            lock.unlock()
        }
    }

    private func finishLocked(id: String, job: Job, snapshot: SDTaskSnapshot) {
        publishLocked(id: id, job: job, snapshot: snapshot)
        jobs.removeValue(forKey: id)
        activeSnapshots.removeValue(forKey: id)
        cancelled.remove(id)
        committing.remove(id)
        if case .failed(let message) = snapshot.state, !cancelledMessage(message) {
            failedJobs[id] = job
            failedSnapshots[id] = snapshot
        } else {
            failedJobs.removeValue(forKey: id)
            failedSnapshots.removeValue(forKey: id)
            failedExports.removeValue(forKey: id)
        }
        recent.removeAll { $0 == id }
        recent.append(id)
        if recent.count > 512 {
            let expired = recent.removeFirst()
            statuses.removeValue(forKey: expired)
            if failedExports[expired] == nil {
                failedJobs.removeValue(forKey: expired)
                failedSnapshots.removeValue(forKey: expired)
            }
        }
        if case .done = snapshot.state { completionRevision += 1 }
        notifyCountLocked()
    }

    private func cancelledMessage(_ message: String) -> Bool {
        message == "已取消" || message == "已手动取消"
    }

    /// 失败记录保留在下载页，可重新下载，或直接重试已完整下载的 HLS 转封装。
    @discardableResult
    func retry(id: String) -> Bool {
        lock.lock()
        guard let job = failedJobs[id], !retrying.contains(id), !jobs.values.contains(where: { $0.key == job.key || $0.task.url == job.task.url }) else { lock.unlock(); return false }
        if let source = failedExports[id] {
            guard let url = source.outputURL, FileManager.default.fileExists(atPath: url.path) else {
                let snapshot = SDTaskSnapshot(state: .failed(message: "源文件位置暂不可用，请接回磁盘后重试"))
                failedSnapshots[id] = snapshot
                publishLocked(id: id, job: job, snapshot: snapshot)
                lock.unlock()
                return false
            }
            failedExports.removeValue(forKey: id)
            failedJobs.removeValue(forKey: id); failedSnapshots.removeValue(forKey: id)
            recent.removeAll { $0 == id }
            jobs[id] = job
            let saving = SDTaskSnapshot(state: .saving, current: source.current, total: source.total)
            activeSnapshots[id] = saving
            publishLocked(id: id, job: job, snapshot: saving)
            notifyCountLocked()
            lock.unlock()
            exportQueue.async { [weak self] in self?.exportMP4(id: id, job: job, snapshot: source) }
            return true
        } else {
            retrying.insert(id)
            lock.unlock()
            defer { lock.lock(); retrying.remove(id); lock.unlock() }
            let resolver: (() throws -> SDDownloadTask)? = job.episode.map { episode in
                { try Self.resolve(job.task, episode) }
            }
            // Normal retries reserve the same slot/identity and resolve fresh URLs only at execution.
            return register(job.task, episode: job.episode, resolve: resolver) != nil
        }
    }

    /// Failed entries can be removed without deleting any finished video. Recoverable HLS is explicitly removed
    /// only after the user's confirm action, and only from our named work directory.
    @discardableResult
    func dismissFailure(id: String) -> Bool {
        lock.lock()
        guard failedJobs[id] != nil, !retrying.contains(id), jobs[id] == nil else { lock.unlock(); return false }
        retrying.insert(id)
        let source = failedExports[id]?.outputURL
        lock.unlock()
        defer { lock.lock(); retrying.remove(id); lock.unlock() }
        if let folder = source?.deletingLastPathComponent(), FileManager.default.fileExists(atPath: folder.path) {
            guard Self.isRecoveryFolder(folder) else { return false }
            do { try FileManager.default.removeItem(at: folder) } catch { return false }
        }
        lock.lock()
        failedExports.removeValue(forKey: id)
        failedJobs.removeValue(forKey: id); failedSnapshots.removeValue(forKey: id)
        lock.unlock()
        return true
    }

    private static func isRecoveryFolder(_ folder: URL) -> Bool {
        let name = folder.lastPathComponent
        return name.hasPrefix(".sd-export-")
            && UUID(uuidString: String(name.dropFirst(".sd-export-".count))) != nil
            && SDDownloadEngine.libraryRoots().contains { SDDownloadEngine.isInside(folder, root: $0) }
    }

    private func persistExport(id: String, job: Job, snapshot: SDTaskSnapshot) {
        guard let folder = snapshot.outputURL?.deletingLastPathComponent(), Self.isRecoveryFolder(folder) else { return }
        let record = Recovery(id: id, title: job.task.title, seriesName: job.task.seriesName,
                              sort: job.task.episodeSort, episode: job.episode, date: Date())
        do {
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(Self.recoveryFilename), options: .atomic)
        } catch { print("MAC_DBG [Recovery] write failed: \(error)") }
    }

    private func restoreExports() {
        let fm = FileManager.default
        for root in SDDownloadEngine.libraryRoots() {
            // Our layout is root/series/season/work, or root/work. Do not descend into video fragments.
            func inspect(_ directory: URL, depth: Int) {
                let children = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
                for folder in children {
                    let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                    if Self.isRecoveryFolder(folder) {
                        let marker = folder.appendingPathComponent(Self.recoveryFilename)
                        let playlist = folder.appendingPathComponent("playlist.m3u8")
                        guard fm.fileExists(atPath: playlist.path) else { continue }
                        // A crash between HLS commit and marker creation must not make the file invisible.
                        let stored = (try? Data(contentsOf: marker)).flatMap { try? JSONDecoder().decode(Recovery.self, from: $0) }
                        let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? launchedAt
                        let record = stored ?? Recovery(id: folder.lastPathComponent,
                            title: "恢复的视频 " + String(folder.lastPathComponent.suffix(8)),
                            seriesName: nil, sort: nil, episode: nil, date: created)
                        guard record.date < launchedAt else { continue }
                        // Never re-send a looser saved source URL; a complete local HLS needs no network.
                        let task = SDDownloadTask(url: "sd-recover:" + record.id, title: record.title,
                                                  seriesName: record.seriesName, episodeSort: record.sort)
                        lock.lock()
                        if jobs[record.id] == nil, failedJobs[record.id] == nil {
                            let job = Job(task: task, episode: record.episode, order: nextOrder)
                            nextOrder += 1
                            let snapshot = SDTaskSnapshot(state: .failed(message: "上次保存未完成，可重试"))
                            failedJobs[record.id] = job
                            failedSnapshots[record.id] = snapshot
                            failedExports[record.id] = SDTaskSnapshot(state: .done(output: ""), outputURL: playlist, isHLSFolder: true)
                            recent.append(record.id)
                            publishLocked(id: record.id, job: job, snapshot: snapshot)
                        }
                        lock.unlock()
                    } else if depth < 2, !folder.lastPathComponent.hasPrefix(".") {
                        inspect(folder, depth: depth + 1)
                    }
                }
            }
            inspect(root, depth: 0)
        }
    }

    private func publishLocked(id: String, job: Job, snapshot: SDTaskSnapshot) {
        let state: String
        var message = ""
        switch snapshot.state {
        case .waiting: state = "waiting"
        case .parsing: state = "parsing"
        case .downloading: state = "downloading"
        case .saving: state = "saving"
        case .done: state = "done"
        case .failed(let value): state = "error"; message = value
        }
        var payload: [String: Any] = ["id":id, "url":job.task.url, "state":state,
                                       "current":snapshot.current, "total":snapshot.total,
                                       "message":message, "output":snapshot.outputURL?.path ?? ""]
        if let sort = job.task.episodeSort { payload["episodeSort"] = sort }
        statuses[id] = payload
        current = payload
        let progress = snapshot.state == .downloading && snapshot.current > 0
        globalRelay.submit(payload, key: id, progress: progress) { [weak self] status in self?.onStatus?(status) }
        if let episode = job.episode {
            episodeRelay.submit(EpisodeStatus(episode: episode, snapshot: snapshot), key: id, progress: progress) {
                [weak self] status in self?.onEpisodeStatus?(status)
            }
        }
    }

    private func checkCancelled(_ id: String, beginCommit: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled.contains(id) else { throw SDDownloadError.cancelled }
        if beginCommit { committing.insert(id) }
    }

    /// 新文件成功导出且完整落位之后才发布 done；同名散装文件和未知旧文件绝不覆盖。
    private func exportMP4(id: String, job: Job, snapshot: SDTaskSnapshot) {
        guard let playlist = snapshot.outputURL else {
            lock.lock(); finishLocked(id: id, job: job, snapshot: SDTaskSnapshot(state: .failed(message: "缺少下载产物"))); lock.unlock()
            return
        }
        let dir = playlist.deletingLastPathComponent()
        let parent = dir.deletingLastPathComponent()
        var result: SDTaskSnapshot
        do {
            try checkCancelled(id)
            let base = SDDownloadLayout.macFlat.folderBase(job.task)
            let mp4: URL
            if let exporter { mp4 = try exporter(playlist, base) }
            else { mp4 = try SDMP4Exporter.export(playlist: playlist, preferredName: base, isCancelled: { [weak self] in
                guard let self else { return true }
                return (try? self.checkCancelled(id)) == nil
            }) }
            guard SDDownloadEngine.isInside(mp4, root: dir),
                  (try? mp4.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 else {
                throw SDDownloadError.network("导出结果无效")
            }
            // 只有本地缓存明确属于同一个剧集、同一文件的旧 MP4 可以原子替换。
            let existingPath = job.episode.flatMap { episode in
                SDDramaCache.load(site: episode.site, dramaID: episode.dramaID)?
                    .episodes.first(where: { $0.id == episode.episodeID })?.folder
            }
            let preferred = parent.appendingPathComponent(base + ".mp4")
            guard SDDownloadEngine.isInside(preferred, root: parent) else { throw SDDownloadError.invalidOutputPath }
            let fm = FileManager.default
            try checkCancelled(id, beginCommit: true)
            var dest = preferred
            if fm.fileExists(atPath: dest.path), existingPath.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }) == dest.standardizedFileURL.path,
               job.episode != nil, (try? dest.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
                guard rename(mp4.path, dest.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            } else {
                var suffix = 1
                while fm.fileExists(atPath: dest.path) {
                    dest = parent.appendingPathComponent("\(base)(\(suffix)).mp4")
                    suffix += 1
                }
                try fm.moveItem(at: mp4, to: dest)
            }
            // 只清本次 HLS 工作目录，旧视频由原子替换保护。
            try? fm.removeItem(at: dir)
            if let episode = job.episode {
                SDDramaCache.markDownloaded(site: episode.site, dramaID: episode.dramaID,
                                            episodeID: episode.episodeID, folder: dest.path)
                MacDownloadCovers.install(site: episode.site, dramaID: episode.dramaID, downloadedPath: dest.path)
            }
            result = SDTaskSnapshot(state: .done(output: ""), current: snapshot.current,
                                    total: snapshot.total, outputURL: dest)
        } catch {
            if let failure = error as? SDDownloadError, failure == .cancelled {
                try? FileManager.default.removeItem(at: dir)
                result = SDTaskSnapshot(state: .failed(message: "已手动取消"))
            } else {
                // 导出失败保留完整 HLS 和之前的 MP4，明确报告失败而非伪造已完成。
                result = SDTaskSnapshot(state: .failed(message: "MP4 导出失败：\(error.localizedDescription)"),
                                        current: snapshot.current, total: snapshot.total)
            }
        }
        lock.lock()
        if case .failed(let message) = result.state, !cancelledMessage(message) { failedExports[id] = snapshot }
        finishLocked(id: id, job: job, snapshot: result)
        lock.unlock()
    }

    func cancelEpisode(site: String, dramaID: String, sort: Int) {
        lock.lock()
        let ids = jobs.compactMap { id, job in
            job.episode.map { $0.site == site && $0.dramaID == dramaID && $0.sort == sort } == true ? id : nil
        }
        lock.unlock()
        for id in ids { cancel(id: id) }
    }

    func cancel(id: String) {
        lock.lock()
        guard jobs[id] != nil, !committing.contains(id) else { lock.unlock(); return }
        cancelled.insert(id)
        lock.unlock()
        queue.cancel(id: id)
    }
}
