import Foundation
import SwiftDownloadCore

// MARK: - 集级行为数据（iOS 侧适配器）
//
// 表结构与全部读写 SQL 在 `SwiftDownloadCore.SDEpisodeActions`（与 Mac 共用同一套语义）。
// 这里只剩三件 iOS 自己的事：
//   1. `MediaIdentity` ↔ `SDMediaIdentity`、`Actions` ↔ `SDActions` 的模型映射；
//   2. 本地兜底表的键格式：iOS 历史数据存的是**带前导 `/`** 的相对路径，
//      核心的 `relativePath` 不带，直接换会读不到旧进度——键规则留在这一层；
//   3. 首次取库路径时补跑 iOS 独有的旧 UserDefaults → SQLite 搬迁。
//
// 行为数据「一集一行、列即行为」：点赞、收藏、上次播放位置；对不上服务端集 id 的
// 资源（散装 HLS / 普通文件 / 收编条目）走 local_actions，两张表互不覆盖。

enum EpisodeActionsStore {
    // 本次运行中已经打开播放的资源，即使位置尚未 flush，也不允许启动清理删除。
    private static let playedLock = NSLock()
    private static var openedThisSession = Set<MediaIdentity>()
    static func noteOpenedForPlayback(_ identity: MediaIdentity) {
        playedLock.lock(); openedThisSession.insert(identity); playedLock.unlock()
    }
    static func openedForPlayback(_ identity: MediaIdentity) -> Bool {
        playedLock.lock(); defer { playedLock.unlock() }
        return openedThisSession.contains(identity)
    }

    /// 一集的行为数据快照：字段即表列，新增行为就加字段 + 在 DramaDatabase 的建表/补列清单加一条。
    struct Actions: Equatable {
        var liked = false
        var saved = false
        var positionSeconds = 0.0
        var positionTotal = 0.0

        /// 播放进度；从未播放或时长未知时为 nil
        var position: PlaybackProgress? {
            positionTotal > 0 ? PlaybackProgress(seconds: positionSeconds, total: positionTotal) : nil
        }
    }

    /// 旧 UserDefaults → SQLite 搬迁仍归 iOS `DramaDatabase`；核心服务直连数据库不会触发它。
    /// 静态 let：进程内只跑一次（`DramaDatabase.open()` 内部另有幂等标记）。
    private static let legacyMigration: Void = { DramaDatabase.ensureLegacyMigration() }()

    private static var coreDBURL: URL? {
        _ = legacyMigration
        return ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] == nil ? nil : DramaCache.dbURL
    }

    // MARK: 读

    /// 单条读（播放侧用）：无记录返回默认值 —— 未点赞、未收藏、无进度
    static func actions(for identity: MediaIdentity) -> Actions {
        map(SDEpisodeActions.actions(for: coreIdentity(identity), dbURL: coreDBURL))
    }

    /// 整部剧的行为数据（列表批量读，避免一行开一次库）：集 id → 行为
    static func episodeActions(site: String, dramaID: String) -> [Int: Actions] {
        SDEpisodeActions.episodeActions(site: site, dramaID: dramaID, dbURL: coreDBURL)
            .mapValues(map)
    }

    /// 本地兜底表全量：资源路径 → 行为（几十行量级，整表读一次比逐行查划算）
    static func allLocalActions() -> [String: Actions] {
        SDEpisodeActions.allLocalActions(dbURL: coreDBURL).mapValues(map)
    }

    // MARK: 读 —— 剧级关系查询（「我的」页封面墙）

    /// 看过的剧（有播放进度的），按最近观看倒序：剧级进度条目。
    /// lastSort = 看过的最大集号（对 drama_episodes JOIN 出集号）；无集映射的行跳过。
    struct DramaWatch {
        let site: String
        let dramaID: String
        let lastSort: Int
        let lastAt: String?
    }

    static func watchedDramas() -> [DramaWatch] {
        SDEpisodeActions.watchedDramas(dbURL: coreDBURL).map {
            DramaWatch(site: $0.site, dramaID: $0.dramaID, lastSort: $0.lastSort, lastAt: $0.lastAt)
        }
    }

    /// 点过赞的剧，按最近点赞时间倒序（点赞是集级标记，剧级取该剧任意集 liked=1）
    static func likedDramas() -> [DramaWatch] {
        SDEpisodeActions.likedDramas(dbURL: coreDBURL).map {
            DramaWatch(site: $0.site, dramaID: $0.dramaID, lastSort: $0.lastSort, lastAt: $0.lastAt)
        }
    }

    // MARK: 写

    static func setLiked(_ value: Bool, for identity: MediaIdentity) {
        SDEpisodeActions.setLiked(value, for: coreIdentity(identity), dbURL: coreDBURL)
    }

    static func setSaved(_ value: Bool, for identity: MediaIdentity) {
        SDEpisodeActions.setSaved(value, for: coreIdentity(identity), dbURL: coreDBURL)
    }

    /// 播放位置落库：只在关键时机调用（暂停 / 切集 / 退出播放页 / 进后台）
    static func savePosition(seconds: Double, total: Double, for identity: MediaIdentity) {
        SDEpisodeActions.savePosition(seconds: seconds, total: total,
                                      for: coreIdentity(identity), dbURL: coreDBURL)
    }

    /// 资源文件被删除时清掉它的行为数据（否则历史条目残留，列表与库对不上）
    static func removeActions(for identity: MediaIdentity) {
        SDEpisodeActions.removeActions(for: coreIdentity(identity), dbURL: coreDBURL)
    }

    // MARK: 身份与路径（iOS 历史键格式，勿换成核心的 `relativePath`）

    /// 资源文件相对下载根目录的路径：local_actions 的主键，也是「找不到服务端 id」时唯一的身份来源。
    /// iOS 旧数据存的是带前导 `/` 的形态（`String(file.dropFirst(root.count))`），保持原样。
    static func relativePath(for url: URL) -> String {
        let root = DownloadEngine.downloadsDir.standardizedFileURL.path
        let file = url.standardizedFileURL.path
        return file.hasPrefix(root) ? String(file.dropFirst(root.count)) : file
    }

    static func localIdentity(for url: URL) -> MediaIdentity { .localPath(relativePath(for: url)) }

    /// 行为数据归属的唯一算法（播放队列、下载列表、删除清理三处共用，口径不会漂）：
    /// 已知剧身份且该集号有服务端 id → id 表；否则退回资源路径 → 本地表。
    static func identity(series: DramaCache.SeriesIdentity?, sort: Int, playlistURL: URL?) -> MediaIdentity {
        if let series, let episodeID = series.episodeIDsBySort[sort] {
            return .episode(site: series.site, dramaID: series.dramaID, episodeID: episodeID)
        }
        if let playlistURL { return .localPath(relativePath(for: playlistURL)) }
        // 集还没下载（占位卡）：没有文件可依据，只作占位，播放侧不会碰库
        return .localPath("/unassigned/\(sort)")
    }

    /// 只有剧名时的入口（删除清理等一次性场合）：内部按剧名反查，别在循环里反复调
    static func identity(seriesName: String?, sort: Int?, playlistURL: URL?) -> MediaIdentity {
        guard let sort else {
            return playlistURL.map { .localPath(relativePath(for: $0)) } ?? .localPath("/unassigned/0")
        }
        let series = seriesName.flatMap { DramaCache.seriesIdentity(forSeriesName: $0) }
        return identity(series: series, sort: sort, playlistURL: playlistURL)
    }

    // MARK: - 模型映射

    private static func coreIdentity(_ identity: MediaIdentity) -> SDMediaIdentity {
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            return .episode(site: site, dramaID: dramaID, episodeID: episodeID)
        case .localPath(let path):
            return .localPath(path)
        }
    }

    private static func map(_ actions: SDActions) -> Actions {
        Actions(liked: actions.liked, saved: actions.saved,
                positionSeconds: actions.positionSeconds, positionTotal: actions.positionTotal)
    }
}
