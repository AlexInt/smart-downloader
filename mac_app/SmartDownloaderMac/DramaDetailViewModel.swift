import AppKit
import Foundation
import SwiftDownloadCore

/// C3 剧集页 ViewModel：缓存先显示，接口后台刷新；下载状态从共享 DownloadService 回流。
///
/// 选集格口径对齐 iOS（DramaDetailEpisodeGrid + EpisodePhaseResolver）：
/// 直点语义 = 已下载→Finder 打开本集文件夹；排队/下载中→不响应（右键取消）；
/// 失败→重试；可下→入队。阶段由 EpisodePhaseResolver 同款规则从
/// SDTaskSnapshot 派生，取消的任务（「已手动取消」）回落 idle 可再点。
final class DramaDetailViewModel: ObservableObject {
    @Published private(set) var drama: SDCachedDrama?
    @Published private(set) var isLoading = false
    @Published private(set) var isFetchingLinks = false
    @Published private(set) var errorMessage: String?
    /// 每集最新任务快照（含 current/total，进度环用；终态也保留供失败重试判定）
    @Published private(set) var episodeSnapshots: [Int: SDTaskSnapshot] = [:]
    /// 是否已收藏（写入 drama_favorites，与 iOS 剧集页同一张表）
    @Published private(set) var isFavorite: Bool = false
    @Published private(set) var updateState: SDUpdateState?
    /// 封面本地文件（站点图床是密文，只有 WebView 收割能拿到；见 MacDramaCover.swift）
    @Published private(set) var coverURL: URL?
    /// 轻提示（「已复制链接」这类），1.6s 后自动消失
    @Published private(set) var toastText: String?
    /// 海报角标（接口 badge.text，如「新」）；没有就不显示
    @Published private(set) var badgeText: String?
    /// 「猜你喜欢」（来自 drama_related 快照，由网页 DOM 收割写入）。
    @Published private(set) var related: [SDRecommendation] = []
    /// 等待用户确认删除的那一集（非 nil 时页面弹确认框）。
    /// 2026-12-12 用户要求：删本地文件前必须先确认，不能一点就没。
    @Published var pendingDeletion: SDCachedEpisode?
    /// 记录说下过、但文件在没接上的位置（按集号）。外接盘拔掉时用，见 downloadPhase(.unavailable)。
    @Published private(set) var unavailableReasons: [Int: String] = [:]

    private let target: SDDramaTarget
    private let downloads: DownloadService
    private var loadGeneration = 0
    private var relatedTagRequest: SDRecommendationTagLoader.Request?
    private var relatedRevision = 0
    private var relatedTagsActive = false

    deinit { relatedTagRequest?.cancel() }

    init(target: SDDramaTarget, downloads: DownloadService) {
        self.target = target
        self.downloads = downloads
        downloads.onEpisodeStatus = { [weak self] status in
            self?.apply(status)
        }
        for status in downloads.episodeStatuses(site: target.site, dramaID: target.dramaID) {
            episodeSnapshots[status.episode.sort] = status.snapshot
        }
    }

    // MARK: - 阶段派生（镜像 iOS Shared/DownloadModels.swift EpisodePhaseResolver）

    /// 单集下载阶段。下载中按 current/total 折算（钳到 0.03...0.99）。
    func downloadPhase(_ episode: SDCachedEpisode) -> EpisodeDownloadPhase {
        if episode.downloaded { return .done }
        if let reason = unavailableReasons[episode.sort] { return .unavailable(reason) }
        guard let snapshot = episodeSnapshots[episode.sort] else { return .idle }
        switch snapshot.state {
        case .done:
            return .done
        case .failed(let message):
            // 手动取消不算失败：回到未下载态，可以再点（对齐 iOS）
            return (message.contains("已手动取消") || message == "已取消") ? .idle : .failed(message)
        case .waiting:
            return .queued
        case .parsing, .saving:
            return .active(0.03)
        case .downloading:
            let ratio = snapshot.total > 0
                ? Double(snapshot.current) / Double(snapshot.total)
                : 0.03
            return .active(min(max(ratio, 0.03), 0.99))
        }
    }

    /// 直点语义（对齐 iOS DramaDetailEpisodeGrid 注释）：
    /// 已下载→打开；排队/下载中→提示已在队列；失败→重试；可下→入队。
    /// 行为与 iOS `DramaPageViewModel.tapEpisodeDirect` 逐分支一致，只有「已下载」的落点不同：
    /// iOS 是起播放，Mac 没有原生播放器 → 在 Finder 里定位这一集。
    func tapEpisodeDirect(_ episode: SDCachedEpisode) {
        switch downloadPhase(episode) {
        case .done:
            revealDownloaded(episode)
        case .queued, .active:
            showToast("第\(episode.sort)集正在下载，右键可取消")
        case .unavailable(let reason):
            showToast("第\(episode.sort)集的文件在没接上的位置（\(reason)），接回磁盘后再试")
        case .failed:
            downloadEpisode(episode) // 重试
        case .idle:
            guard episode.playable else {
                showToast("第\(episode.sort)集站点未开放下载")
                return
            }
            downloadEpisode(episode)
        }
    }

    // MARK: - 收藏（2026-12-11：与 iOS 剧集页同一张 drama_favorites 表）

    /// 切换收藏状态，返回切换后的值
    @discardableResult
    func toggleFavorite() -> Bool {
        let next = !isFavorite
        let saved = SDDramaFavorites.setFavorite(next, site: target.site, dramaID: target.dramaID)
        if saved {
            isFavorite = next
            if next, let latest = drama?.episodes.map(\.sort).max(), latest > 0 {
                SDDramaUpdate.acknowledge(site: target.site, dramaID: target.dramaID, sort: latest)
            }
            refreshUpdateState()
            NotificationCenter.default.post(name: SDDramaUpdateChecker.didChange, object: nil)
        }
        print("MAC_DBG [Drama] favorite=\(next) saved=\(saved) drama=\(target.dramaID)")
        return isFavorite
    }

    func reloadSyncedFavorite() {
        let current = SDDramaFavorites.isFavorite(site: target.site, dramaID: target.dramaID)
        if current != isFavorite { isFavorite = current }
        refreshUpdateState()
    }

    func refreshUpdateState() {
        updateState = SDDramaUpdate.state(site: target.site, dramaID: target.dramaID)
    }

    func hasEpisodeUpdate(_ sort: Int) -> Bool {
        guard isFavorite, let state = updateState, let latest = state.latestSort else { return false }
        return sort > state.baselineSort && sort <= latest
    }

    // MARK: - 封面

    /// 站点剧集页地址（分享按钮与「在网页里播放」用；不硬编码站点，全部来自 target）
    var dramaPageURL: URL? {
        URL(string: "\(target.site)/drama/detail/\(target.dramaID)/")
    }

    /// 拉封面：先看本地缓存（15 天），没有就开隐藏 WebView 收割。
    /// 密文图床决定了 URLSession 那条路走不通，只能让页面自己解密后导出（见 MacDramaCover.swift）。
    private func loadCover() {
        if let cached = MacCoverCache.validURL(site: target.site, dramaID: target.dramaID) {
            coverURL = cached
            print("MAC_DBG [Cover] use cache id=\(target.dramaID) \(cached.lastPathComponent)")
            return
        }
        MacCoverHarvester.harvest(target: target) { [weak self] url in
            guard let self else { return }
            if let url {
                self.coverURL = url
            } else {
                print("MAC_DBG [Cover] 收割未拿到封面 id=\(self.target.dramaID)（页面会用占位底图）")
            }
        }
    }

    // MARK: - 分享 / 轻提示


    private func showToast(_ text: String) {
        toastText = text
        let token = UUID()
        toastToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toastText = nil
        }
    }

    private var toastToken = UUID()

    // MARK: - 磁盘对账（2026-12-11 统一下载通道）

    /// 磁盘是唯一事实：把 tx/<剧名>/SNN/epNN.mp4 的实际存在对账进 episodes.downloaded。
    /// SQLite 标记不可靠（浮层下载管道不回写、旧布局迁移后 folder 失效）。
    /// load 后与每集 done 回写后各调一次（对齐 iOS 约定 #10 refreshAvailability）。
    /// 直接接收缓存副本（不读 self.drama——publish 是 async 回主线程，此处还没落地）。
    private func reconcileWithDisk(_ cached: SDCachedDrama?, generation: Int) {
        guard let cached, let name = cached.name else { return }
        let storage = SDDramaCache.storageName(for: name, site: target.site, dramaID: target.dramaID)
        let files = SDEpisodeIndex.downloadedFiles(seriesName: storage)
        let onDisk = Set(files.keys)
        // 外接盘没接上时：磁盘扫描看不到那些集，把它们标成「位置不可用」而不是「未下载」，
        // 免得用户以为丢了、又重下一份到回落的默认目录（2026-12-12 用户拍板）。
        let rootStatus = SDDownloadEngine.downloadsDirStatus()
        var unavailable: [Int: String] = [:]
        if rootStatus.isFallback {
            for episode in cached.episodes where !onDisk.contains(episode.sort) {
                guard let folder = episode.folder, !folder.isEmpty,
                      !FileManager.default.fileExists(atPath: folder) else { continue }
                unavailable[episode.sort] = rootStatus.reason ?? "位置不可用"
            }
        }
        var changed = false
        var current = cached
        // Disk-only historical episodes have no server ID. Keep them accessible without
        // inventing a playable online episode or writing the synthetic identity to SQLite.
        let cachedSorts = Set(current.episodes.map(\.sort))
        for sort in onDisk.subtracting(cachedSorts).sorted() where sort > 0 {
            current.episodes.append(SDCachedEpisode(id: -sort, sort: sort, playable: false,
                downloaded: true, folder: files[sort]?.path))
            changed = true
        }
        if changed { current.episodes.sort { $0.sort < $1.sort } }
        for index in current.episodes.indices {
            let shouldBeDownloaded = onDisk.contains(current.episodes[index].sort)
            let actualPath = files[current.episodes[index].sort]?.path
            // 保留未连接外置盘的记录，但绝不拿旧路径操作新下载文件。
            let resolvedPath = actualPath ?? (unavailable[current.episodes[index].sort] != nil ? current.episodes[index].folder : nil)
            if shouldBeDownloaded != current.episodes[index].downloaded || resolvedPath != current.episodes[index].folder {
                current.episodes[index].downloaded = shouldBeDownloaded
                current.episodes[index].folder = resolvedPath
                changed = true
                print("MAC_DBG [Drama] 磁盘对账 ep=\(current.episodes[index].sort) downloaded=\(shouldBeDownloaded)")
            }
        }
        if changed {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.drama = current
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            if self.unavailableReasons != unavailable {
                print("MAC_DBG [Drama] 位置不可用集数=\(unavailable.count) reason=\(rootStatus.reason ?? "-")")
            }
            self.unavailableReasons = unavailable
        }
    }

    // MARK: - 加载

    func load() {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") {
            reloadSyncedFavorite()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let cached = SDDramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
                self.publish(cached, generation: generation, finish: true)
                self.reconcileWithDisk(cached, generation: generation)
                print("MAC_DBG [Library] native detail cached=\(cached?.episodes.count ?? 0)")
            }
            return
        }
        #endif
        // 封面与收藏不依赖接口，进页就并行拉（封面走收割，可能几秒后才有图）
        loadCover()
        reloadSyncedFavorite()
        // 猜你喜欢：先给库里的快照（秒开），再后台收割网页版推荐区刷新
        loadRelated()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let cached = SDDramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
            self.publish(cached, generation: generation)
            self.reconcileWithDisk(cached, generation: generation)
            do {
                let session = SDDramaSession(target: self.target)
                try session.fetchInfo()
                let fresh = SDDramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
                self.publish(fresh ?? cached, generation: generation, finish: true)
                // 网络刷新后（episodes 全量重灌）再对账一次，防 fetchInfo 覆盖磁盘事实
                self.reconcileWithDisk(fresh ?? cached, generation: generation)
            } catch {
                let message = (error as? SDDramaAPIError)?.diagnostic ?? error.localizedDescription
                self.publishError(message, hasCache: cached != nil, generation: generation)
            }
        }
    }

    // MARK: - 猜你喜欢

    /// 读库里的推荐快照 + 触发一次网页收割。
    /// 只收割一次/每次进页（harvester 内部对同一次运行去重），避免每次刷新都开隐藏 webview。
    private func loadRelated() {
        let site = target.site
        let dramaID = target.dramaID
        let generation = loadGeneration
        relatedTagRequest?.cancel()
        relatedTagsActive = true
        let revision = relatedRevision
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rows = SDDramaCache.relatedDramas(site: site, dramaID: dramaID)
            let cached = SDDramaCache.enrichedRecommendations(site: site, items: rows)
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == generation else { return }
                if self.relatedRevision == revision, !cached.isEmpty { self.publishRelated(cached, generation: generation) }
                print("MAC_DBG [Related] cache \(site)#\(dramaID) count=\(cached.count)")
            }
        }
        MacRelatedHarvester.harvest(target: target) { [weak self] items in
            guard !items.isEmpty else { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let enriched = SDDramaCache.enrichedRecommendations(site: site, items: items)
                DispatchQueue.main.async {
                    guard let self, self.loadGeneration == generation else { return }
                    print("MAC_DBG [Related] harvest done count=\(enriched.count)")
                    self.publishRelated(enriched, generation: generation)
                }
            }
        }
    }

    /// 快照先显示；标签补查独立进行，只按当前列表剧号替换标签，不重建卡片/改路由。
    private func publishRelated(_ items: [SDRecommendation], generation: Int) {
        related = items
        relatedRevision += 1
        let revision = relatedRevision
        relatedTagRequest?.cancel()
        guard relatedTagsActive else { return }
        relatedTagRequest = SDRecommendationTagLoader.shared.load(site: target.site,
            videoIDs: items.prefix(MacRelatedHarvester.maxCards).compactMap(\.videoID)) { [weak self] id, tags in
            guard let tags, !tags.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == generation, self.relatedTagsActive,
                      self.relatedRevision == revision, let index = self.related.firstIndex(where: { $0.videoID == id }),
                      self.related[index].tags != tags else { return }
                let item = self.related[index]
                self.related[index] = SDRecommendation(videoID: item.videoID, title: item.title, cover: item.cover,
                    tags: tags, playCount: item.playCount, playCountText: item.playCountText,
                    serializeStatusText: item.serializeStatusText, contentAccessType: item.contentAccessType)
            }
        }
    }

    func stopRelatedTagPrefetch() {
        relatedTagsActive = false
        relatedTagRequest?.cancel()
        relatedTagRequest = nil
    }

    /// 推荐卡点进去要的剧集目标（同站点、第 1 集）
    func relatedTarget(for item: SDRecommendation) -> SDDramaTarget? {
        guard let id = item.videoID else { return nil }
        return SDDramaTarget(site: target.site, dramaID: String(id), episodeNumber: 1)
    }

    // MARK: - 下载入口

    func downloadEpisode(_ episode: SDCachedEpisode) {
        enqueue([episode])
        showToast("已加入下载队列：第\(episode.sort)集")
    }

    /// 「下载全部」是否还有活干：可播 && 未下载 && 不在队列/飞行中（失败可重入）。
    var allPlayableDownloaded: Bool {
        guard let drama else { return false }
        return !drama.episodes.contains {
            $0.playable && !$0.downloaded && !isBusy($0)
        }
    }

    func downloadAll() {
        guard let drama else { return }
        let candidates = drama.episodes
            .filter { $0.playable && !$0.downloaded && !isBusy($0) }
            .sorted { $0.sort < $1.sort }
        guard !candidates.isEmpty else { return }
        enqueue(candidates, all: true)
    }

    /// 选集区底部提示行（对齐 iOS hintText）：共N集 · 状态 · 已下载x · 下载中x · 失败x。
    var hintText: String {
        guard let drama, !drama.episodes.isEmpty else { return "" }
        let total = drama.episodes.count
        var downloaded = 0
        var downloading = 0
        var failed = 0
        for episode in drama.episodes {
            switch downloadPhase(episode) {
            case .unavailable: break
            case .done: downloaded += 1
            case .queued, .active: downloading += 1
            case .failed: failed += 1
            case .idle: break
            }
        }
        if downloaded == total { return "共\(total)集 · 已全部下载" }
        var parts = ["共\(total)集"]
        if downloaded > 0 { parts.append("已下载\(downloaded)") }
        if downloading > 0 { parts.append("下载中\(downloading)") }
        if failed > 0 { parts.append("失败\(failed)") }
        return parts.joined(separator: " · ")
    }

    /// 失败集列表（选集区失败横幅用）
    var failedEpisodes: [SDCachedEpisode] {
        guard let drama else { return [] }
        return drama.episodes.filter {
            if case .failed = downloadPhase($0) { return true }
            return false
        }
    }

    /// 失败横幅文案：单集带错误信息，多集只报数量（对齐 iOS failureLineText）
    var failureLineText: String? {
        let failed = failedEpisodes
        guard !failed.isEmpty else { return nil }
        if failed.count == 1, let only = failed.first,
           case .failed(let message) = downloadPhase(only) {
            return "第\(only.sort)集下载失败：\(message)"
        }
        return "\(failed.count)集下载失败"
    }

    /// 失败横幅动作：单集「重试」、多集「全部重试」（Mac 无管理面板）
    var failureActionTitle: String? {
        let count = failedEpisodes.count
        guard count > 0 else { return nil }
        return count == 1 ? "重试" : "全部重试"
    }

    /// 点失败横幅：全部失败集重试（对齐 iOS handleFailureBannerTap 的单集分支）
    func retryFailedEpisodes() {
        enqueue(failedEpisodes)
    }

    /// 取消某一集（对齐 iOS contextMenu 取消下载）
    func requestCancel(_ episode: SDCachedEpisode) {
        downloads.cancelEpisode(site: target.site, dramaID: target.dramaID, sort: episode.sort)
    }

    /// 点删除图标/右键删除：**只登记待删集**，由页面弹确认框，确认后才真删。
    /// 落盘删除是不可逆操作（本地文件直接移除），不能一次误点就没了。
    func requestDelete(_ episode: SDCachedEpisode) {
        print("MAC_DBG [Drama] requestDelete ep=\(episode.sort) → 等确认")
        pendingDeletion = episode
    }

    func cancelDelete() {
        if let ep = pendingDeletion {
            print("MAC_DBG [Drama] cancelDelete ep=\(ep.sort)（用户取消）")
        }
        pendingDeletion = nil
    }

    /// 确认删除（对齐 iOS contextMenu 删除，真正落盘删除）。
    /// 之前只把内存里的 downloaded 置 false（注释写着「核心暂无 unmark API」），
    /// 磁盘文件与 SQLite 镜像都没动 —— 刷新一次又变回「已下载」。现在三步一起做：
    ///   ① 删本地文件/目录  ② SDDramaCache.markNotDownloaded 复位镜像  ③ 内存回未下载态
    /// 同时清掉这一集的下载快照，否则 downloadPhase 会因残留的 .done 快照继续判成已下载。
    func confirmDelete() {
        guard let episode = pendingDeletion else { return }
        pendingDeletion = nil
        let site = target.site
        let dramaID = target.dramaID
        var removedPath: String?

        if let folder = episode.folder, !folder.isEmpty {
            guard let name = drama?.name else { showToast("无法确认文件位置"); return }
            let storage = SDDramaCache.storageName(for: name, site: site, dramaID: dramaID)
            guard SDEpisodeIndex.downloadedFiles(seriesName: storage)[episode.sort]?.resolvingSymlinksInPath().standardizedFileURL.path
                    == URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardizedFileURL.path else {
                showToast("文件位置已改变，请刷新后重试"); load(); return
            }
            let url = URL(fileURLWithPath: folder)
            let fm = FileManager.default
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                // MP4-only 布局回写的是文件；旧 HLS 布局是集目录（可能还带 .m3u8/ts）
                let target = url
                guard isDir.boolValue || SDEpisodeIndex.isPlayableVideoFile(url) else {
                    showToast("文件类型无法确认，未删除"); return
                }
                do {
                    try fm.removeItem(at: target)
                    removedPath = target.path
                    print("MAC_DBG [Drama] delete ep=\(episode.sort) removed=\(target.path)")
                    // MP4 删掉后如果所在集目录空了，顺手清掉空目录
                    if !isDir.boolValue {
                        let parent = target.deletingLastPathComponent()
                        if let rest = try? fm.contentsOfDirectory(atPath: parent.path), rest.isEmpty {
                            try? fm.removeItem(at: parent)
                            print("MAC_DBG [Drama] delete ep=\(episode.sort) removed empty dir=\(parent.path)")
                        }
                    }
                } catch {
                    print("MAC_DBG [Drama] delete ep=\(episode.sort) FAILED \(target.path): \(error.localizedDescription)")
                    showToast("删除失败：\(error.localizedDescription)")
                    return
                }
            } else {
                print("MAC_DBG [Drama] delete ep=\(episode.sort) 文件不存在，只清镜像 folder=\(folder)")
            }
        } else {
            print("MAC_DBG [Drama] delete ep=\(episode.sort) folder=nil，只清镜像")
        }

        if episode.id > 0 { SDDramaCache.markNotDownloaded(site: site, dramaID: dramaID, episodeID: episode.id) }

        episodeSnapshots.removeValue(forKey: episode.sort)
        if var current = drama,
           let index = current.episodes.firstIndex(where: { $0.id == episode.id }) {
            current.episodes[index].downloaded = false
            current.episodes[index].folder = nil
            drama = current
        }
        showToast(removedPath == nil ? "第\(episode.sort)集已取消下载标记" : "已删除第\(episode.sort)集")
    }

    /// Finder 里显示已下载的这一集（Mac 没有 iOS 的原生播放器，退而打开所在文件夹）
    func revealEpisode(_ episode: SDCachedEpisode) {
        guard let folder = episode.folder, !folder.isEmpty else {
            print("MAC_DBG [Drama] reveal MISS ep=\(episode.sort) folder=nil（缓存无目录，不响应）")
            return
        }
        let url = URL(fileURLWithPath: folder)
        // folder 现在可能是 MP4 文件（MP4-only 布局回写）或目录（旧 HLS）。
        // 「在 Finder 中显示」= 定位不打开：open() 会用默认播放器播 MP4
        //（2026-12-11 用户实报「直接拉起播放器了」），selectFile 才是在 Finder 里选中。
        if SDEpisodeIndex.isPlayableVideoFile(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url.deletingLastPathComponent())
            }
        }
        print("MAC_DBG [Drama] reveal ep=\(episode.sort) folder=\(folder)（Finder 定位）")
    }

    private func revealDownloaded(_ episode: SDCachedEpisode) {
        revealEpisode(episode)
    }

    /// 该集是否在队列/飞行中（下载全部过滤 + 按钮置灰用）
    private func isBusy(_ episode: SDCachedEpisode) -> Bool {
        switch downloadPhase(episode) {
        case .queued, .active: return true
        default: return false
        }
    }

    // MARK: - 入队与状态回流

    private func enqueue(_ episodes: [SDCachedEpisode], all: Bool = false) {
        guard let drama else { return }
        // Reserve the storage name once for the entire batch.
        let seriesName = drama.name ?? "未命名剧集"
        let storage = SDDramaCache.storageName(for: seriesName, site: target.site, dramaID: target.dramaID)
        for episode in episodes {
            if downloads.enqueueEpisode(title: "第\(episode.sort)集", seriesName: drama.name ?? "未命名剧集",
                                        episodeSort: episode.sort, site: target.site, dramaID: target.dramaID,
                                        episodeID: episode.id, resolvedStorage: storage) {
                episodeSnapshots[episode.sort] = SDTaskSnapshot(state: .waiting)
            }
        }
        isFetchingLinks = false
    }

    private func apply(_ status: DownloadService.EpisodeStatus) {
        // 共享队列也在下载别的剧；不能让其他剧的进度重绘（或污染）本剧选集格。
        guard status.episode.site == target.site, status.episode.dramaID == target.dramaID else { return }
        if episodeSnapshots[status.episode.sort] != status.snapshot {
            episodeSnapshots[status.episode.sort] = status.snapshot
        }
        if case .done = status.snapshot.state, var current = drama {
            if let index = current.episodes.firstIndex(where: { $0.id == status.episode.episodeID }) {
                current.episodes[index].downloaded = true
                // 下载目录一并回写：不回写的话「点已下载的集打开文件夹」当次会话
                // 永远拿不到 folder（缓存副本是下载前 load 的），guard 静默 return。
                // MP4-only：done 时 outputURL 已是最终 MP4 文件路径（exportMP4 回写）。
                current.episodes[index].folder = status.snapshot.outputURL?.path
                drama = current
            }
        }
    }

    private func publish(_ value: SDCachedDrama?, generation: Int, finish: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            if let value {
                self.drama = value
                self.badgeText = Self.badge(from: value.apiDetail)
            }
            if finish { self.isLoading = false }
        }
    }

    /// 角标文案：接口整包里的 badge.text / app_badge.text（不挑字段落库的另一面收益）
    private static func badge(from apiDetail: String?) -> String? {
        guard let apiDetail, let data = apiDetail.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        for key in ["badge", "app_badge"] {
            if let dict = json[key] as? [String: Any],
               let text = dict["text"] as? String, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func publishError(_ message: String, hasCache: Bool, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            self.errorMessage = hasCache ? "刷新失败，已显示本地缓存：\(message)" : message
            self.isLoading = false
        }
    }

}
