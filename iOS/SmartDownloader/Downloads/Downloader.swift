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
    /// 用户删除进行中任务时置位，引擎在切片间隙/保存前检查，避免删了还继续落盘产生幽灵文件。
    /// 主线程（删除路径）写、后台下载管线读，必须同步：此前是裸 Bool，属于跨线程数据竞争，
    /// 可能读到旧值导致删除后仍落盘。用锁包住读写（不挂 @Published：UI 不绑定这个标志）。
    private let cancelLock = NSLock()
    private var cancelledFlag = false
    var isCancelled: Bool {
        get {
            cancelLock.lock()
            defer { cancelLock.unlock() }
            return cancelledFlag
        }
        set {
            cancelLock.lock()
            cancelledFlag = newValue
            cancelLock.unlock()
        }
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
    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var foundURLs: [String] = []
    /// 转发每个任务的状态变化，驱动下载页分区实时重算（否则完成任务要重启才换区）
    private var stateCancellables: Set<AnyCancellable> = []
    /// 同集去重的待处理队列（审查 P1-⑧：旧布尔合批标记在同 runloop 两个 done 时
    /// 会把第二个的去重请求整个丢弃——AGENTS 24 的「并列两条同名」窄窗口就此复现）。
    /// 队列与排水标志只在主线程访问（observeTaskState 的 sink 已 receive(on: main)）。
    private var pendingPrunes: [(series: String, sort: Int, keeper: DownloadTask)] = []
    private var pruneDraining = false

    init() { loadLibrary() }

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
        task.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                // 落盘成功 → 同一集的旧记录（失败尝试 / 重下前扫进来的历史条目）摘掉。
                // 放在下一个 runloop：在 objectWillChange 里改 tasks 会嵌套发布。
                guard case .done = task.state, let series = task.seriesName,
                      let sort = task.episodeSort else { return }
                // 入队 + 排水（审查 P1-⑧）：同 runloop 后到的 done 也在队列里，
                // 排水循环会把它一并处理，不再像布尔标记那样直接丢弃
                self.pendingPrunes.append((series, sort, task))
                guard !self.pruneDraining else { return }
                self.pruneDraining = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.drainPrunes()
                }
            }
            .store(in: &stateCancellables)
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
        print("LIBRARY: 同集去重 series=\(series) sort=\(sort) "
              + "keep=\(keeper.title)(\(keeper.state)) drop=\(doomed.map(\.title))")
    }

    /// 启动已登记任务；onFinish 在任务结束（成功/失败）后于主线程回调（多集调度依赖它接力）
    func run(_ task: DownloadTask, onFinish: (() -> Void)? = nil) {
        DownloadEngine().run(task: task) {
            DispatchQueue.main.async { onFinish?() }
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
        let doomed = offsets.map { tasks[$0] }
        for task in doomed {
            if task.state != .done { task.isCancelled = true }
            if let url = task.outputURL {
                // HLS 条目删除整个文件夹，文件条目删除文件
                let target = task.isHLSFolder ? url.deletingLastPathComponent() : url
                try? FileManager.default.removeItem(at: target)
            }
        }
        removeActions(for: doomed)
        let affectedSeries = Set(doomed.compactMap(\.seriesName))
        for index in offsets.sorted(by: >) where index < tasks.count {
            tasks.remove(at: index)
        }
        affectedSeries.forEach { reconcileDownloadedMirror(forSeries: $0) }
    }

    /// 删除单个任务及其沙盒文件/文件夹（按任务对象，剧详情页左滑删除用）
    func remove(_ task: DownloadTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        delete(at: IndexSet(integer: index))
    }

    /// 删除整部剧：移除其全部任务条目与剧目录（剧详情页用户主动触发）
    func deleteSeries(_ seriesName: String) {
        let members = tasks.filter { $0.seriesName == seriesName }
        for task in members where task.state != .done { task.isCancelled = true }
        let dirs = Set(members.compactMap { task -> URL? in
            guard let playlist = task.outputURL else { return nil }
            // playlist 位于 .../<剧名>/<集>/playlist.m3u8
            return playlist.deletingLastPathComponent().deletingLastPathComponent()
        })
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        removeActions(for: members)
        tasks.removeAll { $0.seriesName == seriesName }
        reconcileDownloadedMirror(forSeries: seriesName)
    }

    /// 编辑模式批量删除：按 id 删任务与文件；进行中任务置 isCancelled 通知引擎中止；
    /// 随后清掉已无内容的剧目录壳（只剩空目录/残缺临时物）
    func deleteTasks(ids: Set<UUID>) {
        let targets = tasks.filter { ids.contains($0.id) }
        for task in targets {
            if task.state != .done { task.isCancelled = true }
            if let url = task.outputURL {
                let target = task.isHLSFolder ? url.deletingLastPathComponent() : url
                try? FileManager.default.removeItem(at: target)
            }
        }
        removeActions(for: targets)
        let affectedSeries = Set(targets.compactMap(\.seriesName))
        tasks.removeAll { ids.contains($0.id) }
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
    }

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
        if !ids.isEmpty { deleteTasks(ids: ids) }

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
        return taskSorts.count + fallbackRemoved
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
        var ids = Set<UUID>()
        var freed: Int64 = 0
        for candidate in candidates {
            let path = candidate.folderURL.standardizedFileURL.path
            guard let task = tasks.first(where: {
                $0.outputURL?.deletingLastPathComponent().standardizedFileURL.path == path
            }), task.state == .done else {
                print("LIBRARY: 启动清理 SKIP reason=noDoneTask \(candidate.seriesName)/第\(candidate.sort)集")
                continue
            }
            ids.insert(task.id)
            freed += candidate.bytes
        }
        guard !ids.isEmpty else { return }
        deleteTasks(ids: ids)
        print("LIBRARY: 启动清理从未播放旧集 removed=\(ids.count) freed=\(DiskUsageService.formatted(freed)) "
              + "series=\(Set(candidates.map(\.seriesName)).prefix(3))")
    }

    /// 选集面板「已下载」检测：文件系统就是账本（不引入数据库）。
    /// 剧目录下含 playlist.m3u8 的子目录算已下载，集号从目录名（第NN集[ (n) ]）解析；
    /// 残缺目录（无 playlist.m3u8，下载中断产物）不算已下载，可重下。
    func downloadedEpisodeSorts(forSeries rawSeriesName: String) -> Set<Int> {
        Set(downloadedEpisodeFolders(forSeries: rawSeriesName).keys)
    }

    /// 剧目录下 已下载集号 -> 集目录名（含防覆盖后缀），供缓存对账与播放定位
    func downloadedEpisodeFolders(forSeries rawSeriesName: String) -> [Int: String] {
        let fm = FileManager.default
        let seriesDir = DownloadEngine.seriesDirectory(for: rawSeriesName)
        guard let subs = try? fm.contentsOfDirectory(at: seriesDir, includingPropertiesForKeys: nil) else { return [:] }
        // 同一集号可能有多个目录（历史重下留下的后缀目录）：按与本剧列表扫描同一条规则取一份，
        // 否则「列表显示的那条」与「播放实际打开的那份」会各自随机命中一个（点 A 播 B）
        var bySort: [Int: [URL]] = [:]
        for sub in subs {
            guard fm.fileExists(atPath: sub.appendingPathComponent("playlist.m3u8").path) else { continue }
            guard let sort = Self.episodeSort(fromFolderName: sub.lastPathComponent) else { continue }
            bySort[sort, default: []].append(sub)
        }
        var map: [Int: String] = [:]
        for (sort, urls) in bySort {
            guard let pick = Self.preferredEpisodeFolder(urls, sort: sort) else { continue }
            map[sort] = pick.lastPathComponent
            if urls.count > 1 {
                print("LIBRARY: 同集多目录 series=\(rawSeriesName) sort=\(sort) "
                      + "pick=\(pick.lastPathComponent) all=\(urls.map(\.lastPathComponent))")
            }
        }
        return map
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
    func collectLegacyEpisodes(forSeries rawSeriesName: String) {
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

    /// 重扫沙盒库（收编后调用，让下载页的剧集/散装分组立即反映磁盘现状）
    func refreshLibrary() {
        tasks.removeAll { $0.isFromLibrary }
        loadLibrary()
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
    private func loadLibrary() {
        let fm = FileManager.default
        let dir = DownloadEngine.downloadsDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        /// 历史条目没有元数据，用文件/目录的创建时间还原排序依据（缺失则退回修改时间）
        func fileCreatedAt(_ url: URL) -> Date? {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return values?.creationDate ?? values?.contentModificationDate
        }
        func makeHLSTask(title: String, playlist: URL, series: String?) -> DownloadTask {
            let task = DownloadTask(url: "", title: title, seriesName: series,
                                    sort: series == nil ? nil : Self.episodeSort(fromFolderName: title))
            task.state = .done
            task.outputURL = playlist
            task.isHLSFolder = true
            task.isFromLibrary = true
            // 目录的创建时间比 playlist.m3u8（下载结束才写）更接近任务创建时刻
            if let date = fileCreatedAt(playlist.deletingLastPathComponent()) { task.createdAt = date }
            return task
        }
        /// 同一份 playlist 可能已经由本次会话的任务占位（刚下完 / 正在下）：
        /// `refreshLibrary` 只清 `isFromLibrary`，会话任务还在，再扫一遍就会补一条同名记录
        let livePaths = Set(tasks.map { $0.outputURL?.standardizedFileURL.path }.compactMap { $0 })
        func alreadyRegistered(_ playlist: URL) -> Bool {
            livePaths.contains(playlist.standardizedFileURL.path)
        }
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                let playlist = entry.appendingPathComponent("playlist.m3u8")
                if fm.fileExists(atPath: playlist.path) {
                    // 散装 HLS 条目
                    guard !alreadyRegistered(playlist) else { continue }
                    tasks.append(makeHLSTask(title: entry.lastPathComponent, playlist: playlist, series: nil))
                    continue
                }
                // 剧目录：其下每个含 playlist.m3u8 的子目录算一集
                guard let subs = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) else { continue }
                let playlists = subs
                    .filter { fm.fileExists(atPath: $0.appendingPathComponent("playlist.m3u8").path) }
                    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                // 同一集号可能残留多个目录（历史重下留下的「第01集(1)」/「第01集」）：
                // 每个集号只列一份，规则与 downloadedEpisodeFolders 同源，
                // 否则列表出现两条同名、点哪条都落到同一份，看起来就是「只有一集能播」。
                var bySort: [Int: URL] = [:]
                var unparsed: [URL] = []
                for sub in playlists {
                    guard let sort = Self.episodeSort(fromFolderName: sub.lastPathComponent) else {
                        unparsed.append(sub)
                        continue
                    }
                    if let existing = bySort[sort] {
                        let keep = Self.preferredEpisodeFolder([existing, sub], sort: sort) ?? existing
                        let dropped = keep == existing ? sub : existing
                        bySort[sort] = keep
                        print("LIBRARY: 同集目录去重 series=\(entry.lastPathComponent) sort=\(sort) "
                              + "keep=\(keep.lastPathComponent) drop=\(dropped.lastPathComponent)")
                    } else {
                        bySort[sort] = sub
                    }
                }
                let kept = bySort.values.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) + unparsed
                for ep in kept {
                    let epPlaylist = ep.appendingPathComponent("playlist.m3u8")
                    guard !alreadyRegistered(epPlaylist) else { continue }
                    tasks.append(makeHLSTask(title: ep.lastPathComponent,
                                             playlist: epPlaylist,
                                             series: entry.lastPathComponent))
                }
            } else if ["mp4", "m4v", "mov"].contains(entry.pathExtension.lowercased()) {
                guard !alreadyRegistered(entry) else { continue }
                let task = DownloadTask(url: "", title: entry.deletingPathExtension().lastPathComponent)
                task.state = .done
                task.outputURL = entry
                task.isFromLibrary = true
                if let date = fileCreatedAt(entry) { task.createdAt = date }
                tasks.append(task)
            }
        }
    }
}

// MARK: - 下载核心（Swift 版 M3U8Downloader）

/// 流程: 解析 m3u8(多级选流) -> 预取 AES 密钥 -> 并发切片下载+解密(逐个落盘)
///       -> 保存为本地 HLS 文件夹(重写播放列表, 去掉 KEY 行)。
/// 播放走内置本地 HTTP 服务 + AVPlayer 原生 HLS（AVFoundation 无法播裸 TS，也无法直接播文件版 m3u8）。
/// 任一切片重试后仍失败则整个任务失败（不做缺洞合并）。
final class DownloadEngine {
    static let maxConcurrency = 6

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
        downloadsDir.appendingPathComponent(sanitizeTitle(rawSeriesName) ?? rawSeriesName, isDirectory: true)
    }

    // MARK: 主流程

    /// 同步管线（GCD 版）：入口可在任意线程，内部派到后台工作线程执行，
    /// completion 在管线线程触发。网络/解密全部阻塞式（信号量等回调），
    /// 管线只允许跑在后台线程——主线程 wait 会死锁（见 httpData 注释）。
    /// 线程账：每任务 1 条管线线程 + 每批最多 6 条切片线程；2 集并发峰值 14 条，
    /// 远低于 GCD 线程池上限，不会线程爆炸。
    func run(task: DownloadTask, completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.perform(task: task)
            completion()
        }
    }

    private func perform(task: DownloadTask) {
        setTask(task) { $0.state = .parsing }
        do {
            guard let startURL = URL(string: task.url), startURL.scheme != nil else {
                throw DownloadError.notMediaPlaylist
            }

            var playlistURL = startURL
            var text = try Self.fetchText(playlistURL)

            // 多级播放列表：逐层选最高带宽子列表（最多 3 层）
            for _ in 0..<3 {
                if let best = Self.bestVariantURI(in: text) {
                    playlistURL = URL(string: best, relativeTo: playlistURL)?.absoluteURL ?? playlistURL
                    text = try Self.fetchText(playlistURL)
                } else {
                    break
                }
            }

            let playlist = try Self.parseMediaPlaylist(text: text, base: playlistURL)
            guard !playlist.segments.isEmpty else { throw DownloadError.emptySegments }

            setTask(task) {
                $0.total = playlist.segments.count
                $0.state = .downloading
            }

            // 预取解密密钥（整个播放列表通常共用一把）
            var keys: [String: Data] = [:]
            for keyString in playlist.keyURLs {
                guard let keyURL = URL(string: keyString) else { continue }
                keys[keyString] = try Self.fetchData(keyURL)
            }

            // fMP4 初始化段 (EXT-X-MAP)
            var initData: Data?
            if let mapURL = playlist.initURL {
                initData = try Self.fetchData(mapURL)
            }

            // 切片先落盘到临时目录，避免长视频内存峰值
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("dl_" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let segments = playlist.segments
            var finished = 0
            while finished < segments.count {
                if task.isCancelled { throw DownloadError.cancelled }
                let end = min(finished + Self.maxConcurrency, segments.count)
                // 一批 6 切片并发（DispatchGroup 替代 withThrowingTaskGroup）：
                // 任一切片失败记录首个错误，整批等完后抛出（不做缺洞合并）
                let group = DispatchGroup()
                let errorLock = NSLock()
                var batchError: Error?
                for index in finished..<end {
                    let segment = segments[index]
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { group.leave() }
                        do {
                            try Self.processSegment(segment, index: index,
                                                    tempDir: tempDir, keys: keys)
                        } catch {
                            errorLock.lock()
                            if batchError == nil { batchError = error }
                            errorLock.unlock()
                        }
                    }
                }
                group.wait()
                if let batchError { throw batchError }
                finished = end
                let done = finished
                setTask(task) { $0.current = done }
            }

            // ---- 保存为本地 HLS 文件夹 ----
            if task.isCancelled { throw DownloadError.cancelled }
            setTask(task) { $0.state = .saving }
            let isTS = Self.isTSStream(tempDir: tempDir, hasInit: initData != nil)

            // 选集下载落到 Downloads/<剧名>/<集>/，散装仍是 Downloads/<标题>/
            let parentDir = task.seriesName.map { Self.seriesDirectory(for: $0) } ?? Self.downloadsDir
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            // 重下同一集 = 替换旧目录，不生成「第01集(1)」：
            // 同集两个目录会让剧详情页并列两条同名记录，而播放只能落到其中一份
            // （用户实报「两个同名文件，但只有一个可以播」）。切片此时已全部落在
            // tempDir，替换窗口只有移动文件那几毫秒。
            if task.seriesName != nil, let sort = task.episodeSort {
                let siblings = (try? FileManager.default.contentsOfDirectory(
                    at: parentDir, includingPropertiesForKeys: nil)) ?? []
                for sibling in siblings
                where DownloadManager.episodeSort(fromFolderName: sibling.lastPathComponent) == sort {
                    try? FileManager.default.removeItem(at: sibling)
                    print("DL[\(task.title)]: 替换同集旧目录 \(sibling.lastPathComponent)")
                }
            }
            let folderName = Self.uniqueFolderName(base: task.title, in: parentDir)
            let folder = parentDir.appendingPathComponent(folderName, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let ext = isTS ? "ts" : "m4s"
            for index in 0..<segments.count {
                let source = tempDir.appendingPathComponent(Self.tempSegName(index))
                let destination = folder.appendingPathComponent(Self.finalSegName(index, ext: ext))
                try FileManager.default.moveItem(at: source, to: destination)
            }
            if !isTS, let initData {
                try initData.write(to: folder.appendingPathComponent("init.mp4"))
            }
            let playlistText = Self.buildLocalPlaylist(segments: segments, isTS: isTS)
            let playlistURL2 = folder.appendingPathComponent("playlist.m3u8")
            try playlistText.write(to: playlistURL2, atomically: true, encoding: .utf8)

            setTask(task) {
                $0.state = .done
                $0.outputURL = playlistURL2
                $0.isHLSFolder = true
            }
        } catch {
            var message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if let host = URL(string: task.url)?.host { message += " (\(host))" }
            // 连接层失败几乎必然是网络路径被 CDN/WAF 拦截（蜂窝网络下常见），
            // 此时网页内视频同样播不出来，客户端无解，给出可操作提示
            if Self.isConnectionLevelError(error) {
                message += "；当前网络无法连接该视频源（蜂窝网络下常见，网页内视频也会同样卡住），请换 WiFi 或开启 VPN 后重试"
            }
            setTask(task) { $0.state = .failed(message) }
        }
    }

    /// 状态回写统一回主线程（DownloadTask 是 UI 绑定对象）；
    /// main.async 不等待，管线线程不会被主线程卡住
    private func setTask(_ task: DownloadTask, _ mutate: @escaping (DownloadTask) -> Void) {
        DispatchQueue.main.async {
            mutate(task)
            // print 到 stdout：Xcode 控制台 / devicectl --console 可见，便于真机日志定位
            print("DL[\(task.title)]: \(task.state) \(task.current)/\(task.total)")
        }
    }

    // MARK: 网络会话（个人使用：信任所有证书，允许自签名/过期证书站点）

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

    final class TrustAllSessionDelegate: NSObject, URLSessionDelegate {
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

    private enum SharedSession {
        static let session: URLSession = {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600
            return URLSession(configuration: config, delegate: TrustAllSessionDelegate(), delegateQueue: nil)
        }()
    }

    // MARK: WebKit 兜底（WAF 按 TLS 指纹掐 URLSession 连接时降级，成功后 sticky）

    /// 冒烟测试强制走 WebKit 通道（验证兜底链路用）
    static let forceWebKit = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_FORCE_WEBKIT"] == "1"
    /// 一旦 WebKit 兜底成功即置位，后续请求跳过注定失败的 URLSession
    /// （工作线程间共享的标志位，良性竞争，不加锁）
    static var preferWebKit = false

    /// 连接层错误：WAF TLS 指纹拦截的典型表现（握手被 RST / 无法建连），值得降级
    private static func isConnectionLevelError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .secureConnectionFailed, .networkConnectionLost, .timedOut,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private static func fetchViaWebKit(_ url: URL, byteRange: ByteRange?) throws -> Data {
        try WebKitFetcher.shared.fetch(url: url, byteRange: byteRange)
    }

    /// URLSession 同步桥：dataTask + 信号量。只允许在后台工作线程调用——
    /// completion 在 URLSession 自有队列回调，主线程 wait 会死锁。
    /// 35s 超时兜底（略大于 request 的 30s），超时 cancel 任务并抛 URLError.timedOut。
    private static func httpData(for request: URLRequest) throws -> (Data, URLResponse) {
        let semaphore = DispatchSemaphore(value: 0)
        // 结果箱：回调队列写、工作线程读，先后序由信号量建立
        var outcome: Result<(Data, URLResponse), Error>?
        let task = SharedSession.session.dataTask(with: request) { data, response, error in
            if let error {
                outcome = .failure(error)
            } else if let data, let response {
                outcome = .success((data, response))
            } else {
                outcome = .failure(URLError(.unknown))
            }
            semaphore.signal()
        }
        task.resume()
        guard semaphore.wait(timeout: .now() + 35) == .success, let result = outcome else {
            task.cancel()
            throw URLError(.timedOut)
        }
        return try result.get()
    }

    /// 同步阻塞下载（信号量等回调），只允许在后台工作线程调用。
    /// 重试/降级链：URLSession → IP 直连 → WebKit，成功后 sticky。
    static func fetchData(_ url: URL, retries: Int = 3, byteRange: ByteRange? = nil) throws -> Data {
        if forceWebKit || preferWebKit {
            return try fetchViaWebKit(url, byteRange: byteRange)
        }
        // 该域名已证实需 IP 直连（域名连接被网络侧 RST），直接走，省去每次必败的常规连接
        if let host = url.host, ipDirectContains(host),
           let data = try? fetchIPDirect(url, byteRange: byteRange) {
            return data
        }
        var lastError: Error = DownloadError.badStatus(-1)
        for attempt in 0...retries {
            do {
                let (request, expectedLength) = makeRequest(url: url, byteRange: byteRange)
                let (payload, response) = try httpData(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw DownloadError.badStatus(http.statusCode)
                }
                return try trimToRange(payload, expected: expectedLength)
            } catch {
                lastError = error
                if isConnectionLevelError(error) {
                    print("DL[\(url.host ?? "")]: URLSession 连接层错误(\(error.localizedDescription))")
                    // 先试 IP 直连（域名 SNI 被网络侧 RST 时有效），再试 WebKit（客户端 TLS 指纹被拦时有效）
                    if let host = url.host,
                       let data = try? fetchIPDirect(url, byteRange: byteRange) {
                        ipDirectInsert(host)
                        print("DL[\(host)]: ✅ IP 直连成功，该域名后续请求直接走 IP")
                        return data
                    }
                    print("DL[\(url.host ?? "")]: IP 直连也失败，尝试 WebKit 兜底…")
                    do {
                        let data = try fetchViaWebKit(url, byteRange: byteRange)
                        preferWebKit = true
                        print("DL[\(url.host ?? "")]: ✅ WebKit 兜底成功，后续请求直接走 WebKit")
                        return data
                    } catch {
                        print("DL[\(url.host ?? "")]: ⚠️ WebKit 兜底也失败: \(error.localizedDescription)")
                    }
                }
                if attempt == retries { throw lastError }
                let delay = min(20.0, pow(2.0, Double(attempt + 1)))
                Thread.sleep(forTimeInterval: delay)
            }
        }
        throw lastError
    }

    private static func makeRequest(url: URL, byteRange: ByteRange?) -> (URLRequest, Int?) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        for (field, value) in browserHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        var expectedLength: Int?
        if let range = byteRange, let offset = range.offset {
            request.setValue("bytes=\(offset)-\(offset + range.length - 1)",
                             forHTTPHeaderField: "Range")
            expectedLength = range.length
        }
        return (request, expectedLength)
    }

    /// 服务器忽略 Range 返回全量时截取所需前缀；不足则报错
    private static func trimToRange(_ payload: Data, expected: Int?) throws -> Data {
        guard let expected else { return payload }
        guard payload.count >= expected else {
            throw DownloadError.shortSegment(expected, payload.count)
        }
        return payload.count > expected ? Data(payload.prefix(expected)) : payload
    }

    // MARK: IP 直连（绕过基于域名/SNI 的网络侧拦截）
    //
    // 蜂窝网络下运营商/防火墙可能按 ClientHello 中的 SNI 域名掐连接（握手期间 RST，
    // 所有客户端无一幸免，网页内视频同样播不出）。对策：域名解析成 IP 后直接连 IP
    // （URL 用 IP 时 TLS 层不携带 SNI），Host 头置原域名供 CDN 路由正确站点；
    // 证书与 IP 不匹配由 TrustAllSessionDelegate 兜底。
    // 若拦截是按目的 IP 进行的（而非域名），此法同样无效，自然降级到 WebKit/报错。

    /// 已证实 IP 直连可用的域名（sticky）+ 域名 -> [IP] 解析缓存（进程内）。
    /// 并发约定（审查 P0-1，2026-11-16）：Swift Set/Dictionary 非线程安全，6 并发切片
    /// 线程在蜂窝/WAF 整批连接层失败时会同时写（insert / dnsCache 赋值），并发写可损坏
    /// 存储结构——现实可达的崩溃路径。读写一律经 `sharedStateLock`；
    /// `preferWebKit` 保持裸 Bool（单字写，良性竞争最坏多走一次失败通道）。
    private static let sharedStateLock = NSLock()
    static var ipDirectHosts: Set<String> = []
    static var dnsCache: [String: [String]] = [:]

    /// 集合只在锁内读写；外部一律走这四个入口，不直接碰底下的 var
    static func ipDirectContains(_ host: String) -> Bool {
        sharedStateLock.lock(); defer { sharedStateLock.unlock() }
        return ipDirectHosts.contains(host)
    }

    static func ipDirectInsert(_ host: String) {
        sharedStateLock.lock(); defer { sharedStateLock.unlock() }
        ipDirectHosts.insert(host)
    }

    static func dnsCacheGet(_ host: String) -> [String]? {
        sharedStateLock.lock(); defer { sharedStateLock.unlock() }
        return dnsCache[host]
    }

    static func dnsCacheSet(_ host: String, ips: [String]) {
        sharedStateLock.lock(); defer { sharedStateLock.unlock() }
        dnsCache[host] = ips
    }

    private static func isLiteralIP(_ host: String) -> Bool {
        var v4 = in_addr(); var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    /// 解析域名（getaddrinfo 为阻塞调用，本函数只在后台工作线程跑；优先 IPv4），成功后缓存
    static func resolveHost(_ host: String) -> [String] {
        if let cached = dnsCacheGet(host), !cached.isEmpty { return cached }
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
        if !ips.isEmpty { dnsCacheSet(host, ips: ips) }
        return ips
    }

    /// IP 直连：URL 换成 IP（无 SNI），Host 头置原域名；逐个尝试解析出的 IP（最多 3 个）
    static func fetchIPDirect(_ url: URL, byteRange: ByteRange?) throws -> Data {
        guard let host = url.host, !isLiteralIP(host) else {
            throw DownloadError.badStatus(-3)
        }
        let ips = resolveHost(host)
        guard !ips.isEmpty else {
            throw DownloadError.badStatus(-3)  // DNS 解析不到 IP
        }
        var lastIPError: Error = DownloadError.badStatus(-3)
        for ip in ips.prefix(3) {
            guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            comps.host = ip.contains(":") ? "[\(ip)]" : ip
            guard let ipURL = comps.url else { continue }
            do {
                var (request, expectedLength) = makeRequest(url: ipURL, byteRange: byteRange)
                request.setValue(host, forHTTPHeaderField: "Host")
                let (payload, response) = try httpData(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw DownloadError.badStatus(http.statusCode)
                }
                return try trimToRange(payload, expected: expectedLength)
            } catch {
                lastIPError = error
                continue  // 该 IP 不行，换下一个
            }
        }
        throw lastIPError
    }

    static func fetchText(_ url: URL) throws -> String {
        let data = try fetchData(url)
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    // MARK: m3u8 解析

    struct ByteRange {
        var length: Int
        var offset: Int?
    }

    struct ParsedSegment {
        let url: URL
        let keyURL: URL?
        let iv: Data?
        var byteRange: ByteRange?
        var duration: Double = 0
    }

    struct ParsedPlaylist {
        var segments: [ParsedSegment] = []
        var keyURLs: Set<String> = []
        var initURL: URL?
    }

    /// 在 master 播放列表中取最高 BANDWIDTH 的子列表地址；媒体列表返回 nil
    static func bestVariantURI(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        var best: (bandwidth: Int, uri: String)?
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                var probe = index + 1
                while probe < lines.count {
                    let next = lines[probe].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty { probe += 1; continue }
                    if next.hasPrefix("#") { break }
                    let bandwidth = Self.bandwidth(of: line)
                    if best == nil || bandwidth > best!.bandwidth {
                        best = (bandwidth, next)
                    }
                    break
                }
            }
            index += 1
        }
        return best?.uri
    }

    private static func bandwidth(of line: String) -> Int {
        guard let range = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression) else { return 0 }
        return Int(line[range].dropFirst("BANDWIDTH=".count)) ?? 0
    }

    static func parseMediaPlaylist(text: String, base: URL) throws -> ParsedPlaylist {
        var result = ParsedPlaylist()
        var mediaSequence = 0
        var currentKey: URL?
        var currentIV: Data?
        var index = 0
        var pendingByteRange: ByteRange?
        var pendingDuration: Double?
        // BYTERANGE 缺省 offset 时，接续同 URI 上一段的结束位置 (RFC 8216)
        var uriOffsets: [String: Int] = [:]

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                mediaSequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)
                    .trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-KEY:") {
                if line.contains("METHOD=NONE") {
                    currentKey = nil
                    currentIV = nil
                } else if let uri = Self.quotedValue(after: "URI", in: line) {
                    currentKey = URL(string: uri, relativeTo: base)?.absoluteURL
                    currentIV = Self.hexIV(in: line)
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = Self.quotedValue(after: "URI", in: line) {
                    result.initURL = URL(string: uri, relativeTo: base)?.absoluteURL
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingByteRange = Self.parseByteRange(line.dropFirst("#EXT-X-BYTERANGE:".count))
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count)
                let firstField = value.split(separator: ",").first ?? ""
                pendingDuration = Double(firstField.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#") {
                continue
            } else {
                guard let segmentURL = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
                // 规范缺省 IV = 该切片的 media sequence number（修正 Python 版全 0 的 bug）
                let iv = currentIV ?? Self.sequenceIV(mediaSequence + index)
                var byteRange = pendingByteRange
                if byteRange != nil {
                    let uriKey = segmentURL.absoluteString
                    let offset = byteRange!.offset ?? uriOffsets[uriKey] ?? 0
                    byteRange!.offset = offset
                    uriOffsets[uriKey] = offset + byteRange!.length
                }
                let segment = ParsedSegment(url: segmentURL, keyURL: currentKey, iv: iv,
                                            byteRange: byteRange, duration: pendingDuration ?? 0)
                result.segments.append(segment)
                if let key = currentKey { result.keyURLs.insert(key.absoluteString) }
                index += 1
                pendingByteRange = nil
                pendingDuration = nil
            }
        }
        return result
    }

    /// 读取属性 URI="..." 的引号值（URL 可能含逗号，不能用逗号切分）
    private static func quotedValue(after key: String, in line: String) -> String? {
        guard let keyRange = line.range(of: key + "=\"") else { return nil }
        let rest = line[keyRange.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[rest.startIndex..<end])
    }

    /// 解析 #EXT-X-BYTERANGE:<n>[@<o>]
    private static func parseByteRange(_ raw: Substring) -> ByteRange? {
        let parts = raw.split(separator: "@")
        // 空值（如 "#EXT-X-BYTERANGE:" 后什么都没有）split 结果是空数组，
        // 直接 parts[0] 会越界崩溃——站点/测试流给畸形 m3u8 时现实可达（审查复现）。
        guard let first = parts.first,
              let length = Int(first.trimmingCharacters(in: .whitespaces)), length > 0 else { return nil }
        var offset: Int?
        if parts.count > 1 {
            offset = Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return ByteRange(length: length, offset: offset)
    }

    /// 读取 IV=0x... 十六进制 IV
    private static func hexIV(in line: String) -> Data? {
        guard let range = line.range(of: "IV=0x") else { return nil }
        var hex = ""
        for char in line[range.upperBound...] {
            if char.isHexDigit { hex.append(char) } else { break }
        }
        return Self.parseHexIV(hex)
    }

    /// 十六进制字符串 -> 16 字节 IV（不足 128 位按规范左补零）
    private static func parseHexIV(_ rawHex: String) -> Data? {
        var hex = rawHex.lowercased()
        guard !hex.isEmpty else { return nil }
        if hex.count % 2 == 1 { hex = "0" + hex }
        var bytes = [UInt8]()
        var cursor = hex.startIndex
        while cursor < hex.endIndex {
            let next = hex.index(cursor, offsetBy: 2)
            guard let byte = UInt8(hex[cursor..<next], radix: 16) else { return nil }
            bytes.append(byte)
            cursor = next
        }
        guard bytes.count <= 16 else { return nil }
        while bytes.count < 16 { bytes.insert(0, at: 0) }
        return Data(bytes)
    }

    /// media sequence number -> 16 字节大端 IV
    static func sequenceIV(_ sequence: Int) -> Data {
        var data = Data(repeating: 0, count: 8)
        let value = UInt64(max(0, sequence)).bigEndian
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        return data
    }

    // MARK: 切片处理

    static func processSegment(_ segment: ParsedSegment, index: Int,
                               tempDir: URL, keys: [String: Data]) throws {
        var data = try fetchData(segment.url, byteRange: segment.byteRange)
        if let keyURL = segment.keyURL {
            guard let key = keys[keyURL.absoluteString] else { throw DownloadError.missingKey }
            let iv = segment.iv ?? Data(repeating: 0, count: 16)
            data = try aesDecrypt(data, key: key, iv: iv)
        }
        try data.write(to: tempDir.appendingPathComponent(tempSegName(index)), options: .atomic)
    }

    static func tempSegName(_ index: Int) -> String {
        String(format: "seg_%06d.bin", index)
    }

    static func finalSegName(_ index: Int, ext: String) -> String {
        String(format: "seg_%06d.%@", index, ext)
    }

    /// AES-128-CBC 原始解密（无填充；与现网可用行为一致，尾部填充字节由 HLS 播放层忽略）
    static func aesDecrypt(_ input: Data, key: Data, iv: Data) throws -> Data {
        let blockSize = kCCBlockSizeAES128
        guard input.count % blockSize == 0, !key.isEmpty, iv.count == blockSize else {
            throw DownloadError.decryptFailed(-1)
        }
        var output = Data(count: input.count)
        var moved = 0
        var status: CCCryptorStatus = CCCryptorStatus(kCCSuccess)
        let outputCapacity = output.count
        output.withUnsafeMutableBytes { (outPtr: UnsafeMutableRawBufferPointer) in
            input.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) in
                key.withUnsafeBytes { (keyPtr: UnsafeRawBufferPointer) in
                    iv.withUnsafeBytes { (ivPtr: UnsafeRawBufferPointer) in
                        status = CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            CCOptions(0), // CBC 模式，无填充
                            keyPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, outputCapacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw DownloadError.decryptFailed(status) }
        output.count = moved
        return output
    }

    // MARK: 本地 HLS 文件夹

    /// 首切片 0x47 同步字节判定 TS 流；有 init 段 (EXT-X-MAP) 则视为 fMP4
    static func isTSStream(tempDir: URL, hasInit: Bool) -> Bool {
        guard !hasInit else { return false }
        guard let handle = try? FileHandle(forReadingFrom: tempDir.appendingPathComponent(tempSegName(0))) else {
            return false
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1)) ?? Data()
        return head.first == 0x47
    }

    /// 生成本地播放列表：切片已解密，无 KEY 行；文件名指向本地文件
    static func buildLocalPlaylist(segments: [ParsedSegment], isTS: Bool) -> String {
        let maxDuration = segments.map(\.duration).max() ?? 0
        let target = max(1, Int(maxDuration.rounded(.up)))
        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-PLAYLIST-TYPE:VOD",
        ]
        if !isTS {
            lines.append(#"#EXT-X-MAP:URI="init.mp4""#)
        }
        let ext = isTS ? "ts" : "m4s"
        for (index, segment) in segments.enumerated() {
            let duration = String(format: "%.5f", max(0.001, segment.duration))
            lines.append("#EXTINF:\(duration),")
            lines.append("seg_\(String(format: "%06d", index)).\(ext)")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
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
}
