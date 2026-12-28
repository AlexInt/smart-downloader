#if os(macOS)
import Foundation

// MARK: - macOS MP4 适配器（B2）
//
// 核心产出的本地 HLS 文件夹（playlist.m3u8 + 已解密切片）供 App 内播放；
// Mac 用户还需要一个能被 QuickTime / Finder 直接打开的单文件 MP4。
// 做法沿用 Python 侧的成熟路径：ffmpeg 无损重封装（-c copy），不重新编码。

public struct SDMP4ExportResult: Equatable, Sendable {
    public let mp4URL: URL
    public let hlsPlaylistURL: URL
    public let usedFFmpeg: Bool
}

public enum SDMP4ExporterError: LocalizedError, Equatable, Sendable {
    case ffmpegNotFound
    case playlistMissing(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .ffmpegNotFound: return "未找到 ffmpeg（可设置 SD_FFMPEG 指向可执行文件）"
        case .playlistMissing(let path): return "本地播放列表不存在：\(path)"
        case .failed(let detail): return "MP4 重封装失败：\(detail)"
        }
    }
}

public enum SDMP4Exporter {
    /// 查找 ffmpeg：环境变量优先，其次常见 Homebrew / 系统路径，最后扫 PATH。
    public static func findFFmpeg(fileManager: FileManager = .default,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let candidates: [String] = [
            environment["SD_FFMPEG"] ?? "",
            environment["FFMPEG_PATH"] ?? "",
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ].filter { !$0.isEmpty }
        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("ffmpeg").path
                if fileManager.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        return nil
    }

    /// 把本地 HLS 播放列表无损重封装成单个 MP4，返回 MP4 路径。
    /// 输入切片已在核心内解密，所以这里不需要 key 参数。
    public static func export(playlist: URL, preferredName: String,
                              ffmpeg: URL? = nil,
                              fileManager: FileManager = .default) throws -> URL {
        guard fileManager.fileExists(atPath: playlist.path) else {
            throw SDMP4ExporterError.playlistMissing(playlist.path)
        }
        guard let binary = ffmpeg ?? findFFmpeg(fileManager: fileManager) else {
            throw SDMP4ExporterError.ffmpegNotFound
        }

        let dir = playlist.deletingLastPathComponent()
        let base = SDDownloadEngine.sanitizeTitle(preferredName) ?? "download"
        let target = uniqueFileURL(base: base, ext: "mp4", in: dir, fileManager: fileManager)
        // ffmpeg 按扩展名选封装器，临时名也必须是 .mp4（否则 muxer 无法推断）
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(target.lastPathComponent.replacingOccurrences(of: ".mp4", with: "")
                                    + ".remux.mp4")

        let isTS = isTSPlaylist(playlist, fileManager: fileManager)
        var args = ["-y", "-loglevel", "error", "-i", playlist.path, "-c", "copy"]
        if isTS { args += ["-bsf:a", "aac_adtstoasc"] }
        args.append(temp.path)

        let process = Process()
        process.executableURL = binary
        process.arguments = args
        let stderr = Pipe()
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw SDMP4ExporterError.failed(error.localizedDescription)
        }
        // 先持续读完 stderr，再等待退出；大量错误输出填满 pipe 时先 wait 会死锁，
        // 串行导出队列中的后续任务也会被卡住。
        let errorText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              fileManager.fileExists(atPath: temp.path),
              (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 else {
            try? fileManager.removeItem(at: temp)
            throw SDMP4ExporterError.failed(errorText.isEmpty ? "ffmpeg 退出 \(process.terminationStatus)" : errorText)
        }
        // 覆盖式落位：先移走旧目标，再原子搬入
        if fileManager.fileExists(atPath: target.path) {
            try? fileManager.removeItem(at: target)
        }
        do {
            try fileManager.moveItem(at: temp, to: target)
        } catch {
            try? fileManager.removeItem(at: temp)
            throw SDMP4ExporterError.failed(error.localizedDescription)
        }
        return target
    }

    /// 读本地播放列表第一条切片的首字节判 TS（0x47）；fMP4 走另一条 bsf 路径。
    private static func isTSPlaylist(_ playlist: URL, fileManager: FileManager) -> Bool {
        guard let text = try? String(contentsOf: playlist, encoding: .utf8) else { return true }
        for line in text.components(separatedBy: .newlines) {
            let name = line.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.hasPrefix("#") { continue }
            let segment = playlist.deletingLastPathComponent().appendingPathComponent(name)
            guard let handle = try? FileHandle(forReadingFrom: segment) else { continue }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: 1))?.first == 0x47
        }
        return true
    }

    private static func uniqueFileURL(base: String, ext: String, in dir: URL,
                                      fileManager: FileManager) -> URL {
        var candidate = base
        var counter = 1
        while fileManager.fileExists(atPath: dir.appendingPathComponent("\(candidate).\(ext)").path) {
            candidate = "\(base)(\(counter))"
            counter += 1
        }
        return dir.appendingPathComponent("\(candidate).\(ext)")
    }
}
#endif
