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

    // MARK: - epNN 平铺布局（2026-12-11 用户拍板：导出后只留 <剧名>/epNN.mp4）

    /// 模拟终态：剧目录下直接躺 ep10.mp4（无集子目录）。父目录先建好。
    private func makeFlatMP4(_ path: String) throws -> URL {
        let file = root.appendingPathComponent(path, isDirectory: false)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data([0x00]).write(to: file)
        return file
    }

    func testFlatEpNNMP4Layout() throws {
        try makeFlatMP4("剧D/ep1.mp4")
        try makeFlatMP4("剧D/ep2.mp4")
        try makeFlatMP4("剧D/ep10.mp4")
        let items = SDLibrary.scan(root: root)
        let series = items.filter { $0.seriesName == "剧D" }
        XCTAssertEqual(series.count, 3, "epNN.mp4 每集一条")
        XCTAssertEqual(series.compactMap(\.episodeSort).sorted(), [1, 2, 10],
                       "ep1/ep10 按 1/10 解析（非字符串序）")
        XCTAssertTrue(series.allSatisfy { $0.kind == .singleFile })
    }

    func testFlatMP4PreferredOverHLSDir() throws {
        // 同集两份：旧「第01集」HLS 目录 + 新「ep1.mp4」终态 → 应收敛为 MP4 条目
        try makeHLS("剧E/第01集")
        try makeFlatMP4("剧E/ep1.mp4")
        let items = SDLibrary.scan(root: root)
        let series = items.filter { $0.seriesName == "剧E" }
        XCTAssertEqual(series.count, 1, "同集 HLS 目录 + epNN.mp4 收敛成 1 条")
        XCTAssertEqual(series.first?.kind, .singleFile)
        XCTAssertEqual(series.first?.title, "ep1")
    }

    func testEpisodeSortAcceptsEpNN() throws {
        XCTAssertEqual(SDDownloadEngine.episodeSort(fromFolderName: "ep10.mp4"), 10)
        XCTAssertEqual(SDDownloadEngine.episodeSort(fromFolderName: "ep3"), 3)
        XCTAssertEqual(SDDownloadEngine.episodeSort(fromFolderName: "有五个姐姐的我_s02ep10.mp4"), 10,
                       "剧名_sNNepNN 平铺文件名")
        XCTAssertEqual(SDDownloadEngine.episodeSort(fromFolderName: "第01集"), 1)
        XCTAssertEqual(SDDownloadEngine.episodeSort(fromFolderName: "第01集(2)"), 1)
        XCTAssertNil(SDDownloadEngine.episodeSort(fromFolderName: "deep.ep.letter"),
                     "含 ep 的普通词不误伤（epNN 须在结尾）")
        XCTAssertNil(SDDownloadEngine.episodeSort(fromFolderName: "散装电影"))
    }

    func testSeasonNumberParsing() throws {
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "有五个姐姐的我 第二季"), 2)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 第3季"), 3)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 Season 4"), 4)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 S05"), 5)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "无季号的剧"), 1)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: nil), 1)
        // review M1：中文数字组合必须确定性（旧实现 cnMap 字典遍历「第十一季」命中「一」返回 1）
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 第十一季"), 11)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 第十四季"), 14)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 第二十三季"), 23)
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: "某剧 第十季"), 10)
    }

    func testMixedLayoutRootAndSeasonCoexist() throws {
        // review M6：季目录存在时根层老集/平铺 MP4 也要收录
        try makeFlatMP4("剧G/S02/剧G_s02ep10.mp4")   // sort 10
        try makeFlatMP4("剧G/ep1.mp4")               // 根层平铺（存量）sort 1
        try makeHLS("剧G/第02集")                     // 根层老 HLS 目录 sort 2
        let items = SDLibrary.scan(root: root)
        let series = items.filter { $0.seriesName == "剧G" }
        XCTAssertEqual(series.count, 3, "S02 一集 + 根层 ep1.mp4 + 第02集 HLS 共 3 条")
        XCTAssertEqual(series.compactMap(\.episodeSort).sorted(), [1, 2, 10])
        // 注意不能 compactMap(seasonNumber)——它会丢 nil；直接数 nil 条目
        XCTAssertEqual(series.filter { $0.seasonNumber == nil }.count, 2, "根层两条无季号")
        XCTAssertEqual(series.filter { $0.seasonNumber == 2 }.count, 1, "S02 条目季号=2")
    }

    func testSeasonTwoLevelLayout() throws {
        // 剧名/S02/剧名_s02ep10.mp4 两层季布局
        try makeFlatMP4("剧F/S02/剧F_s02ep10.mp4")
        try makeFlatMP4("剧F/S02/剧F_s02ep11.mp4")
        try makeFlatMP4("剧F/S01/剧F_s01ep01.mp4")
        let items = SDLibrary.scan(root: root)
        let s2 = items.filter { $0.seriesName == "剧F" && $0.seasonNumber == 2 }
        let s1 = items.filter { $0.seriesName == "剧F" && $0.seasonNumber == 1 }
        XCTAssertEqual(s2.count, 2, "S02 两集")
        XCTAssertEqual(s1.count, 1, "S01 一集")
        XCTAssertEqual(s2.compactMap(\.episodeSort).sorted(), [10, 11])
        // 顶层散装（无季层）seasonNumber 应为 nil
        try makeFlatMP4("散装剧/ep3.mp4")
        let loose = SDLibrary.scan(root: root).first { $0.seriesName == "散装剧" }
        XCTAssertEqual(loose?.seasonNumber, nil, "单层剧目录无季号")
    }

    func testIntermediateMP4NeverAppearsAsPlayableVideo() throws {
        let folder = try makeHLS("剧/HLS/第01集")
        let initFile = try makeFlatMP4("剧/HLS/第01集/init.mp4")
        let remux = try makeFlatMP4("剧/HLS/第01集/ep1.remux.mp4")
        XCTAssertNil(SDEpisodeIndex.playableSingleFile(folder, fileManager: .default))
        XCTAssertFalse(SDEpisodeIndex.isPlayableVideoFile(initFile))
        XCTAssertFalse(SDEpisodeIndex.isPlayableVideoFile(remux))
        _ = try makeHLS("剧/S01/.sd-export-in-progress")
        XCTAssertFalse(SDLibrary.scan(root: root).contains { $0.url.path.contains(".sd-export-") })
    }

    func testDownloadedFilesReturnsRealPath() throws {
        let old = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"]
        setenv("SMARTDOWNLOADER_DIR", root.path, 1)
        defer { if let old { setenv("SMARTDOWNLOADER_DIR", old, 1) } else { unsetenv("SMARTDOWNLOADER_DIR") } }
        let file = try makeFlatMP4("Demo/S01/Demo_s01ep01(1).mp4")
        _ = try makeFlatMP4("Demo/S01/Demo_s01ep02.remux.mp4")
        XCTAssertEqual(SDEpisodeIndex.downloadedFiles(seriesName: "Demo")[1]?.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path)
        XCTAssertEqual(SDEpisodeIndex.downloadedSorts(seriesName: "Demo"), [1])
    }

    func testCompletionRequiresEveryKnownEpisode() {
        XCTAssertFalse(SDSeriesCompletion.isComplete(requiredSorts: [1, 2, 3], advertisedTotal: 3, downloadedSorts: [3]))
        XCTAssertFalse(SDSeriesCompletion.isComplete(requiredSorts: [1, 2], advertisedTotal: 3, downloadedSorts: [1, 2]))
        XCTAssertTrue(SDSeriesCompletion.isComplete(requiredSorts: [1, 2, 3], advertisedTotal: 3, downloadedSorts: [1, 2, 3]))
        XCTAssertFalse(SDSeriesCompletion.isComplete(requiredSorts: [], advertisedTotal: nil, downloadedSorts: [1]))
    }

    func testCombinedLibraryIncludesFallbackAndPrefersCurrentRoot() throws {
        let configured = root.appendingPathComponent("external")
        let fallback = root.appendingPathComponent("fallback")
        let first = try makeFlatMP4("external/Show/S01/Show_s01ep01.mp4")
        _ = try makeFlatMP4("fallback/Show/S01/Show_s01ep01.mp4")
        let fallbackOnly = try makeFlatMP4("fallback/Show/S01/Show_s01ep02.mp4")
        let files = SDEpisodeIndex.downloadedFiles(seriesName: "Show", roots: [configured, fallback])
        XCTAssertEqual(files[1]?.resolvingSymlinksInPath(), first.resolvingSymlinksInPath())
        XCTAssertEqual(files[2]?.resolvingSymlinksInPath(), fallbackOnly.resolvingSymlinksInPath())
        XCTAssertEqual(SDLibrary.scanAll(roots: [configured, fallback]).count, 3)
    }

    func testMacLegacyFlatEpisodeAndSeasonSeparation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("Demo")
        let season2 = first.appendingPathComponent("S02")
        let legacy2 = root.appendingPathComponent("Demo第二季")
        for dir in [first,season2,legacy2] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let flat = first.appendingPathComponent("第01集.mp4")
        let second = season2.appendingPathComponent("ep02.mp4")
        let oldSecond = legacy2.appendingPathComponent("第03集.mp4")
        for file in [flat,second,oldSecond] { try Data([1,2,3]).write(to: file) }
        XCTAssertEqual(Set(SDEpisodeIndex.downloadedFiles(seriesName: "Demo", roots: [root]).keys), [1])
        XCTAssertEqual(Set(SDEpisodeIndex.downloadedFiles(seriesName: "Demo第二季", roots: [root]).keys), [2,3])
    }
}
