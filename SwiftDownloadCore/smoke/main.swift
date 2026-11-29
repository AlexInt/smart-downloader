import Foundation
import SwiftDownloadCore

// 跨平台核心端到端冒烟（仅 macOS，不属于 App 产物）。
// 编译：见 SwiftDownloadCore/smoke/build.sh；用法 ./sdcoretest [m3u8 URL]
let args = CommandLine.arguments
let url = args.count > 1 ? args[1]
    : "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/gear1/prog_index.m3u8"

let fm = FileManager.default
let dir = URL(fileURLWithPath: "/tmp/sdcoretest-out", isDirectory: true)
try? fm.removeItem(at: dir)
try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
setenv("SMARTDOWNLOADER_DIR", dir.path, 1)

let engine = SDDownloadEngine(fetcher: SDURLSessionFetcher())
let done = DispatchSemaphore(value: 0)
engine.run(task: SDDownloadTask(url: url, title: "smoke"), taskID: "smoke",
           onStatus: { snap in
            if case .downloading = snap.state { print("DL \(snap.current)/\(snap.total)") }
           }, completion: { done.signal() })

// 管线线程回写，主线程用 RunLoop 让出等待（不能信号量 wait，会死锁）
let deadline = Date().addingTimeInterval(180)
while done.wait(timeout: .now() + 0.5) == .timedOut {
    if Date() > deadline { break }
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.5))
}
var finalState = "timeout"
var finalOutput: URL?
if let status = engine.downloadStatus(taskID: "smoke") {
    switch status.state {
    case .done: finalState = "done"; finalOutput = status.outputURL
    case .failed(let m): finalState = "failed: \(m)"
    default: finalState = "unfinished: \(status.state)"
    }
}
print("RESULT: \(finalState)")
var allPass = false
if let out = finalOutput {
    let ok = fm.fileExists(atPath: out.path)
    let count = (try? fm.contentsOfDirectory(at: out.deletingLastPathComponent(),
                                             includingPropertiesForKeys: nil))?.count ?? 0
    print("HLS: \(out.path) exists=\(ok) files=\(count)")
    allPass = ok && count > 1
    // B2: 把本地 HLS 导出成单文件 MP4（ffmpeg 无损重封装）
    do {
        let mp4 = try SDMP4Exporter.export(playlist: out, preferredName: "smoke")
        let size = (try? mp4.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let readable = (try? mp4.checkResourceIsReachable()) ?? false
        print("MP4: \(mp4.path) bytes=\(size) readable=\(readable)")
        allPass = allPass && readable && size > 0
    } catch {
        print("MP4 export FAILED: \(error.localizedDescription)")
        allPass = false
    }
}
print(allPass ? "PASS" : "FAIL")
