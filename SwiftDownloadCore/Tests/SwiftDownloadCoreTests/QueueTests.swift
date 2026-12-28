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
        let finished = expectation(description: "duplicate fixture completed")
        queue.onStatus { _, snap in if snap.state.isFinished { finished.fulfill() } }
        let t = SDDownloadTask(url: "https://mock.test/same.m3u8", title: "same")
        let first = queue.enqueue([t])
        let second = queue.enqueue([t])
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 0, "同 URL 在飞行中应被去重")
        wait(for: [finished], timeout: 10)
    }
    final class LongPlaylistFetcher: SDFetching, @unchecked Sendable {
        let segments = 192
        private let lock = NSLock()
        private var threads: [String: Set<UInt64>] = [:]
        private var running = 0
        private var highWatermark = 0

        func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
            if url.pathExtension == "m3u8" {
                let lines = (0..<segments).map { "#EXTINF:1,\nseg-\($0).ts" }.joined(separator: "\n")
                return Data(("#EXTM3U\n#EXT-X-TARGETDURATION:1\n"+lines+"\n#EXT-X-ENDLIST\n").utf8)
            }
            let task = url.deletingLastPathComponent().lastPathComponent
            var thread: UInt64 = 0
            pthread_threadid_np(nil, &thread)
            lock.lock()
            threads[task, default: []].insert(thread)
            running += 1
            highWatermark = max(highWatermark, running)
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.004)
            lock.lock(); running -= 1; lock.unlock()
            return Data(repeating: 0x47, count: 188)
        }

        var metrics: (Int, Int) {
            lock.lock(); defer { lock.unlock() }
            return (threads.values.map(\.count).max() ?? 0, highWatermark)
        }
    }

    func testLongPlaylistsUseBoundedWorkersAndOrderedProgress() {
        let fetcher = LongPlaylistFetcher()
        let queue = SDDownloadQueue(fetcher: fetcher)
        let completed = expectation(description: "all four long playlists completed")
        completed.expectedFulfillmentCount = 4
        let lock = NSLock()
        var progress: [String: [Int]] = [:]
        var terminals: [SDTaskSnapshot] = []
        queue.onStatus { id, snap in
            lock.lock()
            if snap.state == .downloading { progress[id, default: []].append(snap.current) }
            if snap.state.isFinished { terminals.append(snap) }
            lock.unlock()
            if snap.state.isFinished { completed.fulfill() }
        }
        let ids = queue.enqueue((0..<4).map {
            SDDownloadTask(url: "https://mock.test/task\($0)/index.m3u8", title: "stress\($0)")
        })
        wait(for: [completed], timeout: 30)
        lock.lock()
        let recorded = progress
        let finished = terminals
        lock.unlock()
        for id in ids {
            XCTAssertEqual(recorded[id], Array(0...fetcher.segments))
        }
        XCTAssertEqual(finished.count, 4)
        for snapshot in finished {
            guard case .done = snapshot.state, let output = snapshot.outputURL else {
                XCTFail("expected a successful synthetic playlist"); continue
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        }
        let (workers, concurrent) = fetcher.metrics
        print("PERF [CHECK] workers per task=\(workers) global slice peak=\(concurrent)")
        XCTAssertLessThanOrEqual(workers, SDDownloadEngine.maxConcurrency)
        XCTAssertLessThanOrEqual(concurrent, SDDownloadEngine.globalSliceBudget)
    }

    func testQueuedCancelNeverStartsAndDuplicateBatchIsSkipped() {
        let queue = SDDownloadQueue(fetcher: LongPlaylistFetcher())
        let tasks = (0..<5).map {
            SDDownloadTask(url: "https://mock.test/cancel\($0)/index.m3u8", title: "cancel\($0)")
        }
        let allFinished = expectation(description: "four active plus one cancelled waiting")
        allFinished.expectedFulfillmentCount = 5
        let lock = NSLock()
        var cancelledID: String?
        var unexpectedStarts = 0
        queue.onStatus { id, snapshot in
            lock.lock()
            if id == cancelledID, !snapshot.state.isFinished { unexpectedStarts += 1 }
            lock.unlock()
            if snapshot.state.isFinished { allFinished.fulfill() }
        }
        let ids = queue.enqueue(tasks + [tasks[4]])
        XCTAssertEqual(ids.count, 5)
        guard let last = ids.last, ids.count == 5 else { return }
        lock.lock(); cancelledID = last; lock.unlock()
        queue.cancel(id: last)
        XCTAssertEqual(queue.status(id: last)?.state, .failed(message: "已手动取消"))
        wait(for: [allFinished], timeout: 30)
        lock.lock(); let starts = unexpectedStarts; lock.unlock()
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(queue.status(id: last)?.state, .failed(message: "已手动取消"))
    }


    func testTerminalHistoryBounded() {
        struct FailingFetcher: SDFetching {
            func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
                throw SDDownloadError.invalidURL
            }
        }
        let queue = SDDownloadQueue(fetcher: FailingFetcher())
        let count = SDDownloadQueue.terminalHistoryLimit + 40
        let finished = expectation(description: "all quick failures")
        finished.expectedFulfillmentCount = count
        queue.onStatus { _, snapshot in if snapshot.state.isFinished { finished.fulfill() } }
        let ids = queue.enqueue((0..<count).map { SDDownloadTask(url: "https://mock.invalid/\($0)", title: "failure") })
        wait(for: [finished], timeout: 10)
        XCTAssertEqual(ids.compactMap { queue.status(id: $0) }.count, SDDownloadQueue.terminalHistoryLimit)
    }

    private final class HangingProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    func testCancelInFlightHTTPReleasesQueueSlot() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingProtocol.self]
        let queue = SDDownloadQueue(fetcher: SDURLSessionFetcher(configuration: config))
        let parsing = expectation(description: "started parsing")
        let finished = expectation(description: "cancelled")
        var result: SDTaskSnapshot?
        queue.onStatus { _, snapshot in
            if snapshot.state == .parsing { parsing.fulfill() }
            if snapshot.state.isFinished { result = snapshot; finished.fulfill() }
        }
        let id = queue.enqueue([SDDownloadTask(url: "https://mock.invalid/hang.m3u8", title: "hang")])[0]
        wait(for: [parsing], timeout: 2)
        Thread.sleep(forTimeInterval: 0.2)
        let start = Date()
        queue.cancel(id: id)
        wait(for: [finished], timeout: 2)
        XCTAssertEqual(result?.state, .failed(message: "已取消"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testCancelDuringLinkResolutionNeverStartsDownload() {
        final class VerifyFetcher: SDFetching, @unchecked Sendable {
            var started = false
            let lock = NSLock()
            func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
                lock.lock(); started = true; lock.unlock()
                throw SDDownloadError.invalidURL
            }
        }
        let fetcher = VerifyFetcher()
        let queue = SDDownloadQueue(fetcher: fetcher)
        let entered = expectation(description: "obtaining link")
        let finished = expectation(description: "cancelled")
        let gate = DispatchSemaphore(value: 0)
        queue.onStatus { _, snapshot in if snapshot.state.isFinished {
            XCTAssertEqual(snapshot.state, .failed(message: "已手动取消")); finished.fulfill()
        } }
        let id = queue.enqueueResolving(SDDownloadTask(url: "sd-episode:test", title: "episode")) {
            entered.fulfill()
            _ = gate.wait(timeout: .now() + 4)
            return SDDownloadTask(url: "https://mock.invalid/video.m3u8", title: "episode")
        }!
        wait(for: [entered], timeout: 2)
        queue.cancel(id: id)
        gate.signal()
        wait(for: [finished], timeout: 2)
        fetcher.lock.lock(); let started = fetcher.started; fetcher.lock.unlock()
        XCTAssertFalse(started)
    }

    func testIndependentLinkFailuresAreReported() {
        let queue = SDDownloadQueue(fetcher: BlockingFetcher())
        let done = expectation(description: "separate failures")
        done.expectedFulfillmentCount = 3
        let lock = NSLock()
        var failures = Set<String>()
        queue.onStatus { id, snapshot in
            if case .failed = snapshot.state {
                lock.lock(); failures.insert(id); lock.unlock()
                done.fulfill()
            }
        }
        let ids = (1...3).compactMap { index in
            queue.enqueueResolving(SDDownloadTask(url: "sd-episode:\(index)", title: "failure")) {
                throw SDDownloadError.network("link \(index)")
            }
        }
        wait(for: [done], timeout: 4)
        lock.lock(); let recorded = failures; lock.unlock()
        XCTAssertEqual(recorded, Set(ids))
    }
}
