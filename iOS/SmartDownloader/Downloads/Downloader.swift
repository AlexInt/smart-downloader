import PlayerCore
import SwiftDownloadCore
import Darwin
import Foundation
import Combine
import CommonCrypto

// MARK: - 下载任务与调度
// 纯数据类型 TaskState / DownloadError 已抽到 Shared/DownloadModels.swift。

final class DownloadTask: ObservableObject, Identifiable {
    let id = UUID()
    var url: String
    @Published var title: String
    /// 所属剧名（选集下载时非空；nil = 散装单条目）。落盘到 Downloads/<剧名>/<集>/
    let seriesName: String?
    /// 集号：剧集任务在**出生点**钉住（选集下载时调用方本来就知道），不再靠标题字符串反推。
    /// 散装条目 / 历史库条目为 nil —— 它们的集号只能从磁盘目录名解析。
    var sort: Int?
    fileprivate var coreEngine: SDDownloadEngine?
    /// 用户删除进行中任务时置位，引擎在切片间隙/保存前检查，避免删了还继续落盘产生幽灵文件。
    /// 主线程（删除路径）写、后台下载管线读，必须同步：此前是裸 Bool，属于跨线程数据竞争，
    /// 可能读到旧值导致删除后仍落盘。用锁包住读写（不挂 @Published：UI 不绑定这个标志）。
    fileprivate final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return flag }
            set { lock.lock(); flag = newValue; lock.unlock() }
        }
    }
    fileprivate let cancellation = Cancellation()
    var isCancelled: Bool {
        get { cancellation.value }
        set { cancellation.value = newValue }
    }
    @Published var state: TaskState = .waiting
    @Published var current = 0
    @Published var total = 0
    @Published var outputURL: URL?
    /// true: outputURL 指向本地 HLS 文件夹内的 playlist.m3u8，播放需经内置本地 HTTP 服务
    var isHLSFolder = false
    /// 启动时扫描本地目录得到的历史条目（无下载过程）
    var isFromLibrary = false
    /// 创建时间：新任务为入队时刻；历史条目在库扫描时由文件/目录的创建时间回填
    var createdAt: Date = Date()

    init(url: String, title: String, seriesName: String? = nil, sort: Int? = nil) {
        self.url = url
        self.title = title
        self.seriesName = seriesName
        self.sort = sort
    }

    /// 任务所属集号：优先出生点字段，历史/磁盘条目退回目录名解析。
    /// **这是全库唯一的「任务 → 集号」入口**：调用方不要再自己 format/parse「第NN集」。
    var episodeSort: Int? { sort ?? DownloadManager.episodeSort(fromFolderName: title) }

    var displayName: String {
        guard let url = outputURL else { return "" }
        return isHLSFolder ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
    }
}

// MARK: - 下载管理（UI 层状态）
// 主线程约定：本类全部状态只在主线程访问（GCD 版，无线程标注）

final class DownloadManager: ObservableObject {
    @Published private(set) var cleanupSummary: String? = UserDefaults.standard.string(forKey: "sd.lastCleanupSummary")

    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var foundURLs: [String] = []
    /// 转发每个任务的状态变化，驱动下载页分区实时重算（否则完成任务要重启才换区）
    private var stateCancellables: [UUID: Set<AnyCancellable>] = [:]
    private var uiUpdateScheduled = false
    @Published private(set) var libraryRevision = 0
    @Published private(set) var deletionError: String?
    private var pendingRuns: [(task: DownloadTask, finish: (() -> Void)?)] = []
    private var runningIDs: Set<UUID> = []
    private var pendingCancelIDs: Set<UUID> = []
    /// 同集去重的待处理队列（审查 P1-⑧：旧布尔合批标记在同 runloop 两个 done 时
    /// 会把第二个的去重请求整个丢弃——AGENTS 24 的「并列两条同名」窄窗口就此复现）。
    /// 队列与排水标志只在主线程访问（observeTaskState 的 sink 已 receive(on: main)）。
    private var pendingPrunes: [(series: String, sort: Int, keeper: DownloadTask)] = []
    private var pruneDraining = false

    private let libraryScanQueue = DispatchQueue(label: "ios.download-library", qos: .utility)
    private var libraryScanRunning = false
    private var libraryScanPending = false
    private var pendingStaleCandidates: [StaleDownloadService.Candidate] = []
    @Published private(set) var libraryLoaded = false

    init() { refreshLibrary() }

    /// 嗅探脚本回传的 m3u8 地址（去重、限量）
    func recordFound(urlString: String) {
        guard urlString.hasPrefix("http"), urlString.lowercased().contains(".m3u8") else { return }
        guard !foundURLs.contains(urlString) else { return }
        foundURLs.append(urlString)
        if foundURLs.count > 20 { foundURLs.removeFirst(foundURLs.count - 20) }
    }

    /// 幂等入口：同一 m3u8 已在队列中时直接复用该任务，连点 / 多入口都不会重复入队。
    /// 已完成或失败的任务不占名额，用户仍可主动重下。
    @discardableResult
    func startDownload(urlString: String, title rawTitle: String,
                       seriesName: String? = nil, sort: Int? = nil) -> DownloadTask {
        if !urlString.isEmpty,
           let existing = tasks.first(where: { $0.url == urlString && !$0.state.isFinished }) {
            return existing
        }
        let base = DownloadEngine.sanitizeTitle(rawTitle) ?? DownloadEngine.timestampName()
        let task = DownloadTask(url: urlString, title: base, seriesName: seriesName, sort: sort)
        register(task)
        run(task)
        return task
    }

    /// 登记（插入列表头部，不启动）
    func register(_ task: DownloadTask) {
        tasks.insert(task, at: 0)
        observeTaskState(task)
    }

    /// 任务内部状态（进度/完成/失败）变化时转发本管理器的 objectWillChange：
    /// 分区归属依赖任务 state，不转发则完成后要重启 App 才换区。
    /// receive(on: main) 保证回调在主线程
    private func observeTaskState(_ task: DownloadTask) {
        guard stateCancellables[task.id] == nil else { return }
        let id = task.id
        var subscriptions = Set<AnyCancellable>()
        task.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleUIUpdate() }
            .store(in: &subscriptions)
        task.$state.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak task] state in
                guard let self, let task, self.containsTask(id: id), task.state == state else { return }
                self.objectWillChange.send()
                if state.isFinished {
                    self.stateCancellables.removeValue(forKey: id)
                    if self.pendingCancelIDs.remove(id) != nil, state != .done {
                        self.tasks.removeAll { $0.id == id }
                        return
                    }
                }
                if case .done = state {
                    self.libraryRevision += 1
                    if let series = task.seriesName, let sort = task.episodeSort {
                        self.pendingPrunes.append((series, sort, task))
                        guard !self.pruneDraining else { return }
                        self.pruneDraining = true
                        DispatchQueue.main.async { [weak self] in self?.drainPrunes() }
                    }
                }
            }
            .store(in: &subscriptions)
        stateCancellables[id] = subscriptions
    }

    private func scheduleUIUpdate() {
        guard !uiUpdateScheduled else { return }
        uiUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.uiUpdateScheduled = false
            self.objectWillChange.send()
        }
    }

    private func forgetSubscriptions(_ ids: Set<UUID>) {
        for id in ids { stateCancellables.removeValue(forKey: id) }
    }

    /// 排水：把挂起的 prune 逐条执行完（排水途中入队的新 done 也会被同轮清空），
    /// 处理完才复位标志、允许下一次排水排队。仍在下一个 runloop 跑——
    /// 在 objectWillChange 回调里直接改 tasks 会嵌套发布（沿用旧约束）。
    private func drainPrunes() {
        while !pendingPrunes.isEmpty {
            let batch = pendingPrunes
            pendingPrunes = []
            for item in batch {
                pruneSupersededAttempts(series: item.series, sort: item.sort, keeper: item.keeper)
            }
        }
        pruneDraining = false
    }

    /// 同一剧同一集只保留一条可见记录（用户实报「两个同名文件，但只有一个可以播」）。
    ///
    /// 成因：一集失败后用户重试，`SeriesDownloadCoordinator` 会**新建**一条同名任务
    /// （旧任务是 `.failed` 已结束，`queuedEpisodeSorts` 不再拦它），于是 manager.tasks 里
    /// 并列两条「第01集」：点旧的那条 `playIfDone` 因 state != done 直接不播。
    /// 另外 `refreshLibrary` 只清 `isFromLibrary`，会话里刚下完的任务还在，再扫一遍磁盘
    /// 又会补一条同名同目录的记录。
    ///
    /// 规则：`keeper` 为 done 时摘掉该集所有已结束的其他记录；`keeper` 仍在下载时只摘掉
    /// 已结束且**非 done** 的旧尝试（完成的那份必须留着，重下失败也不该丢掉能播的）。
    /// 只摘列表条目、不动磁盘文件 —— 同集旧目录由引擎在保存时替换（见 perform 的保存段）。
    func pruneSupersededAttempts(series: String, sort: Int, keeper: DownloadTask) {
        let isDone: (DownloadTask) -> Bool = { if case .done = $0.state { return true }; return false }
        let keeperIsDone = isDone(keeper)
        let doomed = tasks.filter { candidate in
            candidate.id != keeper.id
                && candidate.seriesName == series
                && candidate.state.isFinished
                && candidate.episodeSort == sort
                && (keeperIsDone || !isDone(candidate))
        }
        guard !doomed.isEmpty else { return }
        let ids = Set(doomed.map(\.id))
        tasks.removeAll { ids.contains($0.id) }
        forgetSubscriptions(ids)
        print("LIBRARY: 同集去重 series=\(series) sort=\(sort) "
              + "keep=\(keeper.title)(\(keeper.state)) drop=\(doomed.map(\.title))")
    }

    /// 启动已登记任务；onFinish 在任务结束（成功/失败）后于主线程回调（多集调度依赖它接力）
    func run(_ task: DownloadTask, onFinish: (() -> Void)? = nil) {
        guard !runningIDs.contains(task.id), !pendingRuns.contains(where: { $0.task.id == task.id }) else {
            onFinish?(); return
        }
        task.isCancelled = false
        observeTaskState(task)
        task.state = .waiting
        pendingRuns.append((task, onFinish))
        pumpRuns()
    }

    private func pumpRuns() {
        while runningIDs.count < SDDownloadQueue.maxConcurrentTasks, !pendingRuns.isEmpty {
            let next = pendingRuns.removeFirst()
            let task = next.task
            guard containsTask(id: task.id), !task.isCancelled else { next.finish?(); continue }
            runningIDs.insert(task.id)
            DownloadEngine().run(task: task) { [weak self] in
                self?.runningIDs.remove(task.id)
                next.finish?()
                self?.pumpRuns()
            }
        }
    }

    func task(withID id: UUID) -> DownloadTask? { tasks.first { $0.id == id } }
    func containsTask(id: UUID) -> Bool { tasks.contains { $0.id == id } }

    /// 同一 m3u8 是否已有活跃任务（等待/解析/下载/保存中）——下载入口幂等与按钮状态共用
    func hasActiveTask(forURL url: String) -> Bool {
        guard !url.isEmpty else { return false }
        return tasks.contains { $0.url == url && !$0.state.isFinished }
    }

    /// 该剧仍在队列中的集号（等待/下载中），供选集面板排除，避免连点重复排队
    func queuedEpisodeSorts(forSeries series: String) -> Set<Int> {
        Set(tasks
            .filter { $0.seriesName == series && !$0.state.isFinished }
            .compactMap { $0.episodeSort })
    }

    /// 文件删掉后清掉它的行为数据（进度/点赞/收藏）：库里留着永远读不到的死行，
    /// 后续做统计（看到第几集、收藏数）会被这些脏数据污染。身份解析与播放/列表侧同一函数。
    private func removeActions(for tasks: [DownloadTask]) {
        for task in tasks {
            guard let url = task.outputURL else { continue }
            let identity = EpisodeActionsStore.identity(
                seriesName: task.seriesName,
                sort: task.episodeSort,
                playlistURL: url)
            EpisodeActionsStore.removeActions(for: identity)
        }
    }

    /// 多集调度用：登记一个等待中的集任务（不启动，由 SeriesDownloadCoordinator 统一调度）。
    /// 幂等：同剧同集已有活跃任务时直接复用，不重复插入列表。
    func registerEpisode(title: String, seriesName: String, sort: Int) -> DownloadTask {
        if let existing = tasks.first(where: {
            $0.seriesName == seriesName && $0.episodeSort == sort && !$0.state.isFinished
        }) { return existing }
        let task = DownloadTask(url: "", title: title, seriesName: seriesName, sort: sort)
        tasks.insert(task, at: 0)
        observeTaskState(task)
        // 重试同一集：上一条失败尝试与新任务并列在剧详情页，点旧的那条不播
        pruneSupersededAttempts(series: seriesName, sort: sort, keeper: task)
        return task
    }

    func delete(at offsets: IndexSet) {
        let ids = Set(offsets.compactMap { tasks.indices.contains($0) ? tasks[$0].id : nil })
        deleteTasks(ids: ids)
    }

    /// 删除单个任务及其沙盒文件/文件夹（按任务对象，剧详情页左滑删除用）
    func remove(_ task: DownloadTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        delete(at: IndexSet(integer: index))
    }

    /// 删除整部剧：移除其全部任务条目与剧目录（剧详情页用户主动触发）
    func deleteSeries(_ seriesName: String) {
        deleteTasks(ids: Set(tasks.filter { $0.seriesName == seriesName }.map(\.id)))
    }

    /// 编辑模式批量删除：按 id 删任务与文件；进行中任务置 isCancelled 通知引擎中止；
    /// 随后清掉已无内容的剧目录壳（只剩空目录/残缺临时物）
    @discardableResult
    func deleteTasks(ids: Set<UUID>) -> Set<UUID> {
        let targets = tasks.filter { ids.contains($0.id) }
        var removed: [DownloadTask] = []
        var failures: [String] = []
        for task in targets {
            // 若核心刚完成而 UI 尚未收到终态，取消下载不应误删刚完成的成品。
            if task.state != .done, let result = DownloadEngine.finishedSnapshot(for: task),
               result.outputURL != nil {
                DownloadEngine.apply(result, to: task)
                continue
            }
            if !task.state.isFinished {
                task.isCancelled = true
                if runningIDs.contains(task.id) {
                    // 直到核心确认取消才摘任务，若提交已完成则如实显示成品。
                    pendingCancelIDs.insert(task.id)
                    continue
                }
            }
            if let url = task.outputURL {
                let target = task.isHLSFolder ? url.deletingLastPathComponent() : url
                do {
                    guard SDDownloadEngine.isInside(target, root: DownloadEngine.downloadsDir) else {
                        throw SDDownloadError.invalidOutputPath
                    }
                    try FileManager.default.removeItem(at: target)
                } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                    // 文件确实已不存在，可以清理对应记录。
                } catch {
                    failures.append(task.title + "：" + error.localizedDescription)
                    continue
                }
            }
            removed.append(task)
        }
        if !failures.isEmpty { deletionError = failures.joined(separator: "\n") }
        removeActions(for: removed)
        let affectedSeries = Set(removed.compactMap(\.seriesName))
        let removedIDs = Set(removed.map(\.id))
        tasks.removeAll { removedIDs.contains($0.id) }
        forgetSubscriptions(removedIDs)
        if !removedIDs.isEmpty { libraryRevision += 1 }
        pumpRuns()
        let fm = FileManager.default
        for series in affectedSeries {
            let dir = DownloadEngine.seriesDirectory(for: series)
            let remaining = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            let hasContent = remaining.contains {
                fm.fileExists(atPath: $0.appendingPathComponent("playlist.m3u8").path)
                    || ["mp4", "m4v", "mov"].contains($0.pathExtension.lowercased())
            }
            // 同剧还有进行中的任务时不删目录壳：任务还在 tempDir，剧目录此刻是空的，
            // 删了会与后台保存的 createDirectory/move 抢同一个路径。
            let hasActive = tasks.contains {
                sameSeries($0.seriesName, series) && !$0.state.isFinished
            }
            if !hasContent, !hasActive { try? fm.removeItem(at: dir) }
            reconcileDownloadedMirror(forSeries: series)
        }
        return removedIDs
    }

    func clearDeletionError() { deletionError = nil }

    /// 剧名可能在「接口原名」与「落盘安全化名」之间转换（`seriesName` 有 sanitize 版本），
    /// 比较同一部剧时统一走安全化结果。
    private func sameSeries(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return DownloadEngine.sanitizeTitle(lhs) == DownloadEngine.sanitizeTitle(rhs)
    }

    /// 删除操作后兜底清掉空的剧目录壳（只剩空目录时；有内容/散装文件不动）。
    func pruneEmptySeriesDirectory(named seriesName: String) {
        let dir = DownloadEngine.seriesDirectory(for: seriesName)
        let remaining = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        guard remaining.isEmpty else { return }
        let hasActive = tasks.contains {
            sameSeries($0.seriesName, seriesName) && !$0.state.isFinished
        }
        guard !hasActive else { return }
        try? FileManager.default.removeItem(at: dir)
        print("LIBRARY: 清理空剧目录 series=\(seriesName)")
    }

    /// 删除本剧指定集号的已下载内容：任务在册的走 deleteTasks（记录/文件/行为数据一次收口），
    /// 任务不在册但磁盘有完整目录的走「剧名 + 集号 → 下载目录」兜底，最后清空剧目录壳。
    /// 剧名比较走 sanitize（接口原名 vs 落盘安全化名），这是历史库条目删不掉的根因。
    @discardableResult
    func deleteDownloadedEpisodes(seriesName: String, sorts: Set<Int>) -> Int {
        guard !sorts.isEmpty else { return 0 }
        let targets = tasks.filter { task in
            sameSeries(task.seriesName, seriesName)
                && task.state == .done
                && (task.episodeSort.map(sorts.contains) ?? false)
        }
        let taskSorts = Set(targets.compactMap { $0.episodeSort })
        let ids = Set(targets.map(\.id))
        let removedIDs = deleteTasks(ids: ids)

        let folders = downloadedEpisodeFolders(forSeries: seriesName)
        let root = DownloadEngine.seriesDirectory(for: seriesName)
        var fallbackRemoved = 0
        for sort in sorts.subtracting(taskSorts) {
            guard let folder = folders[sort] else { continue }
            let folderURL = root.appendingPathComponent(folder, isDirectory: true)
            let playlist = folderURL.appendingPathComponent("playlist.m3u8")
            let identity = EpisodeActionsStore.identity(
                seriesName: seriesName, sort: sort, playlistURL: playlist)
            do {
                try FileManager.default.removeItem(at: folderURL)
            } catch {
                print("LIBRARY: 删除无任务目录 FAIL series=\(seriesName) sort=\(sort) error=\(error.localizedDescription)")
                continue
            }
            EpisodeActionsStore.removeActions(for: identity)
            fallbackRemoved += 1
        }
        pruneEmptySeriesDirectory(named: seriesName)
        reconcileDownloadedMirror(forSeries: seriesName)
        print("LIBRARY: 删除已下载 series=\(seriesName) taskSorts=\(taskSorts.sorted()) "
              + "fallback=\(fallbackRemoved)")
        if fallbackRemoved > 0 { libraryRevision += 1 }
        return Set(targets.filter { removedIDs.contains($0.id) }.compactMap(\.episodeSort)).count + fallbackRemoved
    }

    /// 删除/收编后刷新 SQLite 的下载镜像（Profile「已下完」读它）。
    /// 磁盘是唯一真相：按现状重算该剧的 集号→目录名 并整集刷新，不再让镜像比磁盘旧。
    private func reconcileDownloadedMirror(forSeries series: String?) {
        guard let series, !series.isEmpty else { return }
        let folders = downloadedEpisodeFolders(forSeries: series)
        DramaCache.reconcileDownloaded(seriesName: series, folders: folders)
    }

    /// 启动清理：把 StaleDownloadService 给的候选映射到任务，统一走 deleteTasks 删除。
    /// Service 只产候选、Manager 只管删除，文件 / tasks / 行为数据三处一次收口。
    /// 只删 .done 且有对应任务的集；没有任务在册的残留目录不碰，避免误删用户的散装文件。
    func removeStaleDownloads(_ candidates: [StaleDownloadService.Candidate]) {
        guard !candidates.isEmpty else { return }
        // 启动清理等待首次磁盘快照，不能因异步扫描尚未结束就漏掉候选。
        if !libraryLoaded || libraryScanRunning {
            pendingStaleCandidates.append(contentsOf: candidates)
            return
        }
        var ids = Set<UUID>()
        var sizeByID: [UUID: Int64] = [:]
        for candidate in candidates {
            guard candidate.stillMatchesFile(),
                  candidate.stillEligible(olderThanDays: DownloadRetentionPreferences().days) else { continue }
            let path = candidate.folderURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard let task = tasks.first(where: {
                $0.outputURL?.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == path
            }), task.state == .done else {
                print("LIBRARY: 启动清理 SKIP reason=noDoneTask \(candidate.seriesName)/第\(candidate.sort)集")
                continue
            }
            ids.insert(task.id)
            sizeByID[task.id] = candidate.bytes
        }
        guard !ids.isEmpty else { return }
        let removed = deleteTasks(ids: ids)
        let freed = removed.reduce(Int64(0)) { $0 + (sizeByID[$1] ?? 0) }
        if !removed.isEmpty {
            cleanupSummary = "最近自动清理：\(removed.count) 集 · 释放 \(DiskUsageService.formatted(freed))"
            UserDefaults.standard.set(cleanupSummary, forKey: "sd.lastCleanupSummary")
        }
        print("LIBRARY: 启动清理从未播放旧集 removed=\(removed.count) freed=\(DiskUsageService.formatted(freed)) "
              + "series=\(Set(candidates.map(\.seriesName)).prefix(3))")
    }

    /// 选集面板「已下载」检测：文件系统就是账本（不引入数据库）。
    /// 剧目录下含 playlist.m3u8 的子目录算已下载，集号从目录名（第NN集[ (n) ]）解析；
    /// 残缺目录（无 playlist.m3u8，下载中断产物）不算已下载，可重下。
    func downloadedEpisodeSorts(forSeries rawSeriesName: String) -> Set<Int> {
        Set(downloadedEpisodeFolders(forSeries: rawSeriesName).keys)
    }

    /// 剧目录下 已下载集号 -> 集目录名（含防覆盖后缀），供缓存对账与播放定位。
    /// 去重规则只在核心 `SDEpisodeIndex` 一处（无后缀优先，其次最新）。
    func downloadedEpisodeFolders(forSeries rawSeriesName: String) -> [Int: String] {
        let index = SDEpisodeIndex.scan(seriesName: rawSeriesName)
        for dup in index.duplicates {
            print("LIBRARY: 同集多目录 series=\(rawSeriesName) sort=\(dup.sort) "
                  + "pick=\(dup.kept) dropped=\(dup.dropped)")
        }
        return index.folderNamesBySort
    }

    /// 同一集有多个目录时的优先规则：**无后缀的「第NN集」优先**，都带后缀则取最新创建的一份。
    /// 列表扫描（loadLibrary）与播放定位（downloadedEpisodeFolders）必须共用这一条规则，
    /// 否则同一条目在列表与播放里会落到两份不同的目录上。
    static func preferredEpisodeFolder(_ urls: [URL], sort: Int) -> URL? {
        guard urls.count > 1 else { return urls.first }
        let base = String(format: "第%02d集", sort)
        if let exact = urls.first(where: { $0.lastPathComponent == base }) { return exact }
        func stamp(_ url: URL) -> Date {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return values?.creationDate ?? values?.contentModificationDate ?? .distantPast
        }
        return urls.max { stamp($0) < stamp($1) }
    }

    /// 旧版散装下载收编：把顶层「标题含剧名+第N集」的旧文件夹搬进 Downloads/<剧名>/第NN集/。
    /// 只搬不删（move/rename，数据不丢）；搬完后正常两级扫描即可识别为已下载集。
    /// 在选集面板拿到剧名后调用，幂等：搬过一次后不再有匹配项。
    private static func collectLegacyEpisodes(forSeries rawSeriesName: String) {
        let fm = FileManager.default
        let seriesDir = DownloadEngine.seriesDirectory(for: rawSeriesName)
        guard let normalized = DownloadEngine.sanitizeTitle(rawSeriesName),
              let entries = try? fm.contentsOfDirectory(at: DownloadEngine.downloadsDir,
                                                        includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for entry in entries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory,
                  entry.lastPathComponent != seriesDir.lastPathComponent,
                  fm.fileExists(atPath: entry.appendingPathComponent("playlist.m3u8").path),
                  let sort = Self.legacyEpisodeSort(folderName: entry.lastPathComponent,
                                                    seriesName: normalized) else { continue }
            do {
                try fm.createDirectory(at: seriesDir, withIntermediateDirectories: true)
                let base = String(format: "第%02d集", sort)
                let name = DownloadEngine.uniqueFolderName(base: base, in: seriesDir)
                try fm.moveItem(at: entry, to: seriesDir.appendingPathComponent(name, isDirectory: true))
                print("LIBRARY: 收编旧下载 \(entry.lastPathComponent) -> \(name)")
            } catch {
                print("LIBRARY: 收编失败 \(entry.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    func scanEpisodeFolders(forSeries name: String, collectLegacy: Bool = false,
                            completion: @escaping ([Int: String]) -> Void) {
        let revision = libraryRevision
        libraryScanQueue.async { [weak self] in
            if collectLegacy { Self.collectLegacyEpisodes(forSeries: name) }
            let folders = SDEpisodeIndex.scan(seriesName: name).folderNamesBySort
            DispatchQueue.main.async {
                guard let self else { return }
                if self.libraryRevision != revision {
                    self.scanEpisodeFolders(forSeries: name, completion: completion)
                    if collectLegacy { self.refreshLibrary() }
                    return
                }
                completion(folders)
                if collectLegacy { self.refreshLibrary() }
            }
        }
    }

    private static func libraryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        // Darwin's /var is /private/var; compare the two spellings without a filesystem call on main.
        return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }

    /// 重扫沙盒库（收编后调用，让下载页的剧集/散装分组立即反映磁盘现状）
    func refreshLibrary() {
        if libraryScanRunning { libraryScanPending = true; return }
        libraryScanRunning = true
        let revision = libraryRevision
        libraryScanQueue.async { [weak self] in
            let entries = Self.scanLibrary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.libraryScanRunning = false
                // 扫描期间有下载完成或删除，旧快照不得复活已删除文件。
                if self.libraryScanPending || self.libraryRevision != revision {
                    self.libraryScanPending = false
                    self.refreshLibrary()
                    return
                }
                guard let entries else { return } // 读取失败并不代表磁盘已空。
                let diskPaths = Set(entries.map { Self.libraryPath($0.url) })
                let live = self.tasks.filter { task in
                    guard !task.isFromLibrary else { return false }
                    // 会话内完成的任务也必须以这次磁盘快照为准，不能无限保留已被文件 App 删除的条目。
                    guard task.state == .done, let url = task.outputURL else { return true }
                    return diskPaths.contains(Self.libraryPath(url))
                }
                let livePaths = Set(live.compactMap {  $0.outputURL.map(Self.libraryPath) })
                let old = Dictionary(self.tasks.filter { $0.isFromLibrary }.compactMap { task in
                    task.outputURL.map { (Self.libraryPath($0), task) }
                }, uniquingKeysWith: { first, _ in first })
                let restored = entries.compactMap { entry -> DownloadTask? in
                    let path = Self.libraryPath(entry.url)
                    guard !livePaths.contains(path) else { return nil }
                    if let existing = old[path] { return existing }
                    let task = DownloadTask(url: "", title: entry.title, seriesName: entry.series,
                                            sort: entry.series == nil ? nil : Self.episodeSort(fromFolderName: entry.title))
                    task.state = .done
                    task.outputURL = entry.url
                    task.isHLSFolder = entry.isHLS
                    task.isFromLibrary = true
                    task.createdAt = entry.date ?? Date()
                    return task
                }
                let keepIDs = Set((live + restored).map(\.id))
                self.forgetSubscriptions(Set(self.tasks.filter { !keepIDs.contains($0.id) }.map(\.id)))
                self.tasks = live + restored
                self.libraryLoaded = true
                self.libraryRevision += 1
                let stale = self.pendingStaleCandidates
                self.pendingStaleCandidates.removeAll()
                self.removeStaleDownloads(stale)
            }
        }
    }

    /// 目录名 -> 集号：第01集 / 第01集(1)（重下防覆盖后缀）；不匹配返回 nil
    /// 纯字符串解析、不碰任何 UI 状态，磁盘扫描（PlaybackQueueService）可直接复用
    /// 【player 模块隐性契约】PlaybackQueueService 磁盘槽位扫描依赖集号解析；
    /// 改命名规则或签名前必须同步评估 player/PlaybackQueueService 与 player/PlayerPreferences。
    static func episodeSort(fromFolderName name: String) -> Int? {
        guard name.hasPrefix("第") else { return nil }
        let body = name.dropFirst()
        guard let range = body.range(of: "集") else { return nil }
        let digits = body[..<range.lowerBound]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// 旧版散装文件夹名 -> 集号：要求含剧名且含「第N集」数字段（页面标题清理营销词后的形态，如 "剧名 第03集"）
    static func legacyEpisodeSort(folderName: String, seriesName: String) -> Int? {
        guard folderName.contains(seriesName) else { return nil }
        guard let start = folderName.range(of: "第")?.upperBound else { return nil }
        guard let end = folderName[start...].firstIndex(of: "集") else { return nil }
        let digits = folderName[start..<end]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// 启动时扫描沙盒（两级）:
    ///   Downloads/<标题>/playlist.m3u8      -> 散装条目
    ///   Downloads/<剧名>/<集>/playlist.m3u8 -> 剧目条目（seriesName = 剧目录名）
    ///   Downloads/*.mp4 等单文件            -> 散装条目
    private struct LibraryEntry: Sendable {
        let title: String
        let url: URL
        let series: String?
        let isHLS: Bool
        let date: Date?
    }

    // 文件系统扫描与排序全在后台，只将轻量快照交回主线程。
    private static func scanLibrary() -> [LibraryEntry]? {
        let fm = FileManager.default
        let dir = DownloadEngine.downloadsDir
        var result: [LibraryEntry] = []
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        func created(_ url: URL) -> Date? {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return values?.creationDate ?? values?.contentModificationDate
        }
        func appendHLS(_ folder: URL, series: String?) {
            let playlist = folder.appendingPathComponent("playlist.m3u8")
            guard fm.fileExists(atPath: playlist.path) else { return }
            result.append(LibraryEntry(title: folder.lastPathComponent, url: playlist, series: series,
                                       isHLS: true, date: created(folder)))
        }
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            guard SDDownloadEngine.isInside(entry, root: dir) else { continue }
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if fm.fileExists(atPath: entry.appendingPathComponent("playlist.m3u8").path) {
                    appendHLS(entry, series: nil)
                } else {
                    let index = SDEpisodeIndex.scan(seriesDirectory: entry)
                    let kept = index.bySort.values.map(\.folderURL)
                        .sorted { $0.lastPathComponent < $1.lastPathComponent } + index.unparsed
                    for folder in kept where SDDownloadEngine.isInside(folder, root: dir) {
                        appendHLS(folder, series: entry.lastPathComponent)
                    }
                }
            } else if ["mp4", "m4v", "mov"].contains(entry.pathExtension.lowercased()) {
                result.append(LibraryEntry(title: entry.deletingPathExtension().lastPathComponent, url: entry,
                                           series: nil, isHLS: false, date: created(entry)))
            }
        }
        return result
    }

}

// MARK: - 下载核心（Swift 版 M3U8Downloader）

/// 流程: 解析 m3u8(多级选流) -> 预取 AES 密钥 -> 并发切片下载+解密(逐个落盘)
///       -> 保存为本地 HLS 文件夹(重写播放列表, 去掉 KEY 行)。
/// 播放走内置本地 HTTP 服务 + AVPlayer 原生 HLS（AVFoundation 无法播裸 TS，也无法直接播文件版 m3u8）。
/// 任一切片重试后仍失败则整个任务失败（不做缺洞合并）。
/// 把 iOS 的 WebKit 兜底通道接成核心取数接口（核心只认同步 `fetchData`）。
/// 只在 URLSession 连接层失败时被核心调用（见 `SDURLSessionFetcher.fallback`）。
final class WebKitFetchAdapter: SDFetching {
    private let cancelled: @Sendable () -> Bool
    init(cancelled: @escaping @Sendable () -> Bool = { false }) { self.cancelled = cancelled }
    func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
        let range = byteRange.map { DownloadEngine.ByteRange(length: $0.length, offset: $0.offset) }
        return try WebKitFetcher.shared.fetch(url: url, byteRange: range, isCancelled: cancelled)
    }
}

final class DownloadEngine {
    /// 【player 模块隐性契约】player/PlayerPreferences 用它换算点赞/收藏的相对路径 key
    static var downloadsDir: URL {
        // 冒烟测试可用环境变量重定向输出目录，避免写入用户目录
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    /// 剧目录：选集下载落盘与「已下载」检测共用同一命名规则（sanitize 后的剧名）
    /// 【player 模块隐性契约】PlaybackQueueService.buildSlots 靠它定位剧目录扫描已下载集；
    /// 改命名规则或签名前必须同步评估 player/PlaybackQueueService。
    static func seriesDirectory(for rawSeriesName: String) -> URL {
        downloadsDir.appendingPathComponent(sanitizeTitle(rawSeriesName) ?? "download", isDirectory: true)
    }

    // MARK: 主流程

    /// 同步管线（GCD 版）：入口可在任意线程，内部派到后台工作线程执行，
    /// completion 在管线线程触发。网络/解密全部阻塞式（信号量等回调），
    /// 管线只允许跑在后台线程——主线程 wait 会死锁（见 httpData 注释）。
    /// 线程账：每任务 1 条管线线程 + 每批最多 6 条切片线程；2 集并发峰值 14 条，
    /// 远低于 GCD 线程池上限，不会线程爆炸。
    /// 下载管线走共享核心：布局用 iOS 的「剧名/第NN集」，取数用 URLSession + WebKit 兜底。
    /// completion 在任务结束（成功/失败）后回主线程——多集调度依赖它接力。
    func run(task: DownloadTask, completion: @escaping () -> Void) {
        let input = SDDownloadTask(url: task.url, title: task.title,
                                   seriesName: task.seriesName,
                                   episodeSort: task.episodeSort)
        let fetcher = SDURLSessionFetcher()
        let cancellation = task.cancellation
        fetcher.fallback = WebKitFetchAdapter(cancelled: { cancellation.value })
        fetcher.isCancelled = { cancellation.value }
        let engine = SDDownloadEngine(fetcher: fetcher, layout: Self.iosLayout)
        task.coreEngine = engine
        engine.run(
            task: input,
            taskID: task.id.uuidString,
            isCancelled: { cancellation.value },
            onStatus: { snapshot in
                Self.progressRelay.submit(snapshot, key: task.id, progress: snapshot.state == .downloading && snapshot.current > 0) {
                    Self.apply($0, to: task)
                }
            },
            completion: {
                DispatchQueue.main.async { task.coreEngine = nil; completion() }
            })
    }

    // MARK: 核心引擎（全 App 共用一个：切片全局预算在核心里）

    /// iOS 落盘布局：`Downloads/<剧名>/<第NN集>/`；散装仍是 `Downloads/<标题>/`。
    /// 与历史目录、`DownloadManager.downloadedEpisodeSorts`、播放队列扫描保持完全一致。
    static let iosLayout = SDDownloadLayout(
        parentDirectory: { task, root in
            guard let series = task.seriesName else { return root }
            return root.appendingPathComponent(SDDownloadEngine.sanitizeTitle(series) ?? "download",
                                               isDirectory: true)
        },
        folderBase: { task in SDDownloadEngine.sanitizeTitle(task.title) ?? "download" })

    /// 共享全局切片预算；每任务独立 fetcher 和引擎以传递取消信号。
    private static let progressRelay = SDProgressRelay<UUID, SDTaskSnapshot>()
    static func finishedSnapshot(for task: DownloadTask) -> SDTaskSnapshot? {
        guard let snapshot = task.coreEngine?.downloadStatus(taskID: task.id.uuidString),
              snapshot.state.isFinished else { return nil }
        return snapshot
    }

    /// 核心状态快照 → iOS 任务状态（回主线程后调用）
    static func apply(_ snapshot: SDTaskSnapshot, to task: DownloadTask) {
        // 被移除的任务不再重新进入 UI；已落位的结果由核心取消检查负责。
        if task.isCancelled && !snapshot.state.isFinished { return }
        switch snapshot.state {
        case .waiting:
            task.state = .waiting
        case .parsing:
            task.state = .parsing
        case .downloading:
            if task.state != .downloading { task.state = .downloading }
            if task.current != snapshot.current { task.current = snapshot.current }
            if task.total != snapshot.total { task.total = snapshot.total }
        case .saving:
            task.state = .saving
        case .done:
            task.outputURL = snapshot.outputURL
            task.isHLSFolder = snapshot.isHLSFolder
            task.state = .done
        case .failed(let message):
            task.state = .failed(Self.friendlyFailure(message))
        }
        print("DL[\(task.title)]: \(task.state) \(task.current)/\(task.total)")
    }

    /// 连接层失败补一句可操作提示（蜂窝网络下 CDN 会按 SNI 掐连接，网页内视频同样卡住）
    private static func friendlyFailure(_ message: String) -> String {
        let connectionLike = ["TLS", "网络", "连接", "timed out", "offline", "network"]
            .contains { message.localizedCaseInsensitiveContains($0) }
        guard connectionLike else { return message }
        return message + "；当前网络无法连接该视频源（蜂窝网络下常见，网页内视频也会同样卡住），请换 WiFi 或开启 VPN 后重试"
    }

    // MARK: 请求头 / 区间

    /// 部分视频资源站点的 WAF 会拦截非浏览器请求：默认 URLSession 头会被 RST 并报成
    /// “A TLS error caused the secure connection to fail.”（-1200）。
    /// 实测同一 TLS 栈换浏览器请求头即可通过，所有请求统一伪装成 Safari。
    static let browserHeaders: [(String, String)] = [
        ("User-Agent",
         "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 "
         + "(KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"),
        ("Accept", "*/*"),
        ("Accept-Language", "zh-CN,zh;q=0.9"),
    ]

    /// HTTP Range 请求（WebKit 兜底通道用；核心内部用自己的 `SDByteRange`）
    struct ByteRange {
        var length: Int
        var offset: Int?
    }

    // MARK: 文件名

    /// 去掉浏览器标题里的站点后缀与营销词（如 "某剧 第1集在线观看 - 某站" -> "某剧 第1集"）
    static func cleanTitle(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 末尾 " - 站点名" / " | 站点名"：尾部不含数字（集数）时视为站名丢弃
        if let range = text.range(of: #"\s*[-–—|｜]\s*[^-–—|｜]{1,20}$"#, options: .regularExpression) {
            let tail = String(text[range])
            if tail.rangeOfCharacter(from: .decimalDigits) == nil {
                text.removeSubrange(range)
            }
        }
        // 常见营销词
        for word in ["免费在线观看", "在线观看", "高清在线", "免费播放"] {
            text = text.replacingOccurrences(of: word, with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func timestampName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    static func uniqueFolderName(base: String, in dir: URL) -> String {
        var candidate = base
        var counter = 1
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = "\(base)(\(counter))"
            counter += 1
        }
        return candidate
    }

    static func sanitizeTitle(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned = cleanTitle(raw)
        guard !cleaned.isEmpty else { return nil }
        let scalars = cleaned.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || "._- ".unicodeScalars.contains($0)
        }
        var text = String(String.UnicodeScalarView(scalars))
            .replacingOccurrences(of: " ", with: "_")
        // 压缩清理后残留的分隔符（"标题_-_" -> "标题"）
        text = text.replacingOccurrences(of: #"[_\-]{2,}"#, with: "_", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if text.count > 80 { text = String(text.prefix(80)) }
        return text.isEmpty ? nil : text
    }


}
