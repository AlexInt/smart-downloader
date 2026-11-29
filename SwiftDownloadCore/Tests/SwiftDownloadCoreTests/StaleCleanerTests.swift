import XCTest
@testable import SwiftDownloadCore

/// 保留期清理验证（临时目录）
final class StaleCleanerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sdstale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeHLS(_ path: String, ageDays: Int) throws {
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "#EXTM3U\n".write(to: folder.appendingPathComponent("playlist.m3u8"),
                              atomically: true, encoding: .utf8)
        let old = Date().addingTimeInterval(-Double(ageDays) * 24 * 3600)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old],
                                              ofItemAtPath: folder.path)
    }

    func testDisabledWhenZero() {
        XCTAssertTrue(SDStaleCleaner.candidates(olderThanDays: 0, root: root).isEmpty)
    }

    func testOldEpisodeCandidate() throws {
        try makeHLS("剧A/第01集", ageDays: 30)
        try makeHLS("剧A/第02集", ageDays: 2)   // 新，不该入选
        let candidates = SDStaleCleaner.candidates(olderThanDays: 15, root: root)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.sort, 1)
        XCTAssertEqual(candidates.first?.seriesName, "剧A")
        let removed = SDStaleCleaner.clean(candidates: candidates)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("剧A/第01集").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("剧A/第02集").path))
    }

    func testPlayedGuardKeepsEpisode() throws {
        try makeHLS("剧B/第01集", ageDays: 30)
        let candidates = SDStaleCleaner.candidates(olderThanDays: 15, root: root)
        let removed = SDStaleCleaner.clean(candidates: candidates) { _ in true }  // 全部算播过
        XCTAssertEqual(removed, 0)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("剧B/第01集").path))
    }
}
