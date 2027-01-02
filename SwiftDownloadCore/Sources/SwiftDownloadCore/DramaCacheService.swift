import Foundation
import SQLite3
import CryptoKit

// MARK: - C1 剧集元数据缓存（Service，磁盘是下载态唯一账本，这里只存镜像）

/// 按 (site, drama_id) 存剧与集；详情接口整包写 `api_detail`，不挑字段。
/// 连接按次开关、迁移统一走 `SDDramaDatabase.open()`（AGENTS 第 5/7 条）。
public enum SDDramaCache {

    /// 默认库拒绝写入 `.test` 域名（冒烟/单测夹具专用）。
    /// 2026-12-12 用户实报「追更里有个测试剧」：历史上某次冒烟把 `https://smoke.test#42`
    /// 写进了用户默认库，于是「追更」列表里凭空多出一部假剧。
    /// 单测/冒烟都显式传 `dbURL:`（隔离库），所以这里只拦「没传 dbURL = 用户真库」这一种。
    private static func refusesFixture(site: String, dbURL: URL?, what: String) -> Bool {
        guard dbURL == nil, let host = URL(string: site)?.host, host.hasSuffix(".test") else {
            return false
        }
        print("MAC_DBG [Cache] REFUSE fixture site=\(site) what=\(what)（默认库不写测试数据）")
        return true
    }

    public static func load(site: String, dramaID: String, dbURL: URL? = nil) -> SDCachedDrama? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        return load(site: site, dramaID: dramaID, db: db)
    }

    private static func load(site: String, dramaID: String, db: OpaquePointer?) -> SDCachedDrama? {
        var stmt: OpaquePointer?
        let sql = """
        SELECT name, update_status, cover, intro, tags, episode_count,
               api_detail, detail_fetched_at, fetched_at, page_meta
        FROM drama_cache WHERE site=? AND drama_id=?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "cache load info prepare")
            return nil
        }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            sqlite3_finalize(stmt)
            return nil
        }
        var entry = SDCachedDrama(
            name: SDBind.columnText(stmt, 0),
            updateStatus: SDBind.columnText(stmt, 1),
            cover: SDBind.columnText(stmt, 2),
            intro: SDBind.columnText(stmt, 3),
            tags: SDBind.columnText(stmt, 4),
            episodeCount: SDBind.columnInt(stmt, 5),
            apiDetail: SDBind.columnText(stmt, 6),
            detailFetchedAt: SDBind.columnText(stmt, 7),
            fetchedAt: SDBind.columnText(stmt, 8),
            pageMeta: SDBind.columnText(stmt, 9))
        sqlite3_finalize(stmt)
        entry.episodes = episodes(site: site, dramaID: dramaID, db: db)
        return entry
    }

    /// 异端收藏只有最小快照。详情、封面、集列表和追更状态继续由本端生成。
    @discardableResult
    public static func upsertStub(site: String, dramaID: String, name: String, episodeCount: Int?,
                                  dbURL: URL? = nil) -> Bool {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "favorite stub"),
              let db = openDB(dbURL) else { return false }
        defer { sqlite3_close(db) }
        return upsertStub(site: site, dramaID: dramaID, name: name, episodeCount: episodeCount, db: db)
    }

    static func upsertStub(site: String, dramaID: String, name: String, episodeCount: Int?,
                           db: OpaquePointer?) -> Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_cache (site, drama_id, name, episode_count) VALUES (?, ?, ?, ?)
            ON CONFLICT(site, drama_id) DO UPDATE SET
                name = excluded.name, episode_count = COALESCE(drama_cache.episode_count, excluded.episode_count)
            WHERE drama_cache.name IS NULL OR TRIM(drama_cache.name) = '';
            """, what: "favorite stub") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.text(stmt, 3, name)
            SDBind.int(stmt, 4, episodeCount)
        }
    }

    /// 一次连接读多部剧（我的/追更列表装配，避免逐条开关连接）。
    public static func rows(for keys: [(site: String, dramaID: String)], dbURL: URL? = nil)
        -> [String: SDCachedDrama] {
        guard !keys.isEmpty, let db = openDB(dbURL) else { return [:] }
        defer { sqlite3_close(db) }
        var result: [String: SDCachedDrama] = [:]
        for key in keys {
            let id = "\(key.site)#\(key.dramaID)"
            guard result[id] == nil else { continue }
            if let entry = load(site: key.site, dramaID: key.dramaID, db: db) {
                result[id] = entry
            }
        }
        return result
    }

    private static func storageSlot(_ name: String) -> String {
        SDDownloadEngine.macSeriesStem(name).lowercased() + "#" + String(SDDownloadEngine.seasonNumber(fromSeriesName: name))
    }

    private static func isolatedStorageName(_ name: String, site: String, dramaID: String) -> String {
        let digest = SHA256.hash(data: Data((site + "\u{0}" + dramaID).utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        let season = SDDownloadEngine.seasonNumber(fromSeriesName: name)
        let stem = String(SDDownloadEngine.macSeriesStem(name).prefix(40))
        return stem + "_sd" + digest + (season == 1 ? "" : " S\(season)")
    }

    /// 稳定预留一部剧的磁盘名字。已有映射永不因缓存刷新或同名剧出现而改变。
    /// 没有明确所有者的旧同名目录不自动认领/移动；新下载分别分配独立目录。
    public static func storageName(for name: String, site: String, dramaID: String, dbURL: URL? = nil) -> String {
        let fallback = isolatedStorageName(name, site: site, dramaID: dramaID)
        guard !site.isEmpty, !dramaID.isEmpty, let db = openDB(dbURL) else { return fallback }
        defer { sqlite3_close(db) }
        var result = fallback
        let success = SDDramaDatabase.writeTransaction(db) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT name FROM series_storage WHERE site=? AND drama_id=?;", -1, &stmt, nil) == SQLITE_OK else { return false }
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            let state = sqlite3_step(stmt)
            if state == SQLITE_ROW, let stored = SDBind.columnText(stmt, 0) {
                result = stored
                sqlite3_finalize(stmt)
                return true
            }
            sqlite3_finalize(stmt)
            guard state == SQLITE_DONE else { return false }
            stmt = nil
            guard sqlite3_prepare_v2(db, "SELECT site, drama_id, name FROM drama_cache WHERE name IS NOT NULL UNION ALL SELECT site, drama_id, name FROM series_storage;", -1, &stmt, nil) == SQLITE_OK else { return false }
            let slot = storageSlot(name)
            var collision = false
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                if (SDBind.columnText(stmt, 0) != site || SDBind.columnText(stmt, 1) != dramaID),
                   let other = SDBind.columnText(stmt, 2),
                   storageSlot(other) == slot || (SDBind.columnText(stmt, 0) != site &&
                       SDDownloadEngine.macSeriesStem(other).lowercased() == SDDownloadEngine.macSeriesStem(name).lowercased()) {
                    collision = true
                }
                step = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            guard step == SQLITE_DONE else { return false }
            result = collision || SDDownloadEngine.sanitizeTitle(name) == nil ? fallback : name
            return SDDramaDatabase.execWrite(db, "INSERT INTO series_storage(site,drama_id,name,slot) VALUES(?,?,?,?);", what: "reserve series storage") {
                SDBind.text($0, 1, site)
                SDBind.text($0, 2, dramaID)
                SDBind.text($0, 3, result)
                SDBind.text($0, 4, storageSlot(result))
            }
        }
        return success ? result : fallback
    }

    /// 有明确映射优先使用映射；历史同名目录如果无可靠归属，降级为本地路径身份而非最新剧。
    public static func seriesIdentity(forSeriesName name: String, dbURL: URL? = nil) -> SDSeriesIdentity? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        let slot = storageSlot(name)
        let normalized = SDDownloadEngine.sanitizeTitle(name)?.lowercased()
        func matches(_ candidate: String) -> Bool {
            candidate == name || storageSlot(candidate) == slot ||
            (normalized != nil && SDDownloadEngine.sanitizeTitle(candidate)?.lowercased() == normalized)
        }
        func lookup(_ query: String) -> [(String, String)] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var values: [(String, String)] = []
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                if let site = SDBind.columnText(stmt, 0), let id = SDBind.columnText(stmt, 1),
                   let stored = SDBind.columnText(stmt, 2), matches(stored) {
                    values.append((site, id))
                }
                status = sqlite3_step(stmt)
            }
            return status == SQLITE_DONE ? values : []
        }
        let assigned = lookup("SELECT site, drama_id, name FROM series_storage;")
        let candidates = assigned.isEmpty ? lookup("SELECT site, drama_id, name FROM drama_cache WHERE name IS NOT NULL;") : assigned
        guard candidates.count == 1, let resolved = candidates.first else { return nil }
        return seriesIdentity(site: resolved.0, dramaID: resolved.1, dbURL: dbURL)
    }

    /// Native detail is safe only when every downloaded entry has one unambiguous cached episode.
    /// Mac's on-disk group name has its season suffix stripped; match both the physical stem and season.
    /// A missing identity, unknown episode, duplicate sort or mixed-season group stays in the file list.
    public static func downloadedDramaTarget(seriesName: String, episodeSorts: [Int?],
                                             macSeason: Int? = nil, requireCompleteMapping: Bool = true, dbURL: URL? = nil) -> SDDramaTarget? {
        let sorts = episodeSorts.compactMap { $0 }
        if requireCompleteMapping {
            guard !sorts.isEmpty, sorts.count == episodeSorts.count,
                  Set(sorts).count == sorts.count, sorts.allSatisfy({ $0 > 0 }) else { return nil }
        }
        let identity: SDSeriesIdentity?
        if let season = macSeason {
            guard let db = openDB(dbURL) else { return nil }
            defer { sqlite3_close(db) }
            // Explicit storage ownership wins; otherwise consult only unassigned cache rows.
            func matches(_ query: String) -> [(String, String)] {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return [] }
                defer { sqlite3_finalize(stmt) }
                var result: [(String, String)] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let site = SDBind.columnText(stmt, 0), let id = SDBind.columnText(stmt, 1),
                          let name = SDBind.columnText(stmt, 2),
                          SDDownloadEngine.macSeriesStem(name) == seriesName,
                          SDDownloadEngine.seasonNumber(fromSeriesName: name) == season else { continue }
                    result.append((site, id))
                }
                return result
            }
            let assigned = matches("SELECT site,drama_id,name FROM series_storage;")
            let rows = assigned.isEmpty ? matches("""
                SELECT c.site,c.drama_id,c.name FROM drama_cache c
                WHERE c.name IS NOT NULL AND NOT EXISTS (
                    SELECT 1 FROM series_storage s WHERE s.site=c.site AND s.drama_id=c.drama_id);
                """) : assigned
            guard rows.count == 1, let row = rows.first else { return nil }
            identity = seriesIdentity(site: row.0, dramaID: row.1, dbURL: dbURL)
        } else {
            identity = seriesIdentity(forSeriesName: seriesName, dbURL: dbURL)
        }
        guard let identity, (!requireCompleteMapping || sorts.allSatisfy({ identity.episodeIDsBySort[$0] != nil })),
              let cached = load(site: identity.site, dramaID: identity.dramaID, dbURL: dbURL),
              cached.name != nil else { return nil }
        return SDDramaTarget(site: identity.site, dramaID: identity.dramaID, episodeNumber: 1)
    }

    /// 缓存剧摘要列表（「我的」页的追更/历史等分类要用：按 site+dramaID 列出所有抓过的剧）。
    /// 只读摘要列（封面/剧名/连载状态/抓取时间），不拉 episodes（逐剧集太重）。
    public struct CachedSummary: Sendable {
        public let site: String
        public let dramaID: String
        public let name: String?
        public let updateStatus: String?
        public let cover: String?
        public let fetchedAt: String?
    }

    /// 所有缓存剧（按最近抓取倒序）。
    public static func cachedSummaries(dbURL: URL? = nil) -> [CachedSummary] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT site, drama_id, name, update_status, cover, fetched_at
        FROM drama_cache ORDER BY fetched_at DESC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var result: [CachedSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(CachedSummary(site: SDBind.columnText(stmt, 0) ?? "",
                                        dramaID: SDBind.columnText(stmt, 1) ?? "",
                                        name: SDBind.columnText(stmt, 2),
                                        updateStatus: SDBind.columnText(stmt, 3),
                                        cover: SDBind.columnText(stmt, 4),
                                        fetchedAt: SDBind.columnText(stmt, 5)))
        }
        return result
    }

    /// 追更行（「我的 · 追更」用）：连载中（非完结）的剧按最近抓取倒序，
    /// 每部附「最后一集是否已下载」——「已下完」筛选需要它，调用方只装配不写 SQL。
    public struct SDChasingRow: Sendable {
        public let site: String
        public let dramaID: String
        public let name: String
        public let status: String
        public let cover: String?
        /// 最后一集（sort 最大）是否已下载；无剧集行 → false
        public let lastEpisodeDownloaded: Bool

        public init(site: String, dramaID: String, name: String, status: String,
                    cover: String?, lastEpisodeDownloaded: Bool) {
            self.site = site
            self.dramaID = dramaID
            self.name = name
            self.status = status
            self.cover = cover
            self.lastEpisodeDownloaded = lastEpisodeDownloaded
        }
    }

    public static func chasingRows(dbURL: URL? = nil) -> [SDChasingRow] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT site, drama_id, name, update_status, cover, fetched_at,
               (SELECT e.downloaded FROM drama_episodes e
                 WHERE e.site = drama_cache.site AND e.drama_id = drama_cache.drama_id
                 ORDER BY e.sort DESC LIMIT 1) AS last_downloaded
        FROM drama_cache
        WHERE update_status IS NOT NULL AND update_status != ''
          AND update_status NOT LIKE '%完结%' AND update_status NOT LIKE '%全%'
        ORDER BY fetched_at DESC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "chasingRows prepare")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [SDChasingRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(SDChasingRow(site: SDBind.columnText(stmt, 0) ?? "",
                                     dramaID: SDBind.columnText(stmt, 1) ?? "",
                                     name: SDBind.columnText(stmt, 2) ?? "",
                                     status: SDBind.columnText(stmt, 3) ?? "",
                                     cover: SDBind.columnText(stmt, 4),
                                     // 无剧集行时 last_downloaded 为 NULL → 未下完，符合口径
                                     lastEpisodeDownloaded: (SDBind.columnInt(stmt, 6) ?? 0) != 0))
        }
        return rows
    }

    /// 详情整包最近一次抓取时间（detail_fetched_at，ISO8601）；从未抓过返回 nil。
    /// 新鲜度判定用：15 天内不重抓详情（harvesting 的闸门）。
    public static func detailFetchedAt(site: String, dramaID: String, dbURL: URL? = nil) -> Date? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT detail_fetched_at FROM drama_cache WHERE site=? AND drama_id=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        guard sqlite3_step(stmt) == SQLITE_ROW, let raw = SDBind.columnText(stmt, 0) else { return nil }
        return ISO8601DateFormatter().date(from: raw)
    }

    /// 已知 (site, drama_id) 时直接取身份：剧集页入口带 target 过来，不必按剧名猜。
    /// 无剧集行返回 nil（调用方拿不到 集号→集 id 映射时本就无法定位）。
    public static func seriesIdentity(site: String, dramaID: String,
                                      dbURL: URL? = nil) -> SDSeriesIdentity? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        var ids: [Int: Int] = [:]
        var stmt: OpaquePointer?
        let sql = "SELECT episode_id, sort FROM drama_episodes WHERE site=? AND drama_id=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "seriesIdentity episodes prepare")
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        while sqlite3_step(stmt) == SQLITE_ROW {
            let sort = SDBind.columnInt(stmt, 1) ?? 0
            if sort > 0 { ids[sort] = SDBind.columnInt(stmt, 0) ?? 0 }
        }
        guard !ids.isEmpty else { return nil }
        return SDSeriesIdentity(site: site, dramaID: dramaID, episodeIDsBySort: ids)
    }

    /// 全剧总集数：取详情声明与已缓存最大集号的较大者；从未抓过则 nil（不编数）。
    public static func episodeTotal(site: String, dramaID: String, dbURL: URL? = nil) -> Int? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        var declared = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT episode_count FROM drama_cache WHERE site=? AND drama_id=?;",
                              -1, &stmt, nil) == SQLITE_OK {
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            if sqlite3_step(stmt) == SQLITE_ROW { declared = SDBind.columnInt(stmt, 0) ?? 0 }
            sqlite3_finalize(stmt)
        }
        let maxSort = episodes(site: site, dramaID: dramaID, db: db).map(\.sort).max() ?? 0
        let total = max(declared, maxSort)
        return total > 0 ? total : nil
    }

    /// 下载接口返回的集列表合并落库（iOS 剧集页 SWR 用）：只更新 名称/连载状态/抓取时间，
    /// 按集 id 合并式 upsert——新集合入、接口已不存在的集删除、既有集的 downloaded/folder
    /// 与详情接口写入的每集元数据全部保留。
    /// **不能先 DELETE 全表再插**（先删后插 ON CONFLICT 永不触发，下载标记会一起冲掉）；
    /// 也**不能**走 `saveInfo`（那个入口会把 cover/intro/tags/episode_count 一起覆盖成 nil）。
    public static func saveEpisodeList(site: String, dramaID: String, name: String?,
                                       updateStatus: String?, episodes: [SDCachedEpisode],
                                       dbURL: URL? = nil) {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "saveEpisodeList") else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        let newIDs = Set(episodes.map(\.id))
        var vanished: [Int] = []

        let ok = SDDramaDatabase.writeTransaction(db) {
            guard SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_cache (site, drama_id, name, update_status, fetched_at)
            VALUES (?,?,?,?,?)
            ON CONFLICT(site, drama_id) DO UPDATE SET
              name=excluded.name, update_status=excluded.update_status, fetched_at=excluded.fetched_at
            """, what: "episodeList info upsert", bindValues: { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.text(stmt, 3, name)
                SDBind.text(stmt, 4, updateStatus ?? "")
                SDBind.text(stmt, 5, now)
            }) else { return false }

            // 以最新列表为准清掉接口已不存在的集：读现有 id 后逐个删，不 DELETE 全表
            var sel: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT episode_id FROM drama_episodes WHERE site=? AND drama_id=?;",
                                  -1, &sel, nil) == SQLITE_OK {
                SDBind.text(sel, 1, site)
                SDBind.text(sel, 2, dramaID)
                var status = sqlite3_step(sel)
                while status == SQLITE_ROW {
                    let id = SDBind.columnInt(sel, 0) ?? 0
                    if !newIDs.contains(id) { vanished.append(id) }
                    status = sqlite3_step(sel)
                }
                sqlite3_finalize(sel)
                guard status == SQLITE_DONE else { return false }
            } else {
                SDDramaDatabase.fail(db, "episodeList existing prepare")
                sqlite3_finalize(sel)
                return false
            }
            for id in vanished {
                guard SDDramaDatabase.execWrite(db,
                    "DELETE FROM drama_episodes WHERE site=? AND drama_id=? AND episode_id=?;",
                    what: "episodeList drop \(id)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, id)
                }) else { return false }
            }

            for episode in episodes {
                guard SDDramaDatabase.execWrite(db, """
                INSERT INTO drama_episodes (site, drama_id, episode_id, sort, playable, downloaded, folder, updated_at)
                VALUES (?,?,?,?,?,0,NULL,?)
                ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
                  sort=excluded.sort, playable=excluded.playable, updated_at=excluded.updated_at
                """, what: "episodeList upsert \(episode.id)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, episode.id)
                    SDBind.int(stmt, 4, episode.sort)
                    SDBind.int(stmt, 5, episode.playable ? 1 : 0)
                    SDBind.text(stmt, 6, now)
                }) else { return false }
            }
            return true
        }
        guard ok else { return }
        print("MAC_DBG [Cache] saveEpisodeList \(site)#\(dramaID) episodes=\(episodes.count) dropped=\(vanished.count)")
    }

    /// 详情接口整包落库（AGENTS 第 8 条）：原文进 api_detail，常用字段提升为列，
    /// 每集元数据进 drama_episodes，推荐列表整份替换；所有写入共用一次连接。
    public static func saveDetail(site: String, dramaID: String, rawJSON: String,
                                  fields: [String: Any], episodes: [SDDetailEpisode],
                                  related: [SDRecommendation], dbURL: URL? = nil) {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "saveDetail") else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        var names = ["site", "drama_id", "api_detail", "detail_fetched_at"]
        var values: [Any?] = [site, dramaID, rawJSON, now]
        func add(_ name: String, _ value: Any?) {
            names.append(name)
            values.append(value)
        }
        func text(_ name: String) { add(name, fields[name] as? String) }
        func int(_ name: String) { add(name, fields[name] as? Int) }
        func double(_ name: String) { add(name, fields[name] as? Double) }
        func bool(_ name: String) { add(name, SDDramaSession.isTrue(fields[name]) ? 1 : 0) }
        func json(_ name: String) {
            guard let object = fields[name],
                  let data = try? JSONSerialization.data(withJSONObject: object) else {
                add(name, nil)
                return
            }
            add(name, String(data: data, encoding: .utf8))
        }

        text("api_title")
        double("score")
        text("cover")
        text("social_cover")
        text("intro")
        json("actor_list")
        int("original")
        int("serialize_status")
        text("serialize_status_text")
        int("episode_count")
        let card = SDDramaCardMetadata(playCount: fields["play_count"] as? Int, playCountText: fields["play_count_text"] as? String)
        add("play_count", card.playCount)
        add("play_count_text", card.playCountText)
        int("like_count")
        int("chase_count")
        int("comment_count")
        int("collect_count")
        int("current_episode_id")
        int("continue_episode_id")
        int("play_duration")
        text("resolution")
        int("video_width")
        int("video_height")
        text("video_orientation")
        bool("is_collected")
        bool("is_chased")
        text("content_access_type")
        int("coin_price")
        text("share_url")
        text("share_title")
        text("share_cover")
        bool("show_hot_badge")
        bool("show_new")
        bool("show_completed")
        bool("show_hot")
        json("access")
        json("urge")

        // 列名统一映射：access/urge JSON 落到 access_json/urge_json，intro 落到 intro。
        for index in names.indices where names[index] == "access" { names[index] = "access_json" }
        for index in names.indices where names[index] == "urge" { names[index] = "urge_json" }
        let placeholders = Array(repeating: "?", count: names.count).joined(separator: ",")
        // 只排除主键两列；api_detail / detail_fetched_at 必须参与 UPDATE，
        // 否则行先被 saveInfo 建过时，详情整包永远写不进去（2026-12-12 datatest 抓到）。
        let updates = names.dropFirst(2).map { name in
            if name == "play_count" { return "play_count=COALESCE(excluded.play_count,drama_cache.play_count)" }
            if name == "play_count_text" { return "play_count_text=CASE WHEN excluded.play_count IS NOT NULL OR excluded.play_count_text IS NOT NULL THEN excluded.play_count_text ELSE drama_cache.play_count_text END" }
            return "\(name)=excluded.\(name)"
        }.joined(separator: ",")
        _ = SDDramaDatabase.writeTransaction(db) {
            guard SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_cache (\(names.joined(separator: ","))) VALUES (\(placeholders))
            ON CONFLICT(site, drama_id) DO UPDATE SET \(updates)
            """, what: "saveDetail \(dramaID)", bindValues: { stmt in
                for (index, value) in values.enumerated() {
                    let position = Int32(index + 1)
                    if let number = value as? Int { SDBind.int(stmt, position, number) }
                    else if let number = value as? Double { SDBind.double(stmt, position, number) }
                    else { SDBind.text(stmt, position, value as? String) }
                }
            }) else { return false }

            let accessDump = episodes.prefix(14).map {
                "s\($0.sort)=state:\($0.accessState ?? "nil"),can:\($0.canPlay.map { $0 ? "1" : "0" } ?? "?")"
            }.joined(separator: " ")
            print("MAC_DBG [CHECK] saveDetail \(site)#\(dramaID) access [\(accessDump)]")
            for episode in episodes {
                guard SDDramaDatabase.execWrite(db, """
                INSERT INTO drama_episodes (
                  site, drama_id, episode_id, sort, title, duration, resolution, is_new,
                  access_state, can_play, content_type, is_trial, updated_at
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
                  sort=excluded.sort, title=excluded.title, duration=excluded.duration,
                  resolution=excluded.resolution, is_new=excluded.is_new,
                  access_state=excluded.access_state, can_play=excluded.can_play,
                  content_type=excluded.content_type, is_trial=excluded.is_trial,
                  updated_at=excluded.updated_at
                """, what: "saveDetail episode \(episode.id)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, episode.id)
                    SDBind.int(stmt, 4, episode.sort)
                    SDBind.text(stmt, 5, episode.title)
                    SDBind.int(stmt, 6, episode.duration)
                    SDBind.text(stmt, 7, episode.resolution)
                    SDBind.int(stmt, 8, episode.isNew ? 1 : 0)
                    SDBind.text(stmt, 9, episode.accessState)
                    if let canPlay = episode.canPlay { SDBind.int(stmt, 10, canPlay ? 1 : 0) } else {
                        sqlite3_bind_null(stmt, 10)
                    }
                    SDBind.text(stmt, 11, episode.contentType)
                    SDBind.int(stmt, 12, episode.isTrial ? 1 : 0)
                    SDBind.text(stmt, 13, now)
                }) else { return false }
            }

            guard SDDramaDatabase.execWrite(db, "DELETE FROM drama_related WHERE site=? AND drama_id=?;",
                                      what: "saveDetail related clear", bindValues: { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
            }) else { return false }
            for (index, item) in related.enumerated() where item.videoID != nil {
                guard SDDramaDatabase.execWrite(db, """
                INSERT INTO drama_related (
                  site, drama_id, related_video_id, title, cover, tags, play_count,
                  play_count_text, serialize_status_text, content_access_type, position, updated_at
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(site, drama_id, related_video_id) DO UPDATE SET
                  title=excluded.title, cover=excluded.cover, tags=excluded.tags,
                  play_count=excluded.play_count, play_count_text=excluded.play_count_text,
                  serialize_status_text=excluded.serialize_status_text,
                  content_access_type=excluded.content_access_type,
                  position=excluded.position, updated_at=excluded.updated_at
                """, what: "saveDetail related \(index)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, item.videoID)
                    SDBind.text(stmt, 4, item.title)
                    SDBind.text(stmt, 5, item.cover)
                    SDBind.text(stmt, 6, item.tags)
                    SDBind.int(stmt, 7, item.playCount)
                    SDBind.text(stmt, 8, item.playCountText)
                    SDBind.text(stmt, 9, item.serializeStatusText)
                    SDBind.text(stmt, 10, item.contentAccessType)
                    SDBind.int(stmt, 11, index)
                    SDBind.text(stmt, 12, now)
                }) else { return false }
            }
            return true
        }
    }

    // MARK: - 猜你喜欢（drama_related）

    /// 单独写「猜你喜欢」快照（不依赖 saveDetail）：
    /// Mac 的详情数据来自加密 App 接口，响应里没有 related；推荐列表是**网页 DOM 收割**来的，
    /// 所以需要一条独立入口——先清后写，position 保序，与 saveDetail 的 related 分支同表同列。
    /// 记录里指向的集目录/文件已经不在磁盘上的集数（下载页横幅用：
    /// 「另有 N 集在未连接的位置」）。不做全盘扫描，只 stat 库里记过的路径。
    public static func recordedFoldersMissingCount(dbURL: URL? = nil) -> Int {
        guard let db = openDB(dbURL) else { return 0 }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT folder FROM drama_episodes WHERE folder IS NOT NULL AND folder <> '';",
                                 -1, &stmt, nil) == SQLITE_OK else { return 0 }
        var missing = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cString = sqlite3_column_text(stmt, 0) else { continue }
            let path = String(cString: cString)
            if !FileManager.default.fileExists(atPath: path) { missing += 1 }
        }
        print("MAC_DBG [DownloadDir] 记录里缺文件的集数 missing=\(missing)")
        return missing
    }

    /// 已记录下载路径的集（site, dramaID, folder 去重；不判断路径是否存在）。
    /// Mac 下载目录补封面用（按记录认回身份，再 stat 实际目录）。
    public struct RecordedFolder: Sendable {
        public let site: String
        public let dramaID: String
        public let folder: String
    }

    public static func recordedFolders(dbURL: URL? = nil) -> [RecordedFolder] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT DISTINCT site, drama_id, folder FROM drama_episodes
        WHERE folder IS NOT NULL AND folder <> '';
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "recordedFolders prepare")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var result: [RecordedFolder] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let site = SDBind.columnText(stmt, 0),
                  let dramaID = SDBind.columnText(stmt, 1),
                  let folder = SDBind.columnText(stmt, 2) else { continue }
            result.append(RecordedFolder(site: site, dramaID: dramaID, folder: folder))
        }
        return result
    }

    /// 补查标签单独落库，绝不创建详情空壳、重写集列表或改变下载/收藏状态。
    @discardableResult
    static func saveRecommendationTags(site: String, videoID: Int, tags: String, dbURL: URL? = nil) -> Bool {
        guard videoID > 0, !refusesFixture(site: site, dbURL: dbURL, what: "recommendation tags"),
              let db = openDB(dbURL) else { return false }
        defer { sqlite3_close(db) }
        return SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_recommendation_tags (site, drama_id, tags, checked_at) VALUES (?,?,?,?)
            ON CONFLICT(site, drama_id) DO UPDATE SET tags=excluded.tags, checked_at=excluded.checked_at;
            """, what: "recommendation tags") { stmt in
            SDBind.text(stmt, 1, site); SDBind.text(stmt, 2, String(videoID))
            SDBind.text(stmt, 3, SDDramaCardMetadata(tags: tags).tags ?? "")
            sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        }
    }

    public static func saveRelated(site: String, dramaID: String,
                                   items: [SDRecommendation], dbURL: URL? = nil) {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "saveRelated") else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        _ = SDDramaDatabase.writeTransaction(db) {
            guard SDDramaDatabase.execWrite(db, "DELETE FROM drama_related WHERE site=? AND drama_id=?;",
                                      what: "saveRelated clear", bindValues: { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
            }) else { return false }
            var saved = 0
            for (index, raw) in items.enumerated() where raw.videoID != nil {
                let item = raw.normalizedCard
                guard SDDramaDatabase.execWrite(db, """
                INSERT INTO drama_related (
                  site, drama_id, related_video_id, title, cover, tags, play_count,
                  play_count_text, serialize_status_text, content_access_type, position, updated_at
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(site, drama_id, related_video_id) DO UPDATE SET
                  title=excluded.title, cover=excluded.cover, tags=excluded.tags,
                  play_count=excluded.play_count, play_count_text=excluded.play_count_text,
                  serialize_status_text=excluded.serialize_status_text,
                  content_access_type=excluded.content_access_type,
                  position=excluded.position, updated_at=excluded.updated_at
                """, what: "saveRelated \(index)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, item.videoID)
                    SDBind.text(stmt, 4, item.title)
                    SDBind.text(stmt, 5, item.cover)
                    SDBind.text(stmt, 6, item.tags)
                    SDBind.int(stmt, 7, item.playCount)
                    SDBind.text(stmt, 8, item.playCountText)
                    SDBind.text(stmt, 9, item.serializeStatusText)
                    SDBind.text(stmt, 10, item.contentAccessType)
                    SDBind.int(stmt, 11, index)
                    SDBind.text(stmt, 12, now)
                }) else { return false }
                saved += 1
            }
            print("MAC_DBG [Related] saveRelated \(site)#\(dramaID) items=\(saved)")
            return true
        }
    }

    /// 读「猜你喜欢」快照，按 position 保序（与写入口径一致）。
    public static func relatedDramas(site: String, dramaID: String,
                                     dbURL: URL? = nil) -> [SDRecommendation] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT related_video_id, title, cover, tags, play_count, play_count_text,
               serialize_status_text, content_access_type
        FROM drama_related WHERE site=? AND drama_id=?
        ORDER BY position ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "relatedDramas prepare")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        var result: [SDRecommendation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(SDRecommendation(
                videoID: SDBind.columnInt(stmt, 0),
                title: SDBind.columnText(stmt, 1),
                cover: SDBind.columnText(stmt, 2),
                tags: SDBind.columnText(stmt, 3),
                playCount: SDBind.columnInt(stmt, 4),
                playCountText: SDBind.columnText(stmt, 5),
                serializeStatusText: SDBind.columnText(stmt, 6),
                contentAccessType: SDBind.columnText(stmt, 7)).normalizedCard)
        }
        return result
    }

    /// 页面元数据（封面/简介/标签，DOM 收割）合并进已有行：cover/intro 存列，原始字段并入
    /// page_meta JSON。本轮没抓到 tags 时保留旧值；**绝不写空串**——空串会被上层当成
    /// 「已缓存」而永久跳过收割（P7 采集失败不可恢复的 bug），历史空串也归为「无」。
    public static func savePageMeta(site: String, dramaID: String, update: [String: Any],
                                    dbURL: URL? = nil) {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "savePageMeta") else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        var existingCover: String?
        var existingIntro: String?
        var existingTags: String?
        var pageMeta: [String: Any] = [:]
        var stmt: OpaquePointer?
        let sql = "SELECT cover, intro, tags, page_meta FROM drama_cache WHERE site=? AND drama_id=?;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            if sqlite3_step(stmt) == SQLITE_ROW {
                existingCover = SDBind.columnText(stmt, 0)
                existingIntro = SDBind.columnText(stmt, 1)
                existingTags = SDBind.columnText(stmt, 2)
                if let raw = SDBind.columnText(stmt, 3),
                   let old = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
                    pageMeta = old
                }
            }
        } else {
            SDDramaDatabase.fail(db, "savePageMeta prepare")
        }
        sqlite3_finalize(stmt)

        let cover = (update["cover"] as? String) ?? (update["ogImage"] as? String) ?? existingCover ?? ""
        let intro = (update["intro"] as? String) ?? (update["desc"] as? String) ?? existingIntro ?? ""
        let oldTags = existingTags.flatMap { $0.isEmpty ? nil : $0 }
        let newTags = (update["tags"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let tags = newTags ?? oldTags
        for (key, value) in update { pageMeta[key] = value }
        let metaJSON = (try? JSONSerialization.data(withJSONObject: pageMeta, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        SDDramaDatabase.execWrite(db, """
        INSERT INTO drama_cache (site, drama_id, cover, intro, tags, page_meta, fetched_at)
        VALUES (?,?,?,?,?,?,?)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          cover=excluded.cover, intro=excluded.intro, tags=excluded.tags,
          page_meta=excluded.page_meta
        """, what: "savePageMeta upsert") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.text(stmt, 3, cover)
            SDBind.text(stmt, 4, intro)
            SDBind.text(stmt, 5, tags)
            SDBind.text(stmt, 6, metaJSON)
            SDBind.text(stmt, 7, ISO8601DateFormatter().string(from: Date()))
        }
        print("MAC_DBG [Cache] savePageMeta \(site)#\(dramaID) keys=\(update.keys.sorted())")
    }

    /// 保存详情整包：drama_cache 一行 + drama_episodes 按集号 upsert（已下载标记保留）。
    /// `apiDetail` 为接口原始响应字符串；`episodes` 已由站点层过滤/排好序。
    public static func saveInfo(site: String, dramaID: String, name: String?,
                                updateStatus: String?, cover: String?, intro: String?,
                                tags: String?, episodeCount: Int?, apiDetail: String?,
                                pageMeta: String?, episodes: [SDCachedEpisode],
                                dbURL: URL? = nil) {
        guard !refusesFixture(site: site, dbURL: dbURL, what: "saveInfo") else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        let card = SDDramaCardMetadata.fromJSON(apiDetail)
        _ = SDDramaDatabase.writeTransaction(db) {
            guard SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_cache (
              site, drama_id, name, update_status, cover, intro, tags, episode_count,
              api_detail, detail_fetched_at, fetched_at, page_meta, play_count, play_count_text
            ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(site, drama_id) DO UPDATE SET
              name=excluded.name, update_status=excluded.update_status,
              cover=excluded.cover, intro=excluded.intro, tags=COALESCE(NULLIF(excluded.tags,''),drama_cache.tags),
              episode_count=excluded.episode_count, api_detail=excluded.api_detail,
              detail_fetched_at=excluded.detail_fetched_at, fetched_at=excluded.fetched_at,
              page_meta=excluded.page_meta,
              play_count=COALESCE(excluded.play_count,drama_cache.play_count),
              play_count_text=CASE WHEN excluded.play_count IS NOT NULL THEN excluded.play_count_text ELSE drama_cache.play_count_text END
            """, what: "cache saveInfo \(site)#\(dramaID)", bindValues: { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.text(stmt, 3, name)
                SDBind.text(stmt, 4, updateStatus)
                SDBind.text(stmt, 5, cover)
                SDBind.text(stmt, 6, intro)
                SDBind.text(stmt, 7, tags)
                SDBind.int(stmt, 8, episodeCount)
                SDBind.text(stmt, 9, apiDetail)
                SDBind.text(stmt, 10, now)
                SDBind.text(stmt, 11, now)
                SDBind.text(stmt, 12, pageMeta)
                SDBind.int(stmt, 13, card.playCount)
                SDBind.text(stmt, 14, card.playCountText)
            }) else { return false }
            for episode in episodes {
                guard SDDramaDatabase.execWrite(db, """
                INSERT INTO drama_episodes (
                  site, drama_id, episode_id, sort, playable, can_play, is_new, updated_at
                ) VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
                  sort=excluded.sort, playable=excluded.playable, can_play=excluded.can_play,
                  is_new=excluded.is_new, updated_at=excluded.updated_at
                """, what: "cache save episode \(episode.id)", bindValues: { stmt in
                    SDBind.text(stmt, 1, site)
                    SDBind.text(stmt, 2, dramaID)
                    SDBind.int(stmt, 3, episode.id)
                    SDBind.int(stmt, 4, episode.sort)
                    SDBind.int(stmt, 5, episode.playable ? 1 : 0)
                    if let canPlay = episode.canPlay { SDBind.int(stmt, 6, canPlay ? 1 : 0) } else {
                        sqlite3_bind_null(stmt, 6)
                    }
                    SDBind.int(stmt, 7, episode.isNew ? 1 : 0)
                    SDBind.text(stmt, 8, now)
                }) else { return false }
            }
            return true
        }
    }

    /// 下载完成写镜像：磁盘才是权威，这里只记 folder + downloaded=1。
    /// 行不存在时补建（下载回调可能早于任何一次 saveInfo/详情落库），sort 留空，
    /// 等下一次集列表/详情落库补齐；`episodes()` 读取时会跳过 sort 缺失的行。
    public static func markDownloaded(site: String, dramaID: String, episodeID: Int,
                                      folder: String, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db, """
        INSERT INTO drama_episodes (site, drama_id, episode_id, downloaded, folder, updated_at)
        VALUES (?,?,?,1,?,?)
        ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
          downloaded=1, folder=excluded.folder, updated_at=excluded.updated_at
        """, what: "cache markDownloaded \(episodeID)") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.int(stmt, 3, episodeID)
            SDBind.text(stmt, 4, folder)
            SDBind.text(stmt, 5, ISO8601DateFormatter().string(from: Date()))
        }
    }

    /// 单集「取消已下载」写回：删掉本地文件后把镜像复位（downloaded=0, folder=NULL）。
    /// 与 `markDownloaded` 成对；磁盘才是权威，这里只清镜像，不碰文件。
    public static func markNotDownloaded(site: String, dramaID: String, episodeID: Int,
                                         dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db, """
        UPDATE drama_episodes SET downloaded=0, folder=NULL, updated_at=?
        WHERE site=? AND drama_id=? AND episode_id=?;
        """, what: "cache markNotDownloaded \(episodeID)") { stmt in
            SDBind.text(stmt, 1, ISO8601DateFormatter().string(from: Date()))
            SDBind.text(stmt, 2, site)
            SDBind.text(stmt, 3, dramaID)
            SDBind.int(stmt, 4, episodeID)
        }
        print("MAC_DBG [Cache] markNotDownloaded ep=\(episodeID) site=\(site) drama=\(dramaID)")
    }

    /// 用磁盘索引对账下载镜像：旧目录删掉后库里的 downloaded 不能是真。
    public static func reconcileDownloaded(site: String, dramaID: String,
                                           foldersByEpisodeID: [Int: String], dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        reconcile(db: db, site: site, dramaID: dramaID, foldersByEpisodeID: foldersByEpisodeID)
    }

    /// 按集号对账：下载页入口拿到的磁盘索引只有集号（sort），没有服务端集 id。
    /// 先读 集号→集 id，再复用与上面相同的写入，避免调用方自己摸库。
    public static func reconcileDownloaded(site: String, dramaID: String,
                                           foldersBySort: [Int: String], dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        var foldersByEpisodeID: [Int: String] = [:]
        var stmt: OpaquePointer?
        let sql = "SELECT episode_id, sort FROM drama_episodes WHERE site=? AND drama_id=?;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                let episodeID = SDBind.columnInt(stmt, 0) ?? 0
                let sort = SDBind.columnInt(stmt, 1) ?? 0
                if let folder = foldersBySort[sort] { foldersByEpisodeID[episodeID] = folder }
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { sqlite3_finalize(stmt); sqlite3_close(db); return }
        } else {
            SDDramaDatabase.fail(db, "reconcile bySort prepare")
            sqlite3_finalize(stmt); sqlite3_close(db); return
        }
        sqlite3_finalize(stmt)
        sqlite3_close(db)
        reconcileDownloaded(site: site, dramaID: dramaID,
                            foldersByEpisodeID: foldersByEpisodeID, dbURL: dbURL)
    }

    private static func reconcile(db: OpaquePointer?, site: String, dramaID: String,
                                  foldersByEpisodeID: [Int: String]) {
        let now = ISO8601DateFormatter().string(from: Date())
        _ = SDDramaDatabase.writeTransaction(db) {
            guard SDDramaDatabase.execWrite(db, """
            UPDATE drama_episodes SET downloaded=0, folder=NULL, updated_at=?
            WHERE site=? AND drama_id=?;
            """, what: "cache reconcile reset", bindValues: { stmt in
                SDBind.text(stmt, 1, now)
                SDBind.text(stmt, 2, site)
                SDBind.text(stmt, 3, dramaID)
            }) else { return false }
            for (episodeID, folder) in foldersByEpisodeID {
                guard SDDramaDatabase.execWrite(db, """
                UPDATE drama_episodes SET downloaded=1, folder=?, updated_at=?
                WHERE site=? AND drama_id=? AND episode_id=?;
                """, what: "cache reconcile \(episodeID)", bindValues: { stmt in
                    SDBind.text(stmt, 1, folder)
                    SDBind.text(stmt, 2, now)
                    SDBind.text(stmt, 3, site)
                    SDBind.text(stmt, 4, dramaID)
                    SDBind.int(stmt, 5, episodeID)
                }) else { return false }
            }
            return true
        }
    }

    private static func openDB(_ override: URL?) -> OpaquePointer? {
        if let override { return SDDramaDatabase.open(dbURL: override) }
        return SDDramaDatabase.open()
    }

    private static func episodes(site: String, dramaID: String, db: OpaquePointer?) -> [SDCachedEpisode] {
        var stmt: OpaquePointer?
        let sql = """
        SELECT episode_id, sort, playable, COALESCE(can_play, playable), downloaded, folder,
               COALESCE(is_new, 0)
        FROM drama_episodes WHERE site=? AND drama_id=? ORDER BY sort;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        var result: [SDCachedEpisode] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = SDBind.columnInt(stmt, 0) ?? 0
            let sort = SDBind.columnInt(stmt, 1) ?? 0
            guard id > 0, sort > 0 else { continue }
            result.append(SDCachedEpisode(
                id: id, sort: sort,
                playable: (SDBind.columnInt(stmt, 2) ?? 0) != 0,
                canPlay: (SDBind.columnInt(stmt, 3) ?? 0) != 0,
                downloaded: (SDBind.columnInt(stmt, 4) ?? 0) != 0,
                folder: SDBind.columnText(stmt, 5),
                isNew: (SDBind.columnInt(stmt, 6) ?? 0) != 0))
        }
        sqlite3_finalize(stmt)
        return result
    }
}
