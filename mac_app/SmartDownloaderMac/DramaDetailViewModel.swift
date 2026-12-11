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

    private let target: SDDramaTarget
    private let downloads: DownloadService
    private var loadGeneration = 0
    private var downloadGeneration = 0

    init(target: SDDramaTarget, downloads: DownloadService) {
        self.target = target
        self.downloads = downloads
        downloads.onEpisodeStatus = { [weak self] status in
            self?.apply(status)
        }
    }

    // MARK: - 阶段派生（镜像 iOS Shared/DownloadModels.swift EpisodePhaseResolver）

    /// 单集下载阶段。下载中按 current/total 折算（钳到 0.03...0.99）。
    func downloadPhase(_ episode: SDCachedEpisode) -> EpisodeDownloadPhase {
        if episode.downloaded { return .done }
        guard let snapshot = episodeSnapshots[episode.sort] else { return .idle }
        switch snapshot.state {
        case .done:
            return .done
        case .failed(let message):
            // 手动取消不算失败：回到未下载态，可以再点（对齐 iOS）
            return message.contains("已手动取消") ? .idle : .failed(message)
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
    func tapEpisodeDirect(_ episode: SDCachedEpisode) {
        switch downloadPhase(episode) {
        case .done:
            revealDownloaded(episode)
        case .queued, .active:
            break // 已在队列，直点不重复入队
        case .failed:
            downloadEpisode(episode) // 重试
        case .idle:
            if episode.playable { downloadEpisode(episode) }
        }
    }

    // MARK: - 收藏（2026-12-11：与 iOS 剧集页同一张 drama_favorites 表）

    /// 切换收藏状态，返回切换后的值
    @discardableResult
    func toggleFavorite() -> Bool {
        let next = !isFavorite
        SDDramaFavorites.setFavorite(next, site: target.site, dramaID: target.dramaID)
        isFavorite = next
        print("MAC_DBG [Drama] favorite=\(next) drama=\(target.dramaID)")
        return next
    }

    // MARK: - 磁盘对账（2026-12-11 统一下载通道）

    /// 磁盘是唯一事实：把 tx/<剧名>/SNN/epNN.mp4 的实际存在对账进 episodes.downloaded。
    /// SQLite 标记不可靠（浮层下载管道不回写、旧布局迁移后 folder 失效）。
    /// load 后与每集 done 回写后各调一次（对齐 iOS 约定 #10 refreshAvailability）。
    /// 直接接收缓存副本（不读 self.drama——publish 是 async 回主线程，此处还没落地）。
    private func reconcileWithDisk(_ cached: SDCachedDrama?, generation: Int) {
        guard let cached, let name = cached.name else { return }
        let onDisk = Set(SDEpisodeIndex.downloadedSorts(seriesName: name))
        var changed = false
        var current = cached
        for index in current.episodes.indices {
            let shouldBeDownloaded = onDisk.contains(current.episodes[index].sort)
            if shouldBeDownloaded != current.episodes[index].downloaded {
                current.episodes[index].downloaded = shouldBeDownloaded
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
    }

    // MARK: - 加载

    func load() {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let favorite = SDDramaFavorites.isFavorite(site: self.target.site, dramaID: self.target.dramaID)
            DispatchQueue.main.async {
                self.isFavorite = favorite
            }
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

    // MARK: - 下载入口

    func downloadEpisode(_ episode: SDCachedEpisode) {
        enqueue([episode])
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
        downloads.cancelEpisode(sort: episode.sort)
    }

    /// 删除本集（对齐 iOS contextMenu 删除）：本地内存先回未下载态。
    /// SwiftDownloadCore 暂无 unmark API（markDownloaded 不接受空 folder），
    /// 磁盘文件与缓存库落盘的持久清除留待核心补 API，这里不越界直写 SQLite。
    func requestDelete(_ episode: SDCachedEpisode) {
        if var current = drama,
           let index = current.episodes.firstIndex(where: { $0.id == episode.id }) {
            current.episodes[index].downloaded = false
            current.episodes[index].folder = nil
            drama = current
        }
        print("MAC_DBG [Drama] delete(unmark in-memory) ep=\(episode.sort)")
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
        if url.isFileURL && url.pathExtension.lowercased() == "mp4" {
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
        downloadGeneration += 1
        let generation = downloadGeneration
        if all { isFetchingLinks = true }
        for episode in episodes {
            // 重试同集先清旧快照；waiting 让格子立刻进入排队淡环
            episodeSnapshots[episode.sort] = SDTaskSnapshot(state: .waiting)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            for episode in episodes {
                do {
                    let session = SDDramaSession(target: self.target)
                    let url = try session.freshVideoURL(for: episode.id)
                    let started = self.downloads.startEpisode(
                        url: url,
                        title: "第\(episode.sort)集",
                        seriesName: drama.name ?? "未命名剧集",
                        episodeSort: episode.sort,
                        site: self.target.site,
                        dramaID: self.target.dramaID,
                        episodeID: episode.id)
                    if !started {
                        self.reportEpisodeError(episode.sort, "任务已在队列中", generation: generation)
                    }
                } catch {
                    let message = (error as? SDDramaAPIError)?.diagnostic ?? error.localizedDescription
                    self.reportEpisodeError(episode.sort, message, generation: generation)
                }
            }
            if all {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.downloadGeneration == generation else { return }
                    self.isFetchingLinks = false
                }
            }
        }
    }

    private func apply(_ status: DownloadService.EpisodeStatus) {
        episodeSnapshots[status.episode.sort] = status.snapshot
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
            if let value { self.drama = value }
            if finish { self.isLoading = false }
        }
    }

    private func publishError(_ message: String, hasCache: Bool, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            self.errorMessage = hasCache ? "刷新失败，已显示本地缓存：\(message)" : message
            self.isLoading = false
        }
    }

    private func reportEpisodeError(_ sort: Int, _ message: String, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.downloadGeneration == generation else { return }
            self.episodeSnapshots[sort] = SDTaskSnapshot(state: .failed(message: message))
        }
    }
}
