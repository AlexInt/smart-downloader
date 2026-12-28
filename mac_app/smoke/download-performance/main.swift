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
let service = DownloadService(fetcher: fetcher)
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
precondition(service.activeTasks().isEmpty)
precondition(delivered < 200 && progressDeliveries < 100, "进度更新洪泛未修复")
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
let successful = DownloadService(fetcher: SuccessFetcher(fixture: fixture))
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
print("PASS three real MP4 remux outputs, no leftover HLS directories")
