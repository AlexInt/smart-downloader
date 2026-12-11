//
//  DebugLogMirror.swift
//  SmartDownloader
//
//  排障用：把 stdout/stderr 镜像到 App 沙盒里的文件。
//
//  为什么需要它：模拟器上没有可用的 `print` 通道 ——
//  `simctl launch --console` 抓不到输出（实测 0 字节），`--console-pty` 在沙箱下被拒；
//  真机 `devicectl --console` 只在插线时可用。而横屏全屏的「布局/手势」问题
//  必须能一边操作一边读日志（PLAYER_DBG），否则只能靠截图猜。
//
//  用法：启动参数加 `-dbgLog`，日志写到
//  `<App 沙盒>/Documents/player-dbg.log`（每次启动截断重写）。
//  取日志：
//    xcrun simctl get_app_container <UDID> com.firefish.smartdownloader data
//    → <container>/Documents/player-dbg.log
//  只有 DEBUG 编译；Release 里这个类型不存在，调用点也用 #if DEBUG 包住。

#if DEBUG
import Foundation

enum DebugLogMirror {
    /// 沙盒 Documents 下的日志文件名
    static let fileName = "player-dbg.log"
    /// 日志文件完整路径（未镜像时为 nil），供调试页/探针显示
    private(set) static var fileURL: URL?

    /// DEBUG 下默认开启；`-dbgLog` 保留为显式开关，`-noDbgLog` 关掉。
    /// 必须在任何 `print` 之前调用（App.init 第一行）。
    ///
    /// 2026-12-02 改为默认开：真机由用户手点复现（横屏滑动闪 UI / 中央双竖线），
    /// 之前要用户先带启动参数重启才留得下日志，一来一回太慢。Release 整段不编译。
    static func startIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard !args.contains("-noDbgLog") else { return }
        if !args.contains("-dbgLog") {
            print("PLAYER_DBG [Entry] dbgLog 默认开启（-noDbgLog 可关）")
        }
        guard let docs = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent(fileName)
        // 体积上限：跨启动一直追加会无限涨（用户手机上不该留个只会变大的文件）。
        // 超过 4MB 就重开一份（不做轮转：排障只看最近一次会话）。
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > 4 * 1024 * 1024 {
            try? FileManager.default.removeItem(at: url)
            NSLog("PLAYER_DBG [Entry] dbgLog rotated (前一份超过 4MB)")
        }
        // O_APPEND 追加（不能先 createFile：它对已存在的路径会截断，
        // 一次会话里反复冷启动时前面几轮日志就没了 —— 实测只留下最后一轮）
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else {
            // 用 NSLog 而不是 print：此刻 stdout 还没接上文件，不能污染判断
            NSLog("PLAYER_DBG [Entry] dbgLog FAILED open \(url.path) errno=\(errno)")
            return
        }
        // dup2 复制文件描述符：dup 之后原 fd 可以关，1/2 仍然指向文件
        dup2(fd, STDOUT_FILENO)
        dup2(fd, STDERR_FILENO)
        if fd > STDERR_FILENO { close(fd) }
        // 关掉缓冲：崩溃/被杀时也能留下最后几行（默认 4KB 缓冲会吞掉）
        setvbuf(stdout, nil, _IONBF, 0)
        setvbuf(stderr, nil, _IONBF, 0)
        fileURL = url
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        print("PLAYER_DBG [Entry] ===== dbgLog launch \(Date()) version=\(version) build=\(build) "
              + "path=\(url.path) args=\(ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "))")
    }
}
#endif
