import XCTest
@testable import SwiftDownloadCore

/// 已下载库扫描/去重/删除验证（临时目录，不碰用户目录）
final class LibraryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sdlibtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeHLS(_ path: String) throws -> URL {
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "#EXTM3U\n".write(to: folder.appendingPathComponent("playlist.m3u8"),
                              atomically: true, encoding: .utf8)
        return folder
    }

    func testScanTwoLevelLibrary() throws {
        try makeHLS("剧A/第01集")
        try makeHLS("剧A/第02集")
        // 残缺集（无 playlist.m3u8）不应计入
        try FileManager.default.createDirectory(at: root.appendingPathComponent("剧A/第03集", isDirectory: true),
                                                withIntermediateDirectories: true)
        try makeHLS("散装电影")
        try Data([0x00]).write(to: root.appendingPathComponent("movie.mp4"))

        let items = SDLibrary.scan(root: root)
        let series = items.filter { $0.seriesName == "剧A" }
        let standalone = items.filter { $0.seriesName == nil }
        XCTAssertEqual(series.count, 2)
        XCTAssertEqual(standalone.count, 2, "散装 HLS + mp4 单文件")
        XCTAssertEqual(series.compactMap(\.episodeSort).sorted(), [1, 2])
    }

    func testSameEpisodeDedup() throws {
        try makeHLS("剧B/第01集")
        try makeHLS("剧B/第01集(1)")
        try makeHLS("剧B/第01集(2)")
        let items = SDLibrary.scan(root: root)
        let series = items.filter { $0.seriesName == "剧B" }
        XCTAssertEqual(series.count, 1, "同集 3 目录应收敛成 1 条")
        XCTAssertEqual(series.first?.title, "第01集", "无后缀目录优先")
    }

    func testDeleteRemovesWholeFolder() throws {
        let folder = try makeHLS("剧C/第01集")
        let items = SDLibrary.scan(root: root)
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(SDLibrary.delete(item: item))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path),
                       "HLS 删除应移除整个集目录")
    }
}
