import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class DramaCacheServiceTests: XCTestCase {
    private var dbURL: URL!

    override func setUp() {
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-cache-\(UUID().uuidString).sqlite3")
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + suffix))
        }
    }

    func testSaveLoadAndReconcileDownloadMirror() throws {
        let episodes = [
            SDCachedEpisode(id: 101, sort: 1, playable: true, canPlay: true),
            SDCachedEpisode(id: 102, sort: 2, playable: false, canPlay: true),
        ]
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "42", name: "测试剧",
                              updateStatus: "更新中", cover: "cover", intro: "简介", tags: "悬疑 都市",
                              episodeCount: 12, apiDetail: "{\"raw\":true}", pageMeta: "{\"tags_source\":\"api\"}",
                              episodes: episodes, dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertEqual(loaded.name, "测试剧")
        XCTAssertEqual(loaded.apiDetail, "{\"raw\":true}")
        XCTAssertEqual(loaded.episodes.count, 2)
        XCTAssertEqual(loaded.episodes.first?.sort, 1)
        XCTAssertEqual(SDDramaCache.episodeTotal(site: "https://smoke.test", dramaID: "42", dbURL: dbURL), 12)

        SDDramaCache.markDownloaded(site: "https://smoke.test", dramaID: "42",
                                    episodeID: 101, folder: "测试剧/第01集", dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL)?
            .episodes.first?.folder, "测试剧/第01集")

        SDDramaCache.reconcileDownloaded(site: "https://smoke.test", dramaID: "42",
                                         foldersByEpisodeID: [102: "测试剧/第02集"], dbURL: dbURL)
        let reconciled = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertFalse(reconciled.episodes[0].downloaded)
        XCTAssertTrue(reconciled.episodes[1].downloaded)
    }

    func testSeriesIdentityResolvesSanitizedSeriesName() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "7", name: "剧/名:测试",
                              updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 77, sort: 3, playable: true)], dbURL: dbURL)
        let normalized = try XCTUnwrap(SDDownloadEngine.sanitizeTitle("剧/名:测试"))
        let identity = try XCTUnwrap(SDDramaCache.seriesIdentity(forSeriesName: normalized, dbURL: dbURL))
        XCTAssertEqual(identity.dramaID, "7")
        XCTAssertEqual(identity.episodeIDsBySort[3], 77)
    }

    func testSaveDetailKeepsWholePayloadAndReplacesRelated() throws {
        let fields: [String: Any] = [
            "api_title": "详情标题", "episode_count": 10, "score": 8.5,
            "cover": "detail-cover", "access": ["trial_episode_count": 2],
            "urge": ["count": 3], "show_new": true,
        ]
        let episodes = [SDDetailEpisode(id: 1, sort: 1, title: "第一集", duration: 90,
                                        resolution: "1080P", isNew: true, accessState: "free",
                                        canPlay: true, contentType: "video", isTrial: false)]
        let related = [SDRecommendation(videoID: 9, title: "推荐剧", cover: "rec-cover",
                                        tags: "悬疑", playCount: 100, playCountText: "100",
                                        serializeStatusText: "更新中", contentAccessType: "free")]
        SDDramaCache.saveDetail(site: "https://smoke.test", dramaID: "42",
                                rawJSON: "{\"raw\":\"detail\"}", fields: fields,
                                episodes: episodes, related: related, dbURL: dbURL)

        guard let db = SDDramaDatabase.open(dbURL: dbURL) else { return XCTFail("open failed") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT api_detail, api_title, episode_count, score, access_json, urge_json, show_new
        FROM drama_cache WHERE site=? AND drama_id=?;
        """
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "{\"raw\":\"detail\"}")
        XCTAssertEqual(SDBind.columnText(stmt, 1), "详情标题")
        XCTAssertEqual(SDBind.columnInt(stmt, 2), 10)
        XCTAssertEqual(SDBind.columnDouble(stmt, 3), 8.5)
        XCTAssertTrue((SDBind.columnText(stmt, 4) ?? "").contains("trial_episode_count"))
        XCTAssertEqual(SDBind.columnInt(stmt, 6), 1)
        sqlite3_finalize(stmt)

        stmt = nil
        XCTAssertEqual(sqlite3_prepare_v2(db,
            "SELECT title, is_new, can_play, content_type FROM drama_episodes WHERE site=? AND drama_id=?;",
            -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "第一集")
        XCTAssertEqual(SDBind.columnInt(stmt, 1), 1)
        XCTAssertEqual(SDBind.columnInt(stmt, 2), 1)
        sqlite3_finalize(stmt)

        stmt = nil
        XCTAssertEqual(sqlite3_prepare_v2(db,
            "SELECT title, position FROM drama_related WHERE site=? AND drama_id=?;",
            -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "推荐剧")
        XCTAssertEqual(SDBind.columnInt(stmt, 1), 0)
        sqlite3_finalize(stmt)
    }
}
