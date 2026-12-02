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
}
