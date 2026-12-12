import Foundation
import SQLite3
import SwiftDownloadCore

// MARK: - 剧集库连接（iOS 侧适配器，schema 归共享包）
//
// 2026-12-12 起建表 / 补列 / user_version / WAL / busy_timeout 的**唯一实现**在
// `SwiftDownloadCore.SDDramaDatabase`（与 iOS 原来的 v4 schema 逐字一致——已用脚本
// 逐表逐列比对过 7 张表的建表列与提升列）。这里只剩 iOS 独有的两件事：
//   1. 打开库后跑一次「旧 UserDefaults → SQLite」数据搬迁（Mac 没有这段历史）；
//   2. 保留原有 API 形状（bind / text / execWrite / fail / transaction），
//      让本轮 161 处调用点无需改动——schema 知识从此不再有两份。
//
// 线程约定沿用：连接按次开关不共享；迁移每进程一次（核心内部加锁）；WAL 由核心设置。

enum DramaDatabase {
    private static let legacyMigratedKey = "EpisodeActions.legacyMigrated"
    /// 旧 UserDefaults 数据搬迁每进程只跑一次
    private nonisolated(unsafe) static var didRunLegacyMigration = false
    private static let legacyLock = NSLock()

    /// 打开库（schema 由核心保证就绪），并跑一次历史数据搬迁
    static func open() -> OpaquePointer? {
        guard let db = SDDramaDatabase.open() else { return nil }
        legacyLock.lock()
        defer { legacyLock.unlock() }
        if !didRunLegacyMigration {
            didRunLegacyMigration = true
            migrateLegacyFavoritesIfNeeded(db)
            migrateLegacyUserDefaultsIfNeeded(db)
        }
        return db
    }

    /// 只保证「旧 UserDefaults → SQLite」搬迁跑过一次，不把连接交给调用方。
    /// 共享包里的 `SDDramaCache` 直连数据库、不会经过 `open()`，缓存适配器在第一次
    /// 取库路径时调用这里，避免行为数据搬迁被绕过。
    static func ensureLegacyMigration() {
        guard let db = open() else { return }
        sqlite3_close(db)
    }

    // MARK: 旧 UserDefaults 行为数据搬迁（v1 的数据部分，与 schema 版本解耦）

    private struct LegacyRecord {
        var liked = false
        var saved = false
        var seconds = 0.0
        var total = 0.0
        var isEmpty: Bool { !liked && !saved && total == 0 }
    }

    private static let legacyLikedPrefix = "DramaPlayer.liked."
    private static let legacySavedPrefix = "DramaPlayer.saved."
    private static let legacyProgressPrefix = "PlaybackProgress."

    /// 旧写法把点赞/收藏按「集目录相对路径」记在 UserDefaults，上一版进度记在 PlaybackProgress.<资源路径>。
    /// 一次性搬进库并删源键；用独立标记门控，避免 schema 版本被提前抬高后搬迁被跳过。
    /// v3：旧 UserDefaults 剧级收藏（key "DramaDetail.favorite.<site#dramaID>"）一次性搬进库。
    /// 独立 UserDefaults 标记门控（与 schema 版本解耦，第 7 条）；只搬 bool=true 的键；
    /// OR IGNORE 不覆盖库里已有的收藏时间；旧键保留不清（读路径永远走库，不回读旧键）
    private static func migrateLegacyFavoritesIfNeeded(_ db: OpaquePointer?) {
        let defaults = UserDefaults.standard
        let flag = "DramaFavorites.legacyMigratedToSQLite"
        guard !defaults.bool(forKey: flag) else { return }
        defer { defaults.set(true, forKey: flag) }
        let prefix = "DramaDetail.favorite."
        var migrated = 0
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix(prefix) && (value as? Bool) == true {
            let targetID = String(key.dropFirst(prefix.count))
            // targetID = "<site>#<dramaID>"，site 内无 #，从右取第一个 # 拆分
            guard let idx = targetID.lastIndex(of: "#") else { continue }
            let site = String(targetID[targetID.startIndex..<idx])
            let dramaID = String(targetID[targetID.index(after: idx)...])
            guard !site.isEmpty, !dramaID.isEmpty else { continue }
            let now = ISO8601DateFormatter().string(from: Date())
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO drama_favorites (site, drama_id, created_at) VALUES (?,?,?);",
                                     -1, &stmt, nil) == SQLITE_OK else {
                fail(db, "legacy favorite prepare \(targetID)")
                continue
            }
            bind(stmt, 1, site)
            bind(stmt, 2, dramaID)
            bind(stmt, 3, now)
            if sqlite3_step(stmt) == SQLITE_DONE { migrated += 1 }
        }
        if migrated > 0 {
            print("CACHE OK[migrate] legacy dramaFavorites migrated=\(migrated)")
        }
    }

    private static func migrateLegacyUserDefaultsIfNeeded(_ db: OpaquePointer?) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: legacyMigratedKey) else { return }

        var records: [String: LegacyRecord] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            if key.hasPrefix(legacyLikedPrefix) || key.hasPrefix(legacySavedPrefix) {
                let prefix = key.hasPrefix(legacyLikedPrefix) ? legacyLikedPrefix : legacySavedPrefix
                let folder = String(key.dropFirst(prefix.count))
                guard !folder.isEmpty, (value as? Bool) == true else { continue }
                let path = folder + "/playlist.m3u8"
                // 集目录早已被删掉的历史标记不搬：搬进去就是一行永远读不到的死数据
                guard FileManager.default.fileExists(atPath: DownloadEngine.downloadsDir.appendingPathComponent(folder).path) else {
                    print("CACHE SKIP[legacy flag] reason=pathMissing \(folder)")
                    continue
                }
                var record = records[path] ?? LegacyRecord()
                if prefix == legacyLikedPrefix { record.liked = true } else { record.saved = true }
                records[path] = record
            } else if key.hasPrefix(legacyProgressPrefix) {
                let path = String(key.dropFirst(legacyProgressPrefix.count))
                let parts = (value as? String)?.split(separator: "|") ?? []
                guard parts.count == 2, let seconds = Double(parts[0]), let total = Double(parts[1]) else { continue }
                var record = records[path] ?? LegacyRecord()
                record.seconds = seconds
                record.total = total
                records[path] = record
            }
        }

        var moved = 0
        var failed = 0
        for (path, record) in records where !record.isEmpty {
            if writeLegacy(db, identity: legacyIdentity(forResourcePath: path), record: record) {
                moved += 1
            } else {
                failed += 1
            }
        }
        // 成功才准动源数据（审查 P1-⑦：旧实现标记无条件置位 + 源键无条件删，
        // 任一条写库失败 = 旧点赞/收藏/进度一次性丢失）。搬迁是幂等的
        // （MAX 合并 + 同值覆写），失败保留源键不置位，下次启动整体重试。
        guard failed == 0 else {
            print("CACHE RETRY[legacy migrate] reason=writeFail moved=\(moved) failed=\(failed) 源键保留，下次启动重试")
            return
        }
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(legacyLikedPrefix) || key.hasPrefix(legacySavedPrefix) || key.hasPrefix(legacyProgressPrefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: legacyMigratedKey)
        print("CACHE OK[legacy migrate] records=\(records.count) moved=\(moved)")
    }

    /// 旧路径 → 新身份：能按剧名+集号反查到服务端 id 就走主表，否则走本地路径表（不猜 id）。
    /// 这里直接用共享包查，不走 `DramaCache` 适配器——适配器首次取库路径会反过来触发搬迁，
    /// 经适配器会形成「搬迁 → 适配器 → 搬迁」的递归。
    private static func legacyIdentity(forResourcePath path: String) -> MediaIdentity {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts.last == "playlist.m3u8",
              let sort = DownloadManager.episodeSort(fromFolderName: parts[parts.count - 2]),
              let series = SDDramaCache.seriesIdentity(forSeriesName: parts[0]),
              let episodeID = series.episodeIDsBySort[sort] else {
            return .localPath(path)
        }
        return .episode(site: series.site, dramaID: series.dramaID, episodeID: episodeID)
    }

    private static func writeLegacy(_ db: OpaquePointer?, identity: MediaIdentity, record: LegacyRecord) -> Bool {
        let now = ISO8601DateFormatter().string(from: Date())
        switch identity {
        case .episode(let site, let dramaID, let episodeID):
            return execWrite(db, """
            INSERT INTO episode_actions (site, drama_id, episode_id, liked, saved, position_seconds, position_total, updated_at)
            VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(site, drama_id, episode_id) DO UPDATE SET
              liked=MAX(liked, excluded.liked), saved=MAX(saved, excluded.saved),
              position_seconds=excluded.position_seconds, position_total=excluded.position_total
            """, what: "legacy ep \(episodeID)") { stmt in
                bind(stmt, 1, site)
                bind(stmt, 2, dramaID)
                sqlite3_bind_int64(stmt, 3, Int64(episodeID))
                sqlite3_bind_int(stmt, 4, record.liked ? 1 : 0)
                sqlite3_bind_int(stmt, 5, record.saved ? 1 : 0)
                sqlite3_bind_double(stmt, 6, record.seconds)
                sqlite3_bind_double(stmt, 7, record.total)
                bind(stmt, 8, now)
            }
        case .localPath(let path):
            return execWrite(db, """
            INSERT INTO local_actions (media_path, liked, saved, position_seconds, position_total, updated_at)
            VALUES (?,?,?,?,?,?)
            ON CONFLICT(media_path) DO UPDATE SET
              liked=MAX(liked, excluded.liked), saved=MAX(saved, excluded.saved),
              position_seconds=excluded.position_seconds, position_total=excluded.position_total
            """, what: "legacy local") { stmt in
                bind(stmt, 1, path)
                sqlite3_bind_int(stmt, 2, record.liked ? 1 : 0)
                sqlite3_bind_int(stmt, 3, record.saved ? 1 : 0)
                sqlite3_bind_double(stmt, 4, record.seconds)
                sqlite3_bind_double(stmt, 5, record.total)
                bind(stmt, 6, now)
            }
        }
    }

    // MARK: 共用低层助手（薄适配到核心 SDBind / execWrite）

    /// BUSY/LOCKED 观测计数（审查 P2-3：WAL 上线后压测锁冲突是否仍发生）。
    /// 只用于日志，计数精度可容忍轻微竞争，不必上锁
    private nonisolated(unsafe) static var busyCount = 0

    static func fail(_ db: OpaquePointer?, _ what: String) {
        let code = db.map { sqlite3_errcode($0) } ?? 0
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "nil"
        if code == SQLITE_BUSY || code == SQLITE_LOCKED {
            busyCount += 1
            print("CACHE FAIL[\(what)]: \(message) [BUSY #\(busyCount)]")
            return
        }
        print("CACHE FAIL[\(what)]: \(message)")
    }

    static func bind(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        SDBind.text(stmt, index, value)
    }

    static func text(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        SDBind.columnText(stmt, index)
    }

    @discardableResult
    static func execWrite(_ db: OpaquePointer?, _ sql: String, what: String,
                          bindValues: (OpaquePointer?) -> Void) -> Bool {
        SDDramaDatabase.execWrite(db, sql, what: what, bindValues: bindValues)
    }

    /// 把一批写语句包进一个事务
    static func transaction(_ db: OpaquePointer?, _ body: () -> Void) {
        sqlite3_exec(db, "BEGIN;", nil, nil, nil)
        body()
        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
    }
}
