import XCTest
@testable import SwiftDownloadCore

/// 队列并发验证：确认同时在跑的集数不超过 maxConcurrentTasks（4）。
///
/// **必须把下载根指到临时目录**（2026-12-12 实报：已下载列表里冒出 mock1…mock8）。
/// 队列内部是真跑 Engine 落盘的：不带 SMARTDOWNLOADER_DIR 就会把测试产物写进用户
/// 真实的 `~/Downloads/tx`，被「已下载」当成条目列出来。
final class QueueTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sdqueuetest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("SMARTDOWNLOADER_DIR", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("SMARTDOWNLOADER_DIR")
        try? FileManager.default.removeItem(at: root)
    }

    struct BlockingFetcher: SDFetching {
        func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
            Thread.sleep(forTimeInterval: 0.08)
            // 返回一个只有 1 个切片的合法媒体列表（对 playlist 请求与切片请求都返回它，够用）
            return Data("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nseg.ts\n#EXT-X-ENDLIST\n".utf8)
        }
    }

    func testConcurrentTaskCap() {
        let queue = SDDownloadQueue(fetcher: BlockingFetcher())
        let counter = NSLock()
        var active = Set<String>()
        var peak = 0
        var finished = Set<String>()
        let finishedLock = NSLock()
        queue.onStatus { id, snap in
            counter.lock()
            if snap.state.isFinished {
                active.remove(id)
            } else if case .waiting = snap.state {
                // 排队中不算活跃
            } else {
                active.insert(id)
                peak = max(peak, active.count)
            }
            counter.unlock()
            if snap.state.isFinished {
                finishedLock.lock(); finished.insert(id); finishedLock.unlock()
            }
        }

        let tasks = (1...8).map {
            SDDownloadTask(url: "https://mock.test/\($0).m3u8", title: "mock\($0)")
        }
        let ids = queue.enqueue(tasks)
        XCTAssertEqual(ids.count, 8)

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            finishedLock.lock(); let done = finished.count; finishedLock.unlock()
            if done >= 8 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        finishedLock.lock(); let done = finished.count; finishedLock.unlock()
        XCTAssertEqual(done, 8, "8 个任务应全部完成")
        counter.lock(); let observedPeak = peak; counter.unlock()
        XCTAssertLessThanOrEqual(observedPeak, SDDownloadQueue.maxConcurrentTasks,
                                 "同时在跑的集数不应超过 \(SDDownloadQueue.maxConcurrentTasks)，实测 \(observedPeak)")
    }

    func testDuplicateURLSkipped() {
        let queue = SDDownloadQueue(fetcher: BlockingFetcher())
        let t = SDDownloadTask(url: "https://mock.test/same.m3u8", title: "same")
        let first = queue.enqueue([t])
        let second = queue.enqueue([t])
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 0, "同 URL 在飞行中应被去重")
    }
}
