import Foundation
import SQLite3

// MARK: - C1 剧级收藏与追更状态（Service，与 iOS DramaFavorites/DramaUpdateStore 同口径）

public enum SDDramaFavorites {

    public static func isFavorite(site: String, dramaID: String, dbURL: URL? = nil) -> Bool {
        guard let db = openDB(dbURL) else { return false }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,
            "SELECT 1 FROM drama_favorites WHERE site=? AND drama_id=? LIMIT 1;",
            -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    /// 收藏 = 有行，取消 = 删行；重复收藏刷新 created_at 供最近收藏排序。
    public static func setFavorite(_ value: Bool, site: String, dramaID: String, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        if value {
            SDDramaDatabase.execWrite(db, """
            INSERT INTO drama_favorites (site, drama_id, created_at) VALUES (?,?,?)
            ON CONFLICT(site, drama_id) DO UPDATE SET created_at=excluded.created_at
            """, what: "favorite set") { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
                SDBind.text(stmt, 3, ISO8601DateFormatter().string(from: Date()))
            }
        } else {
            SDDramaDatabase.execWrite(db,
                "DELETE FROM drama_favorites WHERE site=? AND drama_id=?;",
                what: "favorite unset") { stmt in
                SDBind.text(stmt, 1, site)
                SDBind.text(stmt, 2, dramaID)
            }
            SDDramaUpdate.remove(site: site, dramaID: dramaID, dbURL: dbURL)
        }
    }

    public struct Favorite: Sendable {
        public let site: String
        public let dramaID: String
        public let createdAt: String?
    }

    public static func favorites(dbURL: URL? = nil) -> [Favorite] {
        guard let db = openDB(dbURL) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,
            "SELECT site, drama_id, created_at FROM drama_favorites ORDER BY created_at DESC;",
            -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var result: [Favorite] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(Favorite(site: SDBind.columnText(stmt, 0) ?? "",
                                   dramaID: SDBind.columnText(stmt, 1) ?? "",
                                   createdAt: SDBind.columnText(stmt, 2)))
        }
        return result
    }

    private static func openDB(_ override: URL?) -> OpaquePointer? {
        if let override { return SDDramaDatabase.open(dbURL: override) }
        return SDDramaDatabase.open()
    }
}

/// 收藏剧的更新红点账本：baseline = 用户已确认集号，latest = 线上集号。
/// hasUpdate 由两者现算，不落列（AGENTS 第 7 条：不许两份真相）。
public enum SDDramaUpdate {

    public static func state(site: String, dramaID: String, dbURL: URL? = nil) -> SDUpdateState? {
        guard let db = openDB(dbURL) else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,
            "SELECT baseline_sort, latest_sort FROM drama_update_state WHERE site=? AND drama_id=?;",
            -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SDUpdateState(baselineSort: SDBind.columnInt(stmt, 0) ?? 0,
                             latestSort: SDBind.columnInt(stmt, 1))
    }

    /// 一次连接批量读（Profile 四分类页装配）。
    public static func states(for keys: [(site: String, dramaID: String)], dbURL: URL? = nil)
        -> [String: SDUpdateState] {
        guard !keys.isEmpty, let db = openDB(dbURL) else { return [:] }
        defer { sqlite3_close(db) }
        var result: [String: SDUpdateState] = [:]
        for key in keys {
            let id = "\(key.site)#\(key.dramaID)"
            guard result[id] == nil else { continue }
            if let value = state(site: key.site, dramaID: key.dramaID, db: db) { result[id] = value }
        }
        return result
    }

    /// 检查成功：latest 写线上集号；baseline 只在首次插入时用种子，后续永不被覆盖。
    public static func recordSuccess(site: String, dramaID: String, latestSort: Int,
                                     seedBaseline: Int, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state (site, drama_id, baseline_sort, latest_sort, checked_at, fail_count)
        VALUES (?,?,?,?,?,0)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          latest_sort=excluded.latest_sort, checked_at=excluded.checked_at, fail_count=0
        """, what: "update success") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.int(stmt, 3, max(seedBaseline, 0))
            SDBind.int(stmt, 4, max(latestSort, 0))
            SDBind.text(stmt, 5, ISO8601DateFormatter().string(from: Date()))
        }
    }

    public static func recordFailure(site: String, dramaID: String,
                                     seedBaseline: Int, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state (site, drama_id, baseline_sort, checked_at, fail_count)
        VALUES (?,?,?,?,1)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          checked_at=excluded.checked_at, fail_count=fail_count + 1
        """, what: "update failure") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.int(stmt, 3, max(seedBaseline, 0))
            SDBind.text(stmt, 4, ISO8601DateFormatter().string(from: Date()))
        }
    }

    /// 用户已确认到第 N 集：baseline 只升不降，尚未有行时插入。
    public static func acknowledge(site: String, dramaID: String, sort: Int, dbURL: URL? = nil) {
        guard sort > 0 else { return }
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state (site, drama_id, baseline_sort) VALUES (?,?,?)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          baseline_sort=MAX(baseline_sort, excluded.baseline_sort)
        """, what: "update acknowledge") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
            SDBind.int(stmt, 3, sort)
        }
    }

    public static func remove(site: String, dramaID: String, dbURL: URL? = nil) {
        guard let db = openDB(dbURL) else { return }
        defer { sqlite3_close(db) }
        SDDramaDatabase.execWrite(db,
            "DELETE FROM drama_update_state WHERE site=? AND drama_id=?;",
            what: "update remove") { stmt in
            SDBind.text(stmt, 1, site)
            SDBind.text(stmt, 2, dramaID)
        }
    }

    private static func state(site: String, dramaID: String, db: OpaquePointer?) -> SDUpdateState? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,
            "SELECT baseline_sort, latest_sort FROM drama_update_state WHERE site=? AND drama_id=?;",
            -1, &stmt, nil) == SQLITE_OK else { return nil }
        SDBind.text(stmt, 1, site)
        SDBind.text(stmt, 2, dramaID)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SDUpdateState(baselineSort: SDBind.columnInt(stmt, 0) ?? 0,
                             latestSort: SDBind.columnInt(stmt, 1))
    }

    private static func openDB(_ override: URL?) -> OpaquePointer? {
        if let override { return SDDramaDatabase.open(dbURL: override) }
        return SDDramaDatabase.open()
    }
}
