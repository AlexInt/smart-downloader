import Foundation
import SQLite3

struct SDFavoriteKey: Hashable {
    let site: String
    let dramaID: String
}

struct SDFavoriteSyncItem: Codable, Equatable {
    let site: String
    let dramaID: String
    let favorite: Bool
    let updatedAt: Int
    var favoritedAt: Int?
    var name: String?
    var episodeCount: Int?

    var key: SDFavoriteKey { SDFavoriteKey(site: site, dramaID: dramaID) }
}

enum SDFavoriteTime {
    static let createdAtMillisecondsSQL = "CAST(ROUND((julianday(created_at) - 2440587.5) * 86400000) AS INTEGER)"

    static func milliseconds(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded(.down)) }

    static func iso8601(_ milliseconds: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

enum SDFavoriteMerge {
    /// 本轮只能确认实际发出去的版本。没有发出的本地修改留到下一轮，届时仍由服务端应用 LWW。
    static func accepts(_ server: SDFavoriteSyncItem, localDirty: Bool, localVersion: Int?, sentVersion: Int?) -> Bool {
        guard localDirty else { return true }
        guard let localVersion, localVersion == sentVersion else { return false }
        return localVersion <= server.updatedAt
    }
}

extension SDDramaFavorites {
    /// 旧库可能存在没有日期的行。它们入库时保留 0，发送前才给出可被服务端接受的时间。
    static func prepareForSync(at now: Int, seedActive: Bool, dbURL: URL) -> Bool {
        guard let db = SDDramaDatabase.open(dbURL: dbURL) else { return false }
        defer { sqlite3_close(db) }
        let condition = seedActive ? "deleted_at IS NULL" : "deleted_at IS NULL AND COALESCE(updated_at, 0) <= 0"
        return SDDramaDatabase.execWrite(db, """
            UPDATE drama_favorites SET dirty = 1,
                updated_at = COALESCE(NULLIF(updated_at, 0),
                    CASE WHEN \(SDFavoriteTime.createdAtMillisecondsSQL) > 0 THEN \(SDFavoriteTime.createdAtMillisecondsSQL) END, ?)
            WHERE \(condition);
            """, what: "favorite queue") { stmt in
            SDBind.int(stmt, 1, now)
        }
    }

    static func pendingChanges(dbURL: URL) -> [SDFavoriteSyncItem]? {
        guard let db = SDDramaDatabase.open(dbURL: dbURL) else { return nil }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT f.site, f.drama_id, f.deleted_at IS NULL, f.updated_at, c.name,
                   COALESCE(c.episode_count, (SELECT MAX(e.sort) FROM drama_episodes e
                            WHERE e.site = f.site AND e.drama_id = f.drama_id)),
                   \(SDFavoriteTime.createdAtMillisecondsSQL.replacingOccurrences(of: "created_at", with: "f.created_at"))
            FROM drama_favorites f LEFT JOIN drama_cache c ON c.site = f.site AND c.drama_id = f.drama_id
            WHERE f.dirty = 1 ORDER BY f.updated_at, f.site, f.drama_id;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            SDDramaDatabase.fail(db, "favorite pending prepare")
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        var changes: [SDFavoriteSyncItem] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            let active = sqlite3_column_int(stmt, 2) == 1
            let name = active ? SDBind.columnText(stmt, 4) : nil
            let count = active ? SDBind.columnInt(stmt, 5) : nil
            let createdAt = active ? SDBind.columnInt(stmt, 6) : nil
            changes.append(SDFavoriteSyncItem(
                site: SDBind.columnText(stmt, 0) ?? "",
                dramaID: SDBind.columnText(stmt, 1) ?? "",
                favorite: active,
                updatedAt: Int(sqlite3_column_int64(stmt, 3)),
                favoritedAt: createdAt.flatMap { $0 > 0 ? $0 : nil },
                name: name.map { String(decoding: $0.utf16.prefix(200), as: UTF16.self) },
                episodeCount: count.flatMap { (0...100_000).contains($0) ? $0 : nil }
            ))
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else {
            SDDramaDatabase.fail(db, "favorite pending read")
            return nil
        }
        return changes
    }

    /// 返回收藏界面是否需要重读。任何写入失败均回滚整批（包括快照）。
    static func applyServerItems(_ items: [SDFavoriteSyncItem], sent: [SDFavoriteSyncItem], dbURL: URL) -> Bool? {
        guard !items.isEmpty else { return false }
        guard let db = SDDramaDatabase.open(dbURL: dbURL) else { return nil }
        defer { sqlite3_close(db) }
        let sentVersions = Dictionary(uniqueKeysWithValues: sent.map { ($0.key, $0.updatedAt) })
        var changed = false
        var skipped = 0
        let read = "SELECT created_at, updated_at, deleted_at, dirty FROM drama_favorites WHERE site = ? AND drama_id = ?;"
        let write = """
            INSERT INTO drama_favorites (site, drama_id, created_at, updated_at, deleted_at, dirty)
            VALUES (?, ?, ?, ?, ?, 0)
            ON CONFLICT(site, drama_id) DO UPDATE SET created_at = excluded.created_at,
                updated_at = excluded.updated_at, deleted_at = excluded.deleted_at, dirty = 0;
            """
        let succeeded = SDDramaDatabase.writeTransaction(db) {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, read, -1, &stmt, nil) == SQLITE_OK else { return false }
            for item in items {
                SDBind.text(stmt, 1, item.site)
                SDBind.text(stmt, 2, item.dramaID)
                let status = sqlite3_step(stmt)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { return false }
                let existed = status == SQLITE_ROW
                let localDate = existed ? SDBind.columnText(stmt, 0) : nil
                let localVersion = existed ? SDBind.columnInt(stmt, 1) : nil
                let wasFavorite = existed && SDBind.columnInt(stmt, 2) == nil
                let localDirty = existed && (sqlite3_column_int(stmt, 3) == 1 || (wasFavorite && localVersion == nil))
                sqlite3_reset(stmt)
                guard SDFavoriteMerge.accepts(item, localDirty: localDirty, localVersion: localVersion,
                                               sentVersion: sentVersions[item.key]) else {
                    skipped += 1
                    continue
                }

                let date = item.favoritedAt.map(SDFavoriteTime.iso8601) ?? localDate
                guard SDDramaDatabase.execWrite(db, write, what: "favorite apply", bindValues: { writeStmt in
                    SDBind.text(writeStmt, 1, item.site)
                    SDBind.text(writeStmt, 2, item.dramaID)
                    SDBind.text(writeStmt, 3, date)
                    SDBind.int(writeStmt, 4, item.updatedAt)
                    SDBind.int(writeStmt, 5, item.favorite ? nil : item.updatedAt)
                }) else { return false }
                changed = changed || wasFavorite != item.favorite || (item.favorite && date != localDate)
                if item.favorite, let name = item.name,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard SDDramaCache.upsertStub(site: item.site, dramaID: item.dramaID, name: name,
                                                  episodeCount: item.episodeCount, db: db) else { return false }
                    changed = changed || sqlite3_changes(db) > 0
                }
                if wasFavorite && !item.favorite {
                    guard SDDramaUpdate.remove(site: item.site, dramaID: item.dramaID, db: db) else { return false }
                }
            }
            return true
        }
        print("FAVORITE_SYNC apply items=\(items.count) deferred=\(skipped) saved=\(succeeded) visibleChange=\(changed)")
        return succeeded ? changed : nil
    }
}
