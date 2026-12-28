import Foundation
import SwiftDownloadCore

// MARK: - 剧集元数据本地缓存（iOS 侧适配器）
//
// 2026-12-12 起 SQL 全部在 `SwiftDownloadCore.SDDramaCache`：表结构、合并式 upsert、
// 下载镜像对账、页面元数据、追更行、详情整包落库都由核心实现，Mac 与 iOS 共用同一套语义。
// 这里只剩三件事：
//   1. 核心模型（SDCachedDrama / SDRecommendation…）→ iOS 领域模型（Entry / RecommendedDrama…）；
//   2. iOS 特有的本地封面替换（密文图床 → 已收割的本地文件 URL）；
//   3. 冒烟隔离库：SMARTDOWNLOADER_DIR 存在时显式把库路径传给核心。
//
// 铁律不变：磁盘是「是否已下载」的唯一账本，库里的 downloaded/folder 只是镜像。

enum DramaCache {

    struct Entry {
        var name: String?
        var updateStatus: String?
        var cover: String?
        var intro: String?
        /// 话题标签（DOM 收割，空格分隔；P7）
        var tags: String?
        /// tags 来源（page_meta.tags_source）：api = 请求拦截定向提取；
        /// nil = 旧缓存（锚点法时代），harvestIfNeeded 视为缺失自动补采一次
        var tagsSource: String? = nil
        var episodeCount: Int? = nil
        var episodes: [ApiDramaEpisode]  // 按 sort 升序，含 downloaded/folder
        var fetchedAt: String?
    }

    /// 数据库文件：跟随 SMARTDOWNLOADER_DIR（冒烟隔离），真机放 Documents（Finder 文件共享可见可拷出）
    static var dbURL: URL {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true).appendingPathComponent("drama_cache.sqlite3")
        }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("drama_cache.sqlite3")
    }

    /// 传给核心的库路径：重定向（冒烟/夹具）时显式给隔离库，真机给 nil 走核心默认路径。
    /// 这样夹具不会写进用户真库（核心对 `.test` 域名的保护仍生效），冒烟也不会被这层保护拦住。
    ///
    /// 取路径前先触发一次 iOS 独有的「旧 UserDefaults → SQLite」搬迁：共享包直连数据库，
    /// 不经过 `DramaDatabase.open()`，不补这一步搬迁就会被绕过（静态 let，进程内只跑一次）。
    private static var coreDBURL: URL? {
        _ = legacyMigration
        return ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] == nil ? nil : dbURL
    }

    private static let legacyMigration: Void = { DramaDatabase.ensureLegacyMigration() }()

    static func storageName(for name: String, target: DramaTarget) -> String {
        let stored = SDDramaCache.storageName(for: name, site: target.site, dramaID: target.dramaID, dbURL: coreDBURL)
        return SDDownloadEngine.sanitizeTitle(stored) ?? stored
    }

    // MARK: 读

    /// 按剧名反查该剧全部集号。下载页只有剧名（无 site/dramaID），
    /// 单击播放时用它同步整部剧集数，让播放页能按全剧集号上下滑。
    static func allSorts(forSeriesName name: String) -> [Int] {
        guard let identity = SDDramaCache.seriesIdentity(forSeriesName: name, dbURL: coreDBURL) else {
            print("PLAYER_DBG [Service] DramaCache.allSorts MISS reason=noIdentity name=\(name)")
            return []
        }
        let sorts = identity.episodeIDsBySort.keys.sorted()
        print("PLAYER_DBG [Service] DramaCache.allSorts name=\(name) "
              + "\(identity.site)#\(identity.dramaID) rows=\(sorts.count) sorts=\(Array(sorts.prefix(20)))")
        return sorts
    }

    /// 全剧总集数（「选集 · 全 N 集」与面板应显示多少格用它）：
    /// 取详情接口的 `episode_count` 与已缓存最大集号的较大者。
    /// **下载页入口只有剧名**，这是「本剧一共多少集」唯一可离线得知的字段。
    /// 从未抓过详情（缓存行缺失）返回 nil：我们绝不凭空编一个总集数。
    static func episodeTotal(forSeriesName name: String) -> Int? {
        guard let identity = SDDramaCache.seriesIdentity(forSeriesName: name, dbURL: coreDBURL) else {
            print("PLAYER_DBG [Service] DramaCache.episodeTotal MISS reason=noDramaByName name=\(name)")
            return nil
        }
        return SDDramaCache.episodeTotal(site: identity.site, dramaID: identity.dramaID, dbURL: coreDBURL)
    }

    static func episodeTotal(site: String, dramaID: String) -> Int? {
        SDDramaCache.episodeTotal(site: site, dramaID: dramaID, dbURL: coreDBURL)
    }

    /// 剧的「行为数据身份」：按剧名反查 site/drama_id 与 集号→服务端集 id 映射。
    struct SeriesIdentity {
        let site: String
        let dramaID: String
        let episodeIDsBySort: [Int: Int]
    }

    static func seriesIdentity(forSeriesName name: String) -> SeriesIdentity? {
        guard let identity = SDDramaCache.seriesIdentity(forSeriesName: name, dbURL: coreDBURL),
              !identity.episodeIDsBySort.isEmpty else {
            print("PLAYER_DBG [Service] seriesIdentity MISS reason=noDramaByName name=\(name)")
            return nil
        }
        print("PLAYER_DBG [Service] seriesIdentity name=\(name) → \(identity.site)#\(identity.dramaID) episodes=\(identity.episodeIDsBySort.count)")
        return SeriesIdentity(site: identity.site, dramaID: identity.dramaID,
                              episodeIDsBySort: identity.episodeIDsBySort)
    }

    /// 已知 (site, drama_id) 时直接走这条：剧集页入口带 target 过来，不必按剧名猜
    static func seriesIdentity(site: String, dramaID: String) -> SeriesIdentity? {
        guard let identity = SDDramaCache.seriesIdentity(site: site, dramaID: dramaID, dbURL: coreDBURL) else {
            print("PLAYER_DBG [Service] seriesIdentity MISS reason=noEpisodes \(site)#\(dramaID)")
            return nil
        }
        return SeriesIdentity(site: identity.site, dramaID: identity.dramaID,
                              episodeIDsBySort: identity.episodeIDsBySort)
    }

    static func downloadedDramaTarget(seriesName: String, episodeSorts: [Int?]) -> DramaTarget? {
        SDDramaCache.downloadedDramaTarget(seriesName: seriesName, episodeSorts: episodeSorts,
                                           requireCompleteMapping: false, dbURL: coreDBURL).map {
            DramaTarget(site: $0.site, dramaID: $0.dramaID)
        }
    }

    static func cardMetadata(for keys: [(site: String, dramaID: String)]) -> [String: SDDramaCardMetadata] {
        SDDramaCache.cardMetadata(for: keys, dbURL: coreDBURL)
    }

    static func load(site: String, dramaID: String) -> Entry? {
        SDDramaCache.load(site: site, dramaID: dramaID, dbURL: coreDBURL).map(entry(from:))
    }

    /// 批量读取（审查 P1-④ 配套）：**一次连接**读多部剧——「我的」三分类装配此前
    /// 逐条 load，每条各开各关一次连接（上百部剧就是几百次开关，读放大）。
    /// 返回按 "site#dramaID" 键的字典；读不到的键缺席（与 load 返 nil 同语义）。
    static func rows(for keys: [(site: String, dramaID: String)]) -> [String: Entry] {
        SDDramaCache.rows(for: keys, dbURL: coreDBURL).mapValues(entry(from:))
    }

    /// 追更行（「我的 · 追更」）：连载中的剧按最近抓取倒序，附「最后一集是否已下载」。
    struct ChasingRow {
        let site: String
        let dramaID: String
        let name: String
        let status: String
        let cover: String?
        let lastEpisodeDownloaded: Bool
    }

    static func chasingRows() -> [ChasingRow] {
        SDDramaCache.chasingRows(dbURL: coreDBURL).map {
            ChasingRow(site: $0.site, dramaID: $0.dramaID, name: $0.name, status: $0.status,
                       cover: $0.cover, lastEpisodeDownloaded: $0.lastEpisodeDownloaded)
        }
    }

    /// 详情整包最近一次抓取时间（ISO8601）；从未抓过/列为空返回 nil。
    /// 新鲜度判定用：15 天内不重抓详情（用户拍板 2026-11-13）。
    static func detailFetchedAt(site: String, dramaID: String) -> Date? {
        SDDramaCache.detailFetchedAt(site: site, dramaID: dramaID, dbURL: coreDBURL)
    }

    // MARK: 写 —— 剧集信息 + 集数列表（合并式 upsert，保留下载状态）

    /// 网络刷新返回的剧集信息落库；集数按集 ID 合并式 upsert：
    /// 新集合入、接口已不存在的集删除、既有集的 downloaded/folder 与每集元数据保留不动。
    static func saveInfo(site: String, dramaID: String, info: DramaInfo) {
        let episodes = info.episodes.map {
            SDCachedEpisode(id: $0.id, sort: $0.sort, playable: $0.playable)
        }
        SDDramaCache.saveEpisodeList(site: site, dramaID: dramaID, name: info.name,
                                     updateStatus: info.updateStatus, episodes: episodes,
                                     dbURL: coreDBURL)
        print("PLAYER_DBG [Service] saveInfo \(site)#\(dramaID) episodes=\(info.episodes.count)")
    }

    /// 下载完成回调：该集标记已下载 + 记录落盘目录名（行不存在时补建）
    static func markDownloaded(site: String, dramaID: String, episodeID: Int, folder: String) {
        SDDramaCache.markDownloaded(site: site, dramaID: dramaID, episodeID: episodeID,
                                    folder: folder, dbURL: coreDBURL)
    }

    /// 磁盘对账：以传入的 已下载集号->目录名 映射刷新全部集的 downloaded/folder 标记
    static func reconcileDownloaded(site: String, dramaID: String, folders: [Int: String]) {
        SDDramaCache.reconcileDownloaded(site: site, dramaID: dramaID, foldersBySort: folders,
                                         dbURL: coreDBURL)
    }

    /// 按剧名对账下载镜像（删除路径只知道剧名）：解析到剧身份后按磁盘现状刷新。
    static func reconcileDownloaded(seriesName: String, folders: [Int: String]) {
        guard let identity = seriesIdentity(forSeriesName: seriesName) else {
            print("PLAYER_DBG [Service] reconcile mirror SKIP reason=noIdentity series=\(seriesName)")
            return
        }
        SDDramaCache.reconcileDownloaded(site: identity.site, dramaID: identity.dramaID,
                                         foldersBySort: folders, dbURL: coreDBURL)
        print("PLAYER_DBG [Service] reconcile mirror series=\(seriesName) downloaded=\(folders.keys.sorted())")
    }

    // MARK: 写 —— 页面元数据（封面/简介，DOM 提取）

    /// DOM 提取的页面元数据合并进已有行（cover/intro 存列，原始字段存 page_meta JSON 列）
    static func savePageMeta(site: String, dramaID: String, update: [String: Any]) {
        SDDramaCache.savePageMeta(site: site, dramaID: dramaID, update: update, dbURL: coreDBURL)
    }

    // MARK: 写 —— 详情接口整包落库（schema v2）

    /// 把剧集详情接口的响应**整包**存进 `api_detail`，同时把常用字段提升为列便于查询/展示。
    /// 不动 `name / update_status / fetched_at / page_meta / tags`：它们分别由下载接口与 DOM 收割维护。
    static func saveDetail(site: String, dramaID: String, rawJSON: String, detail: DramaDetailData) {
        let episodes = (detail.episodes ?? []).map { ep in
            SDDetailEpisode(id: ep.id, sort: ep.sort, title: ep.title, duration: ep.duration,
                            resolution: ep.resolution, isNew: ep.isNew ?? false,
                            accessState: ep.access?.state, canPlay: ep.access?.canPlay,
                            contentType: ep.access?.contentType, isTrial: ep.access?.isTrial ?? false)
        }
        let related = (detail.relatedList ?? []).map { item in
            SDRecommendation(videoID: item.videoId, title: item.title, cover: item.cover,
                             tags: item.tags?.joined(separator: " "),
                             playCount: item.playCount, playCountText: item.playCountText,
                             serializeStatusText: item.serializeStatusText,
                             contentAccessType: item.contentAccessType)
        }
        var fields: [String: Any] = [:]
        func put(_ key: String, _ value: Any?) {
            if let value { fields[key] = value }
        }
        put("api_title", detail.title)
        put("score", detail.score)
        put("cover", detail.cover)
        put("social_cover", detail.socialCover)
        put("intro", detail.description)
        put("actor_list", detail.actorList)
        put("original", detail.original)
        put("serialize_status", detail.serializeStatus)
        put("serialize_status_text", detail.serializeStatusText)
        put("episode_count", detail.episodeCount)
        put("play_count", detail.playCount)
        put("play_count_text", detail.playCountText)
        put("like_count", detail.likeCount)
        put("chase_count", detail.chaseCount)
        put("comment_count", detail.commentCount)
        put("collect_count", detail.collectCount)
        put("current_episode_id", detail.currentEpisodeId)
        put("continue_episode_id", detail.continueEpisodeId)
        put("play_duration", detail.playDuration)
        put("resolution", detail.resolution)
        put("video_width", detail.videoWidth)
        put("video_height", detail.videoHeight)
        put("video_orientation", detail.videoOrientation)
        put("is_collected", detail.isCollected)
        put("is_chased", detail.isChased)
        put("content_access_type", detail.contentAccessType)
        put("coin_price", detail.coinPrice)
        put("share_url", detail.shareUrl)
        put("share_title", detail.shareTitle)
        put("share_cover", detail.shareCover)
        put("show_hot_badge", detail.showHotBadge)
        put("show_new", detail.showNew)
        put("show_completed", detail.showCompleted)
        put("show_hot", detail.showHot)
        if let access = jsonObject(detail.access) { fields["access"] = access }
        if let urge = jsonObject(detail.urge) { fields["urge"] = urge }

        SDDramaCache.saveDetail(site: site, dramaID: dramaID, rawJSON: rawJSON, fields: fields,
                                episodes: episodes, related: related, dbURL: coreDBURL)
        print("CACHE OK[saveDetail] \(site)#\(dramaID) bytes=\(rawJSON.count) episodes=\(episodes.count) related=\(related.count)")
    }

    /// 读回整包详情原文（后续要用未提升的字段时从这里解析，不必再发请求）
    static func rawDetail(site: String, dramaID: String) -> String? {
        SDDramaCache.load(site: site, dramaID: dramaID, dbURL: coreDBURL)?.apiDetail
    }

    /// 该剧的推荐剧快照（按接口给的顺序），「为你推荐」专区与本地推荐算法共用。
    /// 封面列存的是密文图床 URL，收割器已按推荐剧 id 落了本地缓存，命中则换成本地文件 URL。
    static func relatedDramas(site: String, dramaID: String) -> [RecommendedDrama] {
        let cached = SDDramaCache.relatedDramas(site: site, dramaID: dramaID, dbURL: coreDBURL)
        let rows = SDDramaCache.enrichedRecommendations(site: site, items: cached, dbURL: coreDBURL)
        var localCoverHits = 0
        let result = rows.compactMap { row -> RecommendedDrama? in
            guard let videoID = row.videoID else { return nil }
            var cover = row.cover
            if let remote = cover, !remote.isEmpty,
               let local = DramaCoverCache.validLocalURL(site: site, dramaID: String(videoID)) {
                cover = local.absoluteString
                localCoverHits += 1
            }
            return RecommendedDrama(
                videoID: videoID,
                title: row.title,
                cover: cover,
                tags: (row.tags ?? "").components(separatedBy: " / ").filter { !$0.isEmpty },
                playCount: row.playCount,
                playCountText: row.playCountText,
                serializeStatusText: row.serializeStatusText,
                contentAccessType: row.contentAccessType)
        }
        print("CACHE OK[relatedDramas] \(site)#\(dramaID) rows=\(result.count) coverLocal=\(localCoverHits)/\(result.count)")
        return result
    }

    /// 读回整包详情并解码，供「剧集档案」展示那些没提升为列的字段。
    /// 解码失败只打日志返回 nil，VM 据此隐藏档案区，绝不编造字段值。
    static func detailData(site: String, dramaID: String) -> DramaDetailData? {
        guard let raw = rawDetail(site: site, dramaID: dramaID),
              let data = raw.data(using: .utf8) else { return nil }
        do {
            return try JSONDecoder().decode(DramaDetailData.self, from: data)
        } catch {
            print("CACHE FAIL[detailData] \(site)#\(dramaID) error=\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: 缓存行 → 领域模型

    /// 从缓存行还原（集数列表为空视为无效缓存，走网络）。
    /// 转换归适配器：`DramaInfo` 保持纯数据，不依赖缓存结构。
    static func dramaInfo(from entry: Entry) -> DramaInfo? {
        guard !entry.episodes.isEmpty else { return nil }
        return DramaInfo(name: entry.name ?? "未知剧集",
                         updateStatus: entry.updateStatus,
                         episodes: entry.episodes)
    }

    // MARK: - 核心模型 → iOS 模型

    private static func entry(from cached: SDCachedDrama) -> Entry {
        var tagsSource: String?
        if let raw = cached.pageMeta,
           let meta = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            tagsSource = meta["tags_source"] as? String
        }
        return Entry(name: cached.name,
                     updateStatus: cached.updateStatus,
                     cover: cached.cover,
                     intro: cached.intro,
                     tags: cached.tags,
                     tagsSource: tagsSource,
                     episodeCount: cached.episodeCount,
                     episodes: cached.episodes.map {
                         ApiDramaEpisode(id: $0.id, sort: $0.sort, playable: $0.playable,
                                         downloaded: $0.downloaded, folder: $0.folder)
                     },
                     fetchedAt: cached.fetchedAt)
    }

    /// 把 Codable 子结构转成 JSONSerialization 能吃的对象（核心 `saveDetail` 的 fields 要求）。
    private static func jsonObject<T: Encodable>(_ value: T?) -> Any? {
        guard let value, let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
