//
//  MacDebugLogMirror.swift
//  SmartDownloaderMac
//
//  把 stdout/stderr 镜像到文件（对齐 iOS DebugLogMirror 的思路）。
//
//  为什么需要它：App 由 `open ...app` 启动时 stdout/stderr 全进 /dev/null，
//  所有 MAC_DBG print 都看不到（2026-12-11 用户报「你不加 log 吗」——日志其实
//  埋了，但 open 启动的 App 里没人接 stdout）。`open --stdout` 也只覆盖一层
//  启动进程，不能跟随多次启动。镜像到文件后取日志只需读一个固定路径。
//
//  日志路径固定：~/Library/Application Support/SmartDownloader/mac-dbg.log
//  （与 SDDramaDatabase 默认库同目录，无需沙盒——此 App 未开 App Sandbox）。
//  超过 4MB 换新文件（不做轮转，排障只看最近的会话）。DEBUG-only。
//
#if DEBUG
import Foundation

enum MacDebugLogMirror {
    static let fileName = "mac-dbg.log"
    private(set) static var fileURL: URL?

    /// 必须在最早时机调用（App.init / main 第一行），晚于任何 print 的日志收不回来。
    static func start() {
        let args = ProcessInfo.processInfo.arguments
        guard !args.contains("-noDbgLog") else { return }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = args.contains("-downloadLibraryPreview") && ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] != nil
            ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"]!, isDirectory: true)
            : base.appendingPathComponent("SmartDownloader", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName)
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > 4 * 1024 * 1024 {
            try? FileManager.default.removeItem(at: url)
        }
        // O_APPEND：多次启动都追加进同一份（排障要看上一轮的尾巴时还在）
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        dup2(fd, STDOUT_FILENO)
        dup2(fd, STDERR_FILENO)
        if fd > STDERR_FILENO { close(fd) }
        // 关掉 stdio 缓冲：默认 stdout 指向文件时是**全缓冲**，日志要攒满 4KB 才落盘，
        // 排查「刚点了一下但日志里什么都没有」会被这一层误导（2026-12-11 实证：
        // 新进程跑起来但 launch 分隔行迟迟不出现）。
        setvbuf(stdout, nil, _IONBF, 0)
        setvbuf(stderr, nil, _IONBF, 0)
        fileURL = url
        let sep = "===== launch \(Date()) pid=\(getpid()) ====="
        print(sep)
    }
}
#else
enum MacDebugLogMirror {
    static func start() {}
}
#endif
