import Foundation
import SQLite3

// MARK: - 剧集库统一连接与迁移
//
// 同一个 drama_cache.sqlite3，schema 与 iOS 逐字一致——以后两端共用同一份数据结构，
// 迁移逻辑（建表 / 补列 / user_version）也一致。差异只有两点：
//  1. iOS 的「旧 UserDefaults 行为数据搬迁」不搬（Mac 没有那段历史）
//  2. 库路径默认放 Application Support（macOS 惯例），SMARTDOWNLOADER_DIR 仍可重定向
//
// 线程约定与 iOS 相同：WAL + busy_timeout 1000ms；连接按次开关不共享；迁移每进程一次加锁。

let SD_SQLITE_TRANSIENT = unsafeBitCast(OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

public enum SDDramaDatabase {
    public static let schemaVersion = 7
    private static let cacheDBName = "drama_cache.sqlite3"
    private static var migrated = false
    private static let migrationLock = NSLock()

    /// 数据库文件路径（SMARTDOWNLOADER_DIR 优先；默认 Application Support/SmartDownloader）
    public static func dbURL(fileManager: FileManager = .default) -> URL {
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true).appendingPathComponent(cacheDBName)
        }
        #if os(macOS)
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SmartDownloader", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(cacheDBName)
        #else
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(cacheDBName)
        #endif
    }

    /// 打开库并确保 schema 就绪（每进程只迁移一次）
    public static func open(dbURL: URL? = nil) -> OpaquePointer? {
        var db: OpaquePointer?
        let url = dbURL ?? Self.dbURL()
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            fail(db, "open")
            return nil
        }
        sqlite3_busy_timeout(db, 1000)
        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        migrationLock.lock()
        defer { migrationLock.unlock() }
        let version = userVersion(db)
        if !migrated || version < schemaVersion {
            guard migrate(db, from: version) else {
                sqlite3_close(db)
                return nil
            }
            migrated = true
        }
        return db
    }

    static func fail(_ db: OpaquePointer?, _ op: String) {
        var message = "?"
        if let db { message = String(cString: sqlite3_errmsg(db)) }
        print("CACHE FAIL[\(op)] \(message)")
    }

    /// 打开共享库；默认路径遵循 `SMARTDOWNLOADER_DIR` / 平台惯例（C1）。
    /// 注意：测试通过 `open(dbURL:)` 传入临时库，业务 Service 一律走无参版本。
    public static func open() -> OpaquePointer? { open(dbURL: dbURL()) }

    /// 整库唯一的迁移入口。CREATE IF NOT EXISTS + 缺列补列保证幂等，绝不靠版本号判断列。
    public static func ensureMigrated(dbURL: URL) {
        guard let db = open(dbURL: dbURL) else { return }
        sqlite3_close(db)
    }

    /// 简单事务包裹（与 iOS 原 `DramaDatabase.transaction` 同形）：BEGIN → body → COMMIT。
    public static func transaction(_ db: OpaquePointer?, _ body: () -> Void) {
        sqlite3_exec(db, "BEGIN;", nil, nil, nil)
        body()
        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
    }

    /// 同步与迁移先取写锁，保证读到的行和随后写入的行属于同一个事务。
    static func writeTransaction(_ db: OpaquePointer?, _ body: () -> Bool) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            fail(db, "begin write transaction")
            return false
        }
        if body(), sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK { return true }
        fail(db, "rollback write transaction")
        sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
        return false
    }

    @discardableResult
    public static func execWrite(_ db: OpaquePointer?, _ sql: String, what: String,
                                 bindValues: (OpaquePointer?) -> Void) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            fail(db, "\(what) prepare")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindValues(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            fail(db, "\(what) step")
            return false
        }
        return true
    }

    // MARK: 迁移

    private static func migrate(_ db: OpaquePointer?, from version: Int) -> Bool {
        let migrated = writeTransaction(db) {
            guard createBaseTables(db) else { return false }
            addMissingColumns(db)
            let favorites = [("updated_at", "INTEGER"), ("deleted_at", "INTEGER"),
                             ("dirty", "INTEGER NOT NULL DEFAULT 0")]
            addColumns(db, table: "drama_favorites", columns: favorites)
            guard version < schemaVersion else { return true }
            if version < 6, !execWrite(db, """
                UPDATE drama_favorites SET
                    updated_at = COALESCE(\(SDFavoriteTime.createdAtMillisecondsSQL), 0), dirty = 1
                WHERE updated_at IS NULL AND deleted_at IS NULL;
                """, what: "favorite migration", bindValues: { _ in }) { return false }
            return sqlite3_exec(db, "PRAGMA user_version = \(schemaVersion);", nil, nil, nil) == SQLITE_OK
        }
        if migrated, version < schemaVersion {
            print("CACHE OK[migrate] user_version \(version) -> \(schemaVersion)")
        }
        return migrated
    }

    private static func userVersion(_ db: OpaquePointer?) -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private static func createBaseTables(_ db: OpaquePointer?) -> Bool {
        let schema = """
        CREATE TABLE IF NOT EXISTS series_storage (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            name TEXT NOT NULL,
            slot TEXT NOT NULL UNIQUE,
            PRIMARY KEY (site, drama_id)
        );
        CREATE TABLE IF NOT EXISTS drama_cache (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            name TEXT, update_status TEXT, cover TEXT, intro TEXT,
            page_meta TEXT, fetched_at TEXT,
            PRIMARY KEY (site, drama_id)
        );
        CREATE TABLE IF NOT EXISTS drama_episodes (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            episode_id INTEGER NOT NULL,
            sort INTEGER, playable INTEGER,
            downloaded INTEGER DEFAULT 0,
            folder TEXT, updated_at TEXT,
            PRIMARY KEY (site, drama_id, episode_id)
        );
        CREATE TABLE IF NOT EXISTS episode_actions (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            episode_id INTEGER NOT NULL,
            liked INTEGER NOT NULL DEFAULT 0,
            saved INTEGER NOT NULL DEFAULT 0,
            position_seconds REAL NOT NULL DEFAULT 0,
            position_total REAL NOT NULL DEFAULT 0,
            updated_at TEXT,
            PRIMARY KEY (site, drama_id, episode_id)
        );
        CREATE TABLE IF NOT EXISTS local_actions (
            media_path TEXT NOT NULL PRIMARY KEY,
            liked INTEGER NOT NULL DEFAULT 0,
            saved INTEGER NOT NULL DEFAULT 0,
            position_seconds REAL NOT NULL DEFAULT 0,
            position_total REAL NOT NULL DEFAULT 0,
            updated_at TEXT
        );
        CREATE TABLE IF NOT EXISTS drama_related (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            related_video_id INTEGER NOT NULL,
            title TEXT, cover TEXT, tags TEXT,
            play_count INTEGER, play_count_text TEXT,
            serialize_status_text TEXT, content_access_type TEXT,
            position INTEGER, updated_at TEXT,
            PRIMARY KEY (site, drama_id, related_video_id)
        );
        CREATE TABLE IF NOT EXISTS drama_recommendation_tags (
            site TEXT NOT NULL, drama_id TEXT NOT NULL, tags TEXT NOT NULL,
            checked_at REAL NOT NULL, PRIMARY KEY (site, drama_id)
        );
        CREATE TABLE IF NOT EXISTS drama_favorites (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            created_at TEXT,
            PRIMARY KEY (site, drama_id)
        );
        CREATE TABLE IF NOT EXISTS drama_update_state (
            site TEXT NOT NULL,
            drama_id TEXT NOT NULL,
            baseline_sort INTEGER NOT NULL DEFAULT 0,
            latest_sort INTEGER,
            latest_status TEXT,
            checked_at TEXT,
            fail_count INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (site, drama_id)
        );
        """
        if sqlite3_exec(db, schema, nil, nil, nil) != SQLITE_OK {
            fail(db, "base schema")
            return false
        }
        if !columnNames(db, table: "drama_cache").contains("tags") {
            if sqlite3_exec(db, "ALTER TABLE drama_cache ADD COLUMN tags TEXT;", nil, nil, nil) != SQLITE_OK {
                fail(db, "add column drama_cache.tags TEXT")
                return false
            }
        }
        return true
    }

    /// v2：详情接口整包落库需要的列。逐列查 table_info 再 ALTER，缺哪列补哪列
    private static func addMissingColumns(_ db: OpaquePointer?) {
        let dramaColumns: [(String, String)] = [
            ("api_detail", "TEXT"),
            ("detail_fetched_at", "TEXT"),
            ("api_title", "TEXT"),
            ("score", "REAL"),
            ("social_cover", "TEXT"),
            ("actor_list", "TEXT"),
            ("original", "INTEGER"),
            ("serialize_status", "INTEGER"),
            ("serialize_status_text", "TEXT"),
            ("episode_count", "INTEGER"),
            ("play_count", "INTEGER"),
            ("play_count_text", "TEXT"),
            ("like_count", "INTEGER"),
            ("chase_count", "INTEGER"),
            ("comment_count", "INTEGER"),
            ("collect_count", "INTEGER"),
            ("current_episode_id", "INTEGER"),
            ("continue_episode_id", "INTEGER"),
            ("play_duration", "INTEGER"),
            ("resolution", "TEXT"),
            ("video_width", "INTEGER"),
            ("video_height", "INTEGER"),
            ("video_orientation", "TEXT"),
            ("is_collected", "INTEGER"),
            ("is_chased", "INTEGER"),
            ("content_access_type", "TEXT"),
            ("coin_price", "INTEGER"),
            ("share_url", "TEXT"),
            ("share_title", "TEXT"),
            ("share_cover", "TEXT"),
            ("show_hot_badge", "INTEGER"),
            ("show_new", "INTEGER"),
            ("show_completed", "INTEGER"),
            ("show_hot", "INTEGER"),
            ("access_json", "TEXT"),
            ("urge_json", "TEXT"),
        ]
        let episodeColumns: [(String, String)] = [
            ("title", "TEXT"),
            ("duration", "INTEGER"),
            ("resolution", "TEXT"),
            ("is_new", "INTEGER"),
            ("access_state", "TEXT"),
            ("can_play", "INTEGER"),
            ("content_type", "TEXT"),
            ("is_trial", "INTEGER"),
        ]
        addColumns(db, table: "drama_cache", columns: dramaColumns)
        addColumns(db, table: "drama_episodes", columns: episodeColumns)
    }

    private static func addColumns(_ db: OpaquePointer?, table: String, columns: [(String, String)]) {
        let existing = columnNames(db, table: table)
        for (name, type) in columns where !existing.contains(name) {
            if sqlite3_exec(db, "ALTER TABLE \(table) ADD COLUMN \(name) \(type);", nil, nil, nil) != SQLITE_OK {
                fail(db, "add column \(table).\(name)")
            } else {
                print("CACHE OK[migrate] add column \(table).\(name) \(type)")
            }
        }
    }

    private static func columnNames(_ db: OpaquePointer?, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK else { return [] }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) { names.insert(String(cString: c)) }
        }
        return names
    }
}

// MARK: - 绑定工具（跨 Service 共用的 SQLite 小件）

public enum SDBind {
    public static func text(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SD_SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    public static func int(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    public static func double(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    public static func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: c)
    }

    public static func columnInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(stmt, index))
    }

    public static func columnDouble(_ stmt: OpaquePointer?, _ index: Int32) -> Double? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
            ? nil : sqlite3_column_double(stmt, index)
    }
}
