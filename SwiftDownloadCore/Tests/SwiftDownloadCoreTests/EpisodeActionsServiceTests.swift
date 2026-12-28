import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class EpisodeActionsServiceTests: XCTestCase {
    private var dbURL: URL!

    override func setUp() {
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-actions-\(UUID().uuidString).sqlite3")
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "42", name: "测试剧",
                              updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 101, sort: 1, playable: true)], dbURL: dbURL)
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + suffix))
        }
    }

    func testEpisodeAndLocalActionsDoNotOverwriteEachOther() {
        let episode: SDMediaIdentity = .episode(site: "https://smoke.test", dramaID: "42", episodeID: 101)
        let local: SDMediaIdentity = .localPath("散装/playlist.m3u8")
        SDEpisodeActions.setLiked(true, for: episode, dbURL: dbURL)
        SDEpisodeActions.setSaved(true, for: local, dbURL: dbURL)
        SDEpisodeActions.savePosition(seconds: 42.5, total: 100, for: episode, dbURL: dbURL)

        XCTAssertTrue(SDEpisodeActions.actions(for: episode, dbURL: dbURL).liked)
        XCTAssertFalse(SDEpisodeActions.actions(for: episode, dbURL: dbURL).saved)
        XCTAssertEqual(SDEpisodeActions.actions(for: episode, dbURL: dbURL).positionSeconds, 42.5)
        XCTAssertTrue(SDEpisodeActions.actions(for: local, dbURL: dbURL).saved)
        XCTAssertFalse(SDEpisodeActions.actions(for: local, dbURL: dbURL).liked)
    }

    func testIdentityPrefersEpisodeIDThenFallsBackToPath() {
        let series = SDSeriesIdentity(site: "https://smoke.test", dramaID: "42",
                                      episodeIDsBySort: [1: 101])
        let known = SDEpisodeActions.identity(series: series, sort: 1,
                                              playlistURL: URL(fileURLWithPath: "/tmp/x/playlist.m3u8"))
        XCTAssertEqual(known, .episode(site: "https://smoke.test", dramaID: "42", episodeID: 101))

        let unknown = SDEpisodeActions.identity(series: series, sort: 9,
                                                playlistURL: URL(fileURLWithPath: "/tmp/x/playlist.m3u8"))
        XCTAssertEqual(unknown, .localPath("/tmp/x/playlist.m3u8"))
    }

    func testWatchedDramasAggregatesBySeries() {
        SDEpisodeActions.savePosition(seconds: 10, total: 100,
                                      for: .episode(site: "https://smoke.test", dramaID: "42", episodeID: 101),
                                      dbURL: dbURL)
        let watched = SDEpisodeActions.watchedDramas(dbURL: dbURL)
        XCTAssertEqual(watched.count, 1)
        XCTAssertEqual(watched.first?.dramaID, "42")
        XCTAssertEqual(watched.first?.lastSort, 1)
    }

    func testHistoryUsesLastViewedEpisodeNotHighestNumber() {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "42", name: "测试剧",
            updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: 2,
            apiDetail: nil, pageMeta: nil, episodes: [SDCachedEpisode(id: 101, sort: 1, playable: true),
            SDCachedEpisode(id: 102, sort: 2, playable: true)], dbURL: dbURL)
        for id in [101, 102] { SDEpisodeActions.savePosition(seconds: 10, total: 100,
            for: .episode(site: "https://smoke.test", dramaID: "42", episodeID: id), dbURL: dbURL) }
        if let db = SDDramaDatabase.open(dbURL: dbURL) {
            sqlite3_exec(db, "UPDATE episode_actions SET updated_at = CASE WHEN episode_id=101 THEN '2026-12-28T12:00:00Z' ELSE '2026-12-27T12:00:00Z' END;", nil, nil, nil)
            sqlite3_close(db)
        }
        XCTAssertEqual(SDEpisodeActions.watchedDramas(dbURL: dbURL).first?.lastSort, 1)
    }
}
