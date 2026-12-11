import XCTest
@testable import SwiftDownloadCore

/// Engine 落盘端到端（review H1 回归，2026-12-11）：
/// 7581caa 曾在改名时误删「创建集目录」一行，切片 moveItem 到不存在的目录必失败，
/// 但 31 个测试全绿——落盘分支零端到端覆盖。本文件补上这条链路：
/// mock fetcher（本地 m3u8 + 1 切片）→ Engine.run → 断言磁盘产物。
/// SMARTDOWNLOADER_DIR 把下载根指向临时目录，不碰用户目录。
final class EngineSaveTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sdenginetest-\(UUID().uuidString)", isDirectory: true)
        setenv("SMARTDOWNLOADER_DIR", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("SMARTDOWNLOADER_DIR")
        try? FileManager.default.removeItem(at: root)
    }

    /// 最小 mock：m3u8 返回相对切片名（Engine 自己拼 base），切片返回一段 TS 数据
    private final class MockFetcher: SDFetching, @unchecked Sendable {
        func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
            if url.pathExtension == "m3u8" {
                return Data("#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n".utf8)
            }
            return Data(repeating: 0x47, count: 188) // 一个 TS 包（0x47 同步字节）
        }
    }

    private func runTask(_ task: SDDownloadTask) -> SDTaskSnapshot? {
        let engine = SDDownloadEngine(fetcher: MockFetcher())
        let exp = expectation(description: "done")
        var finalSnapshot: SDTaskSnapshot?
        engine.run(task: task, taskID: "t1",
                   onStatus: { snap in
                       if case .done = snap.state { finalSnapshot = snap }
                   },
                   completion: { exp.fulfill() })
        wait(for: [exp], timeout: 30)
        return finalSnapshot
    }

    /// 新布局端到端：剧名剥季尾巴 + 剧名/SNN/剧名_sNNepNN/playlist.m3u8 必须真实存在
    /// （2026-12-11 用户拍板：sNN 就代替了「第二季」——「有五个姐姐的我第二季」
    ///  剥成「有五个姐姐的我」，季信息只在 S02 目录与文件名 s02epN）
    func testSavingCreatesSeasonEpisodeFolderEndToEnd() throws {
        let src = root.appendingPathComponent("src/playlist.m3u8")
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "#EXTM3U\n".write(to: src, atomically: true, encoding: .utf8)

        let snapshot = runTask(SDDownloadTask(url: src.absoluteString, title: "第10集",
                                              seriesName: "有五个姐姐的我第二季", episodeSort: 10))
        XCTAssertNotNil(snapshot, "任务应走到 done（失败态说明 saving 抛错）")

        let hlsDir = root
            .appendingPathComponent("有五个姐姐的我/S02", isDirectory: true)
            .appendingPathComponent("有五个姐姐的我_s02ep10", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: hlsDir.appendingPathComponent("playlist.m3u8").path),
            "H1 回归：saving 必须建出集目录 \(hlsDir.path)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: hlsDir.appendingPathComponent("seg_000000.ts").path),
            "切片应搬进集目录")
    }

    /// 散装任务（无 seriesName）：顶层直接落 title 目录（原行为不回归）
    func testSavingStandaloneTaskStillWorks() throws {
        let src = root.appendingPathComponent("src2/playlist.m3u8")
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "#EXTM3U\n".write(to: src, atomically: true, encoding: .utf8)

        let snapshot = runTask(SDDownloadTask(url: src.absoluteString, title: "散装电影"))
        XCTAssertNotNil(snapshot)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("散装电影/playlist.m3u8").path),
            "散装任务落 root/title/（parentDir=root 已存在，历史上一直可用）")
    }
}
