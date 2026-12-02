import XCTest
import SQLite3
@testable import SwiftDownloadCore

/// 剧集库 schema 与基础读写验证（临时库文件）
final class DramaDatabaseTests: XCTestCase {
    private var dbURL: URL!

    override func setUpWithError() throws {
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sdrama-\(UUID().uuidString).sqlite3")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dbURL)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + "-shm"))
    }

    func testMigrateCreatesTablesAndVersion() throws {
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        let version = sqlite3_exec(db, "SELECT 1;", nil, nil, nil) == SQLITE_OK
        XCTAssertTrue(version)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil)
        sqlite3_step(stmt)
        XCTAssertEqual(SDBind.columnInt(stmt, 0), SDDramaDatabase.schemaVersion)
        for table in ["drama_cache", "drama_episodes", "episode_actions", "local_actions",
                      "drama_related", "drama_favorites", "drama_update_state"] {
            let names = tableColumns(db, table)
            XCTAssertFalse(names.isEmpty, "表 \(table) 应存在")
        }
    }

    func testCacheRoundTrip() throws {
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db,
            "INSERT OR REPLACE INTO drama_cache (site, drama_id, name, update_status, cover, intro, fetched_at) VALUES (?,?,?,?,?,?,?);",
            -1, &stmt, nil)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "999")
        SDBind.text(stmt, 3, "测试剧")
        SDBind.text(stmt, 4, "更新中")
        SDBind.text(stmt, 5, "https://smoke.test/cover.jpg")
        SDBind.text(stmt, 6, "简介文本")
        SDBind.text(stmt, 7, now)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        sqlite3_prepare_v2(db,
            "SELECT name, cover FROM drama_cache WHERE site=? AND drama_id=?;", -1, &stmt, nil)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "999")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "测试剧")
        XCTAssertEqual(SDBind.columnText(stmt, 1), "https://smoke.test/cover.jpg")
        sqlite3_finalize(stmt)

        // 行为数据 round-trip
        sqlite3_prepare_v2(db,
            "INSERT OR REPLACE INTO episode_actions (site, drama_id, episode_id, liked, saved, position_seconds, position_total, updated_at) VALUES (?,?,?,?,?,?,?,?);",
            -1, &stmt, nil)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "999")
        SDBind.int(stmt, 3, 11)
        SDBind.int(stmt, 4, 1)
        SDBind.int(stmt, 5, 0)
        SDBind.double(stmt, 6, 42.5)
        SDBind.double(stmt, 7, 1800)
        SDBind.text(stmt, 8, now)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        sqlite3_prepare_v2(db,
            "SELECT liked, position_seconds FROM episode_actions WHERE site=? AND drama_id=? AND episode_id=?;",
            -1, &stmt, nil)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "999")
        SDBind.int(stmt, 3, 11)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnInt(stmt, 0), 1)
        XCTAssertEqual(SDBind.columnDouble(stmt, 1), 42.5)
        sqlite3_finalize(stmt)
    }

    private func tableColumns(_ db: OpaquePointer?, _ table: String) -> Set<String> {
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
