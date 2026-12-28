import Foundation
import SwiftDownloadCore

// 只测试下载桥；封面收割依赖网页，测试不访问页面。
enum MacDownloadCovers {
    static func install(site: String, dramaID: String, downloadedPath: String) {
        preconditionFailure("此冒烟不应访问封面收割")
    }
}

func until(_ timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !predicate(), Date() < end {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }
    return predicate()
}

let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"]!)
precondition(root.lastPathComponent.hasPrefix("sd-perf-"))
let relay = MacDownloadProgressRelay<String, Int>()
var received: [String: [Int]] = [:]
for i in 1...10_000 {
    for key in ["A", "B", "C", "D"] {
        relay.submit(i, key: key, progress: true) { received[key, default: []].append($0) }
    }
}
relay.submit(-1, key: "A", progress: false) { received["A", default: []].append($0) }
precondition(until(2) { received.count == 4 })
precondition(received["A"] == [-1], "旧进度不可盖过终态")
for key in ["B", "C", "D"] { precondition(received[key] == [10_000]) }
print("PERF [CHECK] 40000 synthetic progress events -> 4 deliveries, terminal preserved")

final class StressFetcher: SDFetching, @unchecked Sendable {
    let gate = DispatchGroup()
    let segments = 120
    init() { gate.enter() }
    func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
        if url.pathExtension == "m3u8" {
            gate.wait()
            let lines = (0..<segments).map { "#EXTINF:1,\nseg-\($0).ts" }.joined(separator: "\n")
            return Data(("#EXTM3U\n#EXT-X-TARGETDURATION:1\n"+lines+"\n#EXT-X-ENDLIST\n").utf8)
        }
        Thread.sleep(forTimeInterval: 0.006)
        // 让每个任务经历完整进度和失败边界，不生成视频、不启动真实下载/封面收割。
        if url.lastPathComponent == "seg-119.ts" { throw SDDownloadError.network("synthetic final segment") }
        return Data(repeating: 0x47, count: 188)
    }
}

let fetcher = StressFetcher()
let service = DownloadService(fetcher: fetcher, restoreRecovery: false)
var delivered = 0
var errors = 0
var progressDeliveries = 0
service.onStatus = { status in
    precondition(Thread.isMainThread)
    delivered += 1
    if status["state"] as? String == "error" { errors += 1 }
    if status["state"] as? String == "downloading" { progressDeliveries += 1 }
}
let taskCount = 16
for i in 0..<taskCount {
    precondition(service.start(url: "https://mock.test/task\(i)/index.m3u8", title: "task\(i)"))
}
let waiting = service.activeTasks()
precondition(waiting.map(\.title) == (0..<taskCount).map { "task\($0)" })
precondition(waiting.filter { $0.state == .waiting }.count >= 12)
precondition(until(1) { service.activeCount == taskCount })
var ticks = 0
var lastTick = Date()
var worstGap: TimeInterval = 0
let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
    let now = Date()
    worstGap = max(worstGap, now.timeIntervalSince(lastTick))
    lastTick = now
    ticks += 1
    // 模拟列表读取和主线程交互回调，与真实下载桥并行执行。
    let tasks = service.activeTasks()
    precondition(tasks.map(\.title) == tasks.map(\.title).sorted {
        Int($0.dropFirst(4))! < Int($1.dropFirst(4))!
    })
}
RunLoop.main.add(timer, forMode: .common)
fetcher.gate.leave()
precondition(until(30) { errors == taskCount && service.activeCount == 0 })
timer.invalidate()
precondition(service.activeTasks().count == taskCount && service.activeTasks().allSatisfy(\.isFailed))
precondition(delivered < 200 && progressDeliveries < 100, "进度更新洪泛未修复: \(delivered) total / \(progressDeliveries) progress")
precondition(ticks >= 10 && worstGap < 0.5, "主线程心跳严重阻塞")
print("PERF [CHECK] \(taskCount * fetcher.segments) slice events; \(delivered) status deliveries, \(errors) terminal errors, main ticks=\(ticks), worst gap=\(Int(worstGap * 1000))ms")
print("PASS real DownloadService queue snapshots + coalescing + main run loop")

// 完成边界：三条合成单片任务同时完成，真实 ffmpeg 逐个输出 MP4，HLS 目录被正确清理。
struct SuccessFetcher: SDFetching {
    let fixture: Data
    func fetchData(_ url: URL, byteRange: SDByteRange?, retries: Int) throws -> Data {
        if url.pathExtension == "m3u8" {
            return Data("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:0.4,\nseg.ts\n#EXT-X-ENDLIST\n".utf8)
        }
        return fixture
    }
}
let fixture = try Data(contentsOf: root.appendingPathComponent("fixture.ts"))
let successful = DownloadService(fetcher: SuccessFetcher(fixture: fixture), restoreRecovery: false)
let previousMP4 = root.appendingPathComponent("success0.mp4")
try Data("old verified MP4".utf8).write(to: previousMP4)
var exported = Set<String>()
successful.onStatus = { status in
    if status["state"] as? String == "done",
       let path = status["output"] as? String, path.hasSuffix(".mp4") {
        exported.insert(path)
    }
}
for i in 0..<3 {
    precondition(successful.start(url: "https://mock.test/success\(i)/index.m3u8", title: "success\(i)"))
}
precondition(until(20) { exported.count == 3 && successful.activeCount == 0 })
for path in exported {
    precondition(FileManager.default.fileExists(atPath: path))
    precondition((try! FileManager.default.attributesOfItem(atPath: path)[.size] as! NSNumber).intValue > 0)
    precondition(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingPathExtension().path))
}
precondition(try! String(contentsOf: previousMP4, encoding: .utf8) == "old verified MP4")
print("PASS three real MP4 remux outputs, prior same-name file preserved")

// Test cancellation of exactly one queued task. Remaining tasks must keep their own identity.
let scopedFetcher = StressFetcher()
let scoped = DownloadService(fetcher: scopedFetcher, restoreRecovery: false)
let ids = (0..<5).map { i in
    scoped.startTaskID(SDDownloadTask(url: "https://mock.invalid/scoped\(i)/index.m3u8", title: "scoped\(i)"))!
}
scoped.cancel(id: ids[4])
precondition(until(2) { scoped.status(id: ids[4])["state"] as? String == "error" })
precondition(scoped.activeTasks().count == 4)
for id in ids.prefix(4) { precondition(scoped.status(id: id)["id"] as? String == id) }
scopedFetcher.gate.leave()
precondition(until(20) { scoped.activeCount == 0 })
print("PASS cancellation isolated to task ID")

// Failed and cancelled exports do not replace older finished outputs.
let prior = root.appendingPathComponent("preserve.mp4")
try Data("prior".utf8).write(to: prior)
let failed = DownloadService(fetcher: SuccessFetcher(fixture: fixture), exporter: { _, _ in
    throw SDDownloadError.network("synthetic remux failure")
}, restoreRecovery: false)
let failedID = failed.startTaskID(SDDownloadTask(url: "https://mock.invalid/failure/index.m3u8", title: "preserve"))!
precondition(until(10) { failed.status(id: failedID)["state"] as? String == "error" })
precondition(failed.activeTasks().contains { $0.id == failedID && $0.isFailed })
precondition(!SDLibrary.scan(root: root).contains { $0.url.path.contains(".sd-export-") })
precondition(try! String(contentsOf: prior, encoding: .utf8) == "prior")
let entered = DispatchSemaphore(value: 0)
let gate = DispatchGroup(); gate.enter()
let cancellable = DownloadService(fetcher: SuccessFetcher(fixture: fixture), exporter: { playlist, title in
    entered.signal()
    gate.wait()
    return try SDMP4Exporter.export(playlist: playlist, preferredName: title)
}, restoreRecovery: false)
let cancelID = cancellable.startTaskID(SDDownloadTask(url: "https://mock.invalid/cancel/index.m3u8", title: "preserve"))!
var exportEntered = false
precondition(until(10) {
    if !exportEntered { exportEntered = entered.wait(timeout: .now()) == .success }
    return exportEntered
})
cancellable.cancel(id: cancelID)
gate.leave()
precondition(until(10) { cancellable.status(id: cancelID)["state"] as? String == "error" })
precondition(try! String(contentsOf: prior, encoding: .utf8) == "prior")
print("PASS failed/cancelled remux retains prior MP4")


// Failed remux stays as an error row and retries from the same complete HLS, without network.
var attempts = 0
let retryable = DownloadService(fetcher: SuccessFetcher(fixture: fixture), exporter: { playlist, name in
    attempts += 1
    if attempts == 1 { throw SDDownloadError.network("one-time remux failure") }
    return try SDMP4Exporter.export(playlist: playlist, preferredName: name)
}, restoreRecovery: false)
let retryID = retryable.startTaskID(SDDownloadTask(url: "https://mock.invalid/retry/index.m3u8", title: "retry"))!
precondition(until(10) { retryable.status(id: retryID)["state"] as? String == "error" })
retryable.retry(id: retryID)
precondition(until(10) { retryable.status(id: retryID)["state"] as? String == "done" })
precondition(attempts == 2 && retryable.activeTasks().isEmpty)
print("PASS failed remux visible and retry from retained HLS")

// Restore a persisted failed HLS from a separate service instance and export without a new HTTP request.
let recovered = DownloadService(fetcher: StressFetcher(), restoreRecovery: true)
precondition(until(10) { recovered.activeTasks().contains { $0.id == failedID && $0.isFailed } })
recovered.retry(id: failedID)
precondition(until(10) { recovered.status(id: failedID)["state"] as? String == "done" })
precondition(try! String(contentsOf: prior, encoding: .utf8) == "prior")
print("PASS failed HLS restored in a new download service and remuxed without network")
