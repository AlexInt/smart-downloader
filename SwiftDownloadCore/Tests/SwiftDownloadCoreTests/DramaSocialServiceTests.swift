import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class DramaSocialServiceTests: XCTestCase {
    private var dbURL: URL!

    override func setUp() {
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-social-\(UUID().uuidString).sqlite3")
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + suffix))
        }
    }

    func testFavoriteAndUpdateState() throws {
        let site = "https://smoke.test"
        let dramaID = "42"
        XCTAssertFalse(SDDramaFavorites.isFavorite(site: site, dramaID: dramaID, dbURL: dbURL))
        SDDramaFavorites.setFavorite(true, site: site, dramaID: dramaID, dbURL: dbURL)
        XCTAssertTrue(SDDramaFavorites.isFavorite(site: site, dramaID: dramaID, dbURL: dbURL))
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: dbURL).first?.dramaID, dramaID)

        SDDramaCache.saveInfo(site: site, dramaID: dramaID, name: "测试剧", updateStatus: nil,
                              cover: nil, intro: nil, tags: nil, episodeCount: 8,
                              apiDetail: nil, pageMeta: nil,
                              episodes: (1...8).map { SDCachedEpisode(id: $0, sort: $0, playable: true) },
                              dbURL: dbURL)
        SDDramaUpdate.acknowledge(site: site, dramaID: dramaID, sort: 4, dbURL: dbURL)
        SDDramaUpdate.recordSuccess(site: site, dramaID: dramaID, latestSort: 6,
                                    seedBaseline: 4, dbURL: dbURL)
        let state = try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: dramaID, dbURL: dbURL))
        XCTAssertEqual(state.baselineSort, 4)
        XCTAssertEqual(state.latestSort, 6)
        XCTAssertTrue(state.hasUpdate)

        SDDramaUpdate.acknowledge(site: site, dramaID: dramaID, sort: 9, dbURL: dbURL)
        XCTAssertFalse(try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: dramaID, dbURL: dbURL)).hasUpdate)

        SDDramaFavorites.setFavorite(false, site: site, dramaID: dramaID, dbURL: dbURL)
        XCTAssertNil(SDDramaUpdate.state(site: site, dramaID: dramaID, dbURL: dbURL))
    }

    func testDesktopUpdateCheckKeepsOriginalCacheAndUnreadState() throws {
        let site = "https://smoke.test"
        let id = "ongoing"
        SDDramaFavorites.setFavorite(true, site: site, dramaID: id, dbURL: dbURL)
        SDDramaCache.saveInfo(site: site, dramaID: id, name: "合成剧", updateStatus: "连载中",
                              cover: nil, intro: nil, tags: nil, episodeCount: 3, apiDetail: nil,
                              pageMeta: nil, episodes: (1...3).map {
                                  SDCachedEpisode(id: $0, sort: $0, playable: true)
                              }, dbURL: dbURL)
        let initial = SDDramaCache.load(site: site, dramaID: id, dbURL: dbURL)
        let checked = SDDramaUpdateChecker.run(dbURL: dbURL, pause: {}) { target in
            XCTAssertEqual(target.dramaID, id)
            return self.fixture(target, latest: 5)
        }
        XCTAssertEqual(checked, 1)
        let state = try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: id, dbURL: dbURL))
        XCTAssertEqual(state.baselineSort, 3)
        XCTAssertEqual(state.latestSort, 5)
        XCTAssertTrue(state.hasUpdate)
        XCTAssertEqual(initial?.episodes, SDDramaCache.load(site: site, dramaID: id, dbURL: dbURL)?.episodes)
        SDDramaUpdate.acknowledge(site: site, dramaID: id, sort: 5, dbURL: dbURL)
        XCTAssertFalse(try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: id, dbURL: dbURL)).hasUpdate)
        _ = SDDramaUpdateChecker.run(dbURL: dbURL, pause: {}) { self.fixture($0, latest: 6, status: "完结") }
        XCTAssertTrue(try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: id, dbURL: dbURL)).hasUpdate)
        XCTAssertEqual(SDDramaUpdateChecker.run(dbURL: dbURL, pause: {}) { target in
            XCTFail("已完结不应重复查询"); return self.fixture(target, latest: 7)
        }, 0)
    }

    func testDesktopUpdateFailureBackoffAndUnknownBaseline() throws {
        let site = "https://smoke.test"
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "imported", dbURL: dbURL)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SDDramaUpdateChecker.run(dbURL: dbURL, now: now, pause: {}) { _ in
            throw URLError(.notConnectedToInternet)
        }, 1)
        XCTAssertEqual(SDDramaUpdateChecker.run(dbURL: dbURL, now: now.addingTimeInterval(3600), pause: {}) { target in
            XCTFail("失败后应退避"); return self.fixture(target, latest: 8)
        }, 0)
        XCTAssertEqual(SDDramaUpdateChecker.run(dbURL: dbURL, now: now.addingTimeInterval(7*3600), pause: {}) {
            self.fixture($0, latest: 8)
        }, 1)
        let state = try XCTUnwrap(SDDramaUpdate.state(site: site, dramaID: "imported", dbURL: dbURL))
        XCTAssertEqual(state.baselineSort, 8)
        XCTAssertFalse(state.hasUpdate)
    }

    func testDesktopUpdateIgnoresRemovedFavoriteAndLimitsRound() {
        let site = "https://smoke.test"
        for index in 1...32 {
            SDDramaFavorites.setFavorite(true, site: site, dramaID: String(index), dbURL: dbURL)
        }
        var first: String?
        let count = SDDramaUpdateChecker.run(dbURL: dbURL, pause: {}) { target in
            if first == nil {
                first = target.dramaID
                SDDramaFavorites.setFavorite(false, site: site, dramaID: target.dramaID, dbURL: self.dbURL)
            }
            return self.fixture(target, latest: 8)
        }
        XCTAssertEqual(count, 30)
        XCTAssertNil(SDDramaUpdate.state(site: site, dramaID: first ?? "", dbURL: dbURL))
    }

    private func fixture(_ target: SDDramaTarget, latest: Int, status: String = "连载中") -> SDAPIDramaInfo {
        SDAPIDramaInfo(site: target.site, dramaID: target.dramaID, name: "合成剧", updateStatus: status,
                       episodes: (1...latest).map { SDAPIErrorEpisode(id: $0, sort: $0, playable: true) },
                       rawJSON: "{}")
    }
}
