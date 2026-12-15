import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class FavoriteSyncStorageTests: XCTestCase {
    private let site = "https://fixture.test"
    private var dbURL: URL!

    override func setUp() {
        dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-storage-\(UUID()).sqlite3")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
        }
    }

    func testMigratesActualV4FavoritesAndBackfillsMilliseconds() throws {
        var old: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &old), SQLITE_OK)
        let v4 = """
            PRAGMA user_version = 4;
            CREATE TABLE drama_favorites (site TEXT NOT NULL, drama_id TEXT NOT NULL, created_at TEXT,
                PRIMARY KEY (site, drama_id));
            INSERT INTO drama_favorites VALUES ('\(site)', '1', '2025-12-15T08:00:00.123Z'),
                ('\(site)', '2', 'invalid'), ('\(site)', '3', NULL);
            """
        XCTAssertEqual(sqlite3_exec(old, v4, nil, nil, nil), SQLITE_OK)
        sqlite3_close(old)
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        XCTAssertEqual(SDDramaDatabase.schemaVersion, 5)
        XCTAssertEqual(try row(db, "PRAGMA user_version;"), [5])
        XCTAssertEqual(try row(db, "SELECT updated_at, deleted_at, dirty FROM drama_favorites WHERE drama_id='1';"),
                       [1_765_785_600_123, nil, 1])
        for id in ["2", "3"] {
            XCTAssertEqual(try row(db, "SELECT updated_at, deleted_at, dirty FROM drama_favorites WHERE drama_id='\(id)';"),
                           [0, nil, 1])
        }
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: dbURL).first?.createdAt, "2025-12-15T08:00:00.123Z")
        let now = 1_765_785_602_000
        XCTAssertTrue(SDDramaFavorites.prepareForSync(at: now, seedActive: false, dbURL: dbURL))
        let changes = try XCTUnwrap(SDDramaFavorites.pendingChanges(dbURL: dbURL))
        XCTAssertEqual(changes.map(\.updatedAt), [1_765_785_600_123, now, now])
        XCTAssertEqual(sqlite3_exec(db, "UPDATE drama_favorites SET dirty = 0 WHERE drama_id = '1';", nil, nil, nil), SQLITE_OK)
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
        XCTAssertEqual(try row(db, "SELECT dirty FROM drama_favorites WHERE drama_id='1';"), [0])
    }

    func testTombstoneStaysHiddenAndLegacyImportCannotResurrectIt() throws {
        XCTAssertTrue(SDDramaFavorites.setFavorite(true, site: site, dramaID: "1", dbURL: dbURL))
        SDDramaUpdate.acknowledge(site: site, dramaID: "1", sort: 3, dbURL: dbURL)
        XCTAssertTrue(SDDramaFavorites.setFavorite(false, site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertFalse(SDDramaFavorites.isFavorite(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertTrue(SDDramaFavorites.favorites(dbURL: dbURL).isEmpty)
        XCTAssertNil(SDDramaUpdate.state(site: site, dramaID: "1", dbURL: dbURL))
        let tombstone = try XCTUnwrap(SDDramaFavorites.pendingChanges(dbURL: dbURL)?.first)
        XCTAssertFalse(tombstone.favorite)
        XCTAssertNil(tombstone.favoritedAt)
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        XCTAssertEqual(try row(db, "SELECT updated_at, deleted_at, dirty FROM drama_favorites;"),
                       [tombstone.updatedAt, tombstone.updatedAt, 1])
        XCTAssertTrue(SDDramaFavorites.insertLegacyFavorite(site: site, dramaID: "1", at: Date(), db: db))
        XCTAssertTrue(SDDramaFavorites.insertLegacyFavorite(site: site, dramaID: "2", at: Date(), db: db))
        XCTAssertFalse(SDDramaFavorites.isFavorite(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertTrue(SDDramaFavorites.isFavorite(site: site, dramaID: "2", dbURL: dbURL))
        XCTAssertTrue(SDDramaFavorites.setFavorite(true, site: site, dramaID: "1", dbURL: dbURL))
        let restored = try XCTUnwrap(SDDramaFavorites.pendingChanges(dbURL: dbURL)?.first(where: { $0.dramaID == "1" }))
        XCTAssertTrue(restored.favorite)
        XCTAssertGreaterThan(restored.updatedAt, tombstone.updatedAt)
        XCTAssertEqual(try row(db, "SELECT deleted_at, dirty FROM drama_favorites WHERE drama_id='1';"), [nil, 1])
    }

    func testStubFillsEmptyFieldsAndKeepsExistingMetadata() throws {
        SDDramaCache.saveInfo(site: site, dramaID: "1", name: "", updateStatus: "更新中", cover: "cover",
                              intro: "简介", tags: nil, episodeCount: 12, apiDetail: "{}", pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 81, sort: 4, playable: true)], dbURL: dbURL)
        XCTAssertTrue(SDDramaCache.upsertStub(site: site, dramaID: "1", name: "快照名", episodeCount: 30, dbURL: dbURL))
        XCTAssertTrue(SDDramaCache.upsertStub(site: site, dramaID: "1", name: "其他快照", episodeCount: 40, dbURL: dbURL))
        let existing = try XCTUnwrap(SDDramaCache.load(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertEqual(existing.name, "快照名")
        XCTAssertEqual(existing.episodeCount, 12)
        XCTAssertEqual(existing.cover, "cover")
        XCTAssertEqual(existing.intro, "简介")
        XCTAssertEqual(existing.updateStatus, "更新中")
        XCTAssertEqual(existing.apiDetail, "{}")
        XCTAssertEqual(existing.episodes.map(\.id), [81])
        XCTAssertTrue(SDDramaCache.upsertStub(site: site, dramaID: "2", name: "异端收藏", episodeCount: 40, dbURL: dbURL))
        let stub = try XCTUnwrap(SDDramaCache.load(site: site, dramaID: "2", dbURL: dbURL))
        XCTAssertEqual(stub.name, "异端收藏")
        XCTAssertEqual(stub.episodeCount, 40)
        XCTAssertNil(stub.updateStatus)
        XCTAssertNil(stub.cover)
        XCTAssertNil(stub.fetchedAt)
        XCTAssertTrue(stub.episodes.isEmpty)
    }

    func testLWWAndUnsentRevisions() {
        let remote = SDFavoriteSyncItem(site: site, dramaID: "1", favorite: false, updatedAt: 152)
        XCTAssertFalse(SDFavoriteMerge.accepts(remote, localDirty: true, localVersion: 153, sentVersion: 153))
        XCTAssertFalse(SDFavoriteMerge.accepts(remote, localDirty: true, localVersion: 151, sentVersion: 148))
        XCTAssertFalse(SDFavoriteMerge.accepts(remote, localDirty: true, localVersion: 151, sentVersion: nil))
        XCTAssertTrue(SDFavoriteMerge.accepts(remote, localDirty: true, localVersion: 151, sentVersion: 151))
        XCTAssertTrue(SDFavoriteMerge.accepts(remote, localDirty: true, localVersion: 152, sentVersion: 152))
        XCTAssertTrue(SDFavoriteMerge.accepts(remote, localDirty: false, localVersion: 153, sentVersion: nil))
    }

    func testServerTieUsesTombstoneAndMissingResponsesStayDirty() throws {
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "1", dbURL: dbURL)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "2", dbURL: dbURL)
        SDDramaUpdate.acknowledge(site: site, dramaID: "1", sort: 4, dbURL: dbURL)
        let sent = try XCTUnwrap(SDDramaFavorites.pendingChanges(dbURL: dbURL))
        let first = try XCTUnwrap(sent.first(where: { $0.dramaID == "1" }))
        let remote = SDFavoriteSyncItem(site: site, dramaID: "1", favorite: false, updatedAt: first.updatedAt,
                                       name: "服务端墓碑保留的旧名", episodeCount: 12)
        XCTAssertEqual(SDDramaFavorites.applyServerItems([remote], sent: sent, dbURL: dbURL), true)
        XCTAssertFalse(SDDramaFavorites.isFavorite(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertNil(SDDramaCache.load(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertNil(SDDramaUpdate.state(site: site, dramaID: "1", dbURL: dbURL))
        XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: dbURL)?.map(\.dramaID), ["2"])
    }

    func testApplyRollsBackBothFavoritesAndStubsOnWriteFailure() throws {
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TRIGGER reject_item BEFORE INSERT ON drama_favorites WHEN NEW.drama_id = '2'
            BEGIN SELECT RAISE(ABORT, 'fixture'); END;
            """, nil, nil, nil), SQLITE_OK)
        let items = [SDFavoriteSyncItem(site: site, dramaID: "1", favorite: true, updatedAt: 501, name: "第一条"),
                     SDFavoriteSyncItem(site: site, dramaID: "2", favorite: false, updatedAt: 502)]
        XCTAssertNil(SDDramaFavorites.applyServerItems(items, sent: [], dbURL: dbURL))
        XCTAssertTrue(SDDramaFavorites.favorites(dbURL: dbURL).isEmpty)
        XCTAssertNil(SDDramaCache.load(site: site, dramaID: "1", dbURL: dbURL))
    }

    private func row(_ db: OpaquePointer, _ sql: String) throws -> [Int?] {
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let statement = try XCTUnwrap(stmt)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return (0..<sqlite3_column_count(statement)).map { SDBind.columnInt(statement, $0) }
    }
}
