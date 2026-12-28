import Foundation
import SQLite3

// MARK: - C1 集级行为数据（点赞 / 收藏 / 进度），与 iOS EpisodeActionsStore 同口径

public enum SDEpisodeActions {

    public static func actions(for identity: SDMediaIdentity, dbURL: URL? = nil) -> SDActions {
        guard let db = openDB(dbURL) else { return SDActions() }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL(for: identity), -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "actions read prepare")
            return SDActions()
        }
        defer { sqlite3_finalize(stmt) }
        bindKeys(identity, to: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return SDActions() }
        return SDActions(liked: (SDBind.columnInt(stmt, 0) ?? 0) != 0,
                         saved: (SDBind.columnInt(stmt, 1) ?? 0) != 0,
                         positionSeconds: SDBind.columnDouble(stmt, 2) ?? 0,
                         positionTotal: SDBind.columnDouble(stmt, 3) ?? 0)
    }

    public static func episodeActions(site: String, dramaID: String, dbURL: URL? = nil) -> [Int: SDActions] {
        guard let db = openDB(dbURL) else { return [:] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT episode_id, liked, saved, position_seconds, position_total
        FROM episode_actions WHERE site=? AND drama_id=?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        var result: [Int: SDActions] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            result[SDBind.columnInt(stmt, 0) ?? 0] = SDActions(
                liked: (SDBind.columnInt(stmt, 1) ?? 0) != 0,
                saved: (SDBind.columnInt(stmt, 2) ?? 0) != 0,
                positionSeconds: SDBind.columnDouble(stmt, 3) ?? 0,
                positionTotal: SDBind.columnDouble(stmt, 4) ?? 0)
        }
        sqlite3_finalize(stmt)
        return result
    }

    /// 本地兜底表全量：资源路径 → 行为。
    public static func allLocalActions(dbURL: URL? = nil) -> [String: SDActions] {
        guard let db = openDB(dbURL) else { return [:] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT media_path, liked, saved, position_seconds, position_total FROM local_actions;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        var result: [String: SDActions] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let path = SDBind.columnText(stmt, 0) else { continue }
            result[path] = SDActions(liked: (SDBind.columnInt(stmt, 1) ?? 0) != 0,
                                     saved: (SDBind.columnInt(stmt, 2) ?? 0) != 0,
                                     positionSeconds: SDBind.columnDouble(stmt, 3) ?? 0,
                                     positionTotal: SDBind.columnDouble(stmt, 4) ?? 0)
        }
        sqlite3_finalize(stmt)
        return result
    }

    /// 看过的剧：按最近观看倒序（有进度、能 JOIN 出集号的才返回）。
    public struct DramaWatch: Sendable {
        public let site: String
        public let dramaID: String
        public let lastSort: Int
        public let lastAt: String?
    }

    public static func watchedDramas(dbURL: URL? = nil) -> [DramaWatch] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        return queryDramaWatch(db, """
        SELECT site, drama_id, sort, updated_at FROM (
            SELECT a.site, a.drama_id, e.sort, a.updated_at,
                   ROW_NUMBER() OVER (PARTITION BY a.site, a.drama_id ORDER BY a.updated_at DESC, e.sort DESC) AS rank
            FROM episode_actions a
            JOIN drama_episodes e ON e.site=a.site AND e.drama_id=a.drama_id AND e.episode_id=a.episode_id
            WHERE a.position_total > 0
        ) WHERE rank=1 ORDER BY updated_at DESC;
        """)
    }

    public static func likedDramas(dbURL: URL? = nil) -> [DramaWatch] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        return queryDramaWatch(db, """
        SELECT site, drama_id, 0, MAX(updated_at) FROM episode_actions
        WHERE liked=1 GROUP BY site, drama_id ORDER BY MAX(updated_at) DESC;
        """)
    }

    public static func setLiked(_ value: Bool, for identity: SDMediaIdentity, dbURL: URL? = nil) {
        writeFlag("liked", value, for: identity, dbURL: dbURL)
    }

    public static func setSaved(_ value: Bool, for identity: SDMediaIdentity, dbURL: URL? = nil) {
        writeFlag("saved", value, for: identity, dbURL: dbURL)
    }

    /// 播放位置落库：只在暂停 / 切集 / 退出 / 进后台等关键时机调用。
    public static func savePosition(seconds: Double, total: Double,
                                    for identity: SDMediaIdentity, dbURL: URL? = nil) {
        guard seconds.isFinite, seconds >= 0, total.isFinite, total > 0 else {
            print("CACHE SKIP[savePosition] reason=badValue s=\(seconds) total=\(total) id=\(identity.label)")
            return
        }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            SDDramaDatabase.execWrite(db, """
            INSERT INTO episode_actions (site, drama_id, episode_id, position_seconds, position_total, updated_at)
            VALUES (?,?,?,?,?,?)
            ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
              position_seconds=excluded.position_seconds, position_total=excluded.position_total,
              updated_at=excluded.updated_at
            """, what: "savePosition ep \(episodeID)") { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.int(stmt, 3, episodeID)
                SDBind.double(stmt, 4, seconds)
                SDBind.double(stmt, 5, total)
                SDBind.text(stmt, 6, now)
            }
        case .localPath(let path):
            SDDramaDatabase.execWrite(db, """
            INSERT INTO local_actions (media_path, position_seconds, position_total, updated_at)
            VALUES (?,?,?,?)
            ON CONFLICT(media_path) DO UPDATE SET
              position_seconds=excluded.position_seconds, position_total=excluded.position_total,
              updated_at=excluded.updated_at
            """, what: "savePosition local") { stmt in
                SDBind.text(stmt, 1, path)
                SDBind.double(stmt, 2, seconds)
                SDBind.double(stmt, 3, total)
                SDBind.text(stmt, 4, now)
            }
        }
        print("CACHE OK[savePosition] id=\(identity.label) s=\(Int(seconds)) total=\(Int(total))")
    }

    /// 删除资源时清掉行为数据，避免历史条目残留。
    public static func removeActions(for identity: SDMediaIdentity, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            SDDramaDatabase.execWrite(db,
                "DELETE FROM episode_actions WHERE site=? AND drama_id=? AND episode_id=?;",
                what: "remove episode actions") { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.int(stmt, 3, episodeID)
            }
        case .localPath(let path):
            SDDramaDatabase.execWrite(db, "DELETE FROM local_actions WHERE media_path=?;",
                                      what: "remove local actions") { stmt in
                SDBind.text(stmt, 1, path)
            }
        }
    }

    /// 资源 URL → 相对下载根目录的路径（本地表主键）。
    public static func relativePath(for url: URL,
                                    root: URL = SDDownloadEngine.downloadsDir()) -> String {
        let file = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        return file.hasPrefix(base + "/") ? String(file.dropFirst(base.count + 1)) : file
    }

    /// 行为数据归属唯一算法：有 (site, dramaID, sort) 映射走主表，否则退回资源路径。
    public static func identity(series: SDSeriesIdentity?, sort: Int, playlistURL: URL?)
        -> SDMediaIdentity {
        if let series, let episodeID = series.episodeIDsBySort[sort], episodeID > 0 {
            return .episode(site: series.site, dramaID: series.dramaID, episodeID: episodeID)
        }
        if let playlistURL { return .localPath(relativePath(for: playlistURL)) }
        return .localPath("/unassigned/\(sort)")
    }

    public static func identity(seriesName: String?, sort: Int?, playlistURL: URL?,
                                dbURL: URL? = nil) -> SDMediaIdentity {
        guard let sort else {
            return playlistURL.map { .localPath(relativePath(for: $0)) } ?? .localPath("/unassigned/0")
        }
        let series = seriesName.flatMap { SDDramaCache.seriesIdentity(forSeriesName: $0, dbURL: dbURL) }
        return identity(series: series, sort: sort, playlistURL: playlistURL)
    }

    private static func openDB(_ override: URL?) -> OpaquePointer? {
        if let override { return SDDramaDatabase.open(dbURL: override) }
        return SDDramaDatabase.open()
    }

    private static func selectSQL(for identity: SDMediaIdentity) -> String {
        switch identity {
        case .episode:
            return "SELECT liked, saved, position_seconds, position_total FROM episode_actions WHERE site=? AND drama_id=? AND episode_id=?;"
        case .localPath:
            return "SELECT liked, saved, position_seconds, position_total FROM local_actions WHERE media_path=?;"
        }
    }

    private static func bindKeys(_ identity: SDMediaIdentity, to stmt: OpaquePointer?) {
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.int(stmt, 3, episodeID)
        case .localPath(let path):
            SDBind.text(stmt, 1, path)
        }
    }

    private static func queryDramaWatch(_ db: OpaquePointer?, _ sql: String) -> [DramaWatch] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "dramaWatch prepare")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var result: [DramaWatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(DramaWatch(site: SDBind.columnText(stmt, 0) ?? "",
                                     dramaID: SDBind.columnText(stmt, 1) ?? "",
                                     lastSort: SDBind.columnInt(stmt, 2) ?? 0,
                                     lastAt: SDBind.columnText(stmt, 3)))
        }
        return result
    }

    private static func writeFlag(_ column: String, _ value: Bool,
                                  for identity: SDMediaIdentity, dbURL: URL?) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            SDDramaDatabase.execWrite(db, """
            INSERT INTO episode_actions (site, drama_id, episode_id, \(column), updated_at) VALUES (?,?,?,?,?)
            ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
              \(column)=excluded.\(column), updated_at=excluded.updated_at
            """, what: "actions \(column) episode") { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.int(stmt, 3, episodeID)
                SDBind.int(stmt, 4, value ? 1 : 0)
                SDBind.text(stmt, 5, now)
            }
        case .localPath(let path):
            SDDramaDatabase.execWrite(db, """
            INSERT INTO local_actions (media_path, \(column), updated_at) VALUES (?,?,?)
            ON CONFLICT(media_path) DO UPDATE SET
              \(column)=excluded.\(column), updated_at=excluded.updated_at
            """, what: "actions \(column) local") { stmt in
                SDBind.text(stmt, 1, path)
                SDBind.int(stmt, 2, value ? 1 : 0)
                SDBind.text(stmt, 3, now)
            }
        }
        print("CACHE OK[actions] \(column)=\(value) id=\(identity.label)")
    }
}
