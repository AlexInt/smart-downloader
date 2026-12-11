import Foundation

// MARK: - 核心下载引擎（GCD + 信号量，纯 Foundation）

/// 流程：解析 m3u8（多级选流）→ 预取 AES 密钥 → 流水窗口并发切片下载+解密 → 保存本地 HLS 文件夹。
/// 所有网络调用走注入的 `SDFetching`；状态回写走闭包，UI 层自行切主线程。
public final class SDDownloadEngine: @unchecked Sendable {
    public static let maxConcurrency = 6
    public static let globalSliceBudget = 12
    private static let globalSliceSlots = DispatchSemaphore(value: globalSliceBudget)

    private let fetcher: any SDFetching
    private var activeCancelled: [String: Bool] = [:]
    private var activeSnapshots: [String: SDTaskSnapshot] = [:]
    private let cancelLock = NSLock()

    public init(fetcher: any SDFetching) {
        self.fetcher = fetcher
    }

    /// 查询任务最近一次状态快照（供宿主/冒烟脚本轮询）
    public func downloadStatus(taskID: String) -> SDTaskSnapshot? {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return activeSnapshots[taskID]
    }

    /// 取消标记（线程安全，按任务 id 键控）
    public func setCancelled(_ id: String, _ value: Bool) {
        cancelLock.lock(); activeCancelled[id] = value; cancelLock.unlock()
    }
    private func isCancelled(_ id: String) -> Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return activeCancelled[id] ?? false
    }
    private func recordSnapshot(_ snapshot: SDTaskSnapshot, id: String) {
        cancelLock.lock(); activeSnapshots[id] = snapshot; cancelLock.unlock()
    }

    /// 输出目录：环境变量 SMARTDOWNLOADER_DIR 优先；默认 ~/Downloads/tx（Mac）/ Documents/Downloads（iOS）。
    public static func downloadsDir(fileManager: FileManager = .default) -> URL {
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        #if os(macOS)
        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/tx", isDirectory: true)
        #else
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        #endif
    }

    public static func seriesDirectory(for raw: String, in root: URL? = nil) -> URL {
        (root ?? downloadsDir()).appendingPathComponent(sanitizeTitle(raw) ?? raw, isDirectory: true)
    }

    /// 同步管线：内部派后台线程；状态回写闭包可能在任意线程，宿主负责切主线程。
    /// - Parameters:
    ///   - task: 任务入参
    ///   - taskID: 取消键（一般传任务 id 字符串）
    ///   - onStatus: 状态回调
    ///   - completion: 结束回调（在管线线程触发）
    public func run(task: SDDownloadTask, taskID: String,
                    onStatus: @escaping (SDTaskSnapshot) -> Void,
                    completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.perform(task: task, taskID: taskID, onStatus: { snapshot in
                self.recordSnapshot(snapshot, id: taskID)
                onStatus(snapshot)
            })
            completion()
        }
    }

    private func emit(_ state: SDTaskSnapshot.State, current: Int = 0, total: Int = 0,
                      onStatus: (SDTaskSnapshot) -> Void) {
        onStatus(SDTaskSnapshot(state: state, current: current, total: total))
    }

    private func perform(task: SDDownloadTask, taskID: String,
                         onStatus: @escaping (SDTaskSnapshot) -> Void) {
        emit(.parsing, onStatus: onStatus)
        do {
            guard let startURL = URL(string: task.url), startURL.scheme != nil else {
                throw SDDownloadError.invalidURL
            }
            var playlistURL = startURL
            var text = try fetchText(playlistURL)
            for _ in 0..<3 {
                if let best = SDPlaylistParser.bestVariantURI(in: text),
                   let resolved = URL(string: best, relativeTo: playlistURL)?.absoluteURL {
                    playlistURL = resolved
                    text = try fetchText(playlistURL)
                } else { break }
            }
            let playlist = SDPlaylistParser.parse(text: text, base: playlistURL)
            guard !playlist.segments.isEmpty else { throw SDDownloadError.emptySegments }
            emit(.downloading, total: playlist.segments.count, onStatus: onStatus)

            var keys: [String: Data] = [:]
            for keyString in playlist.keyURLs {
                guard let keyURL = URL(string: keyString) else { continue }
                keys[keyString] = try fetcher.fetchData(keyURL, byteRange: nil, retries: 3)
            }
            var initData: Data?
            if let mapURL = playlist.initURL {
                initData = try fetcher.fetchData(mapURL, byteRange: nil, retries: 3)
            }

            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("sd_" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let slots = DispatchSemaphore(value: Self.maxConcurrency)
            let group = DispatchGroup()
            let errorLock = NSLock()
            var batchError: Error?
            var completed = 0
            for (index, segment) in playlist.segments.enumerated() {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { group.leave() }
                    slots.wait()
                    defer { slots.signal() }
                    Self.globalSliceSlots.wait()
                    defer { Self.globalSliceSlots.signal() }
                    if self.isCancelled(taskID) { return }
                    do {
                        var data = try self.fetcher.fetchData(segment.url,
                                                              byteRange: segment.byteRange, retries: 3)
                        if let keyURL = segment.keyURL {
                            guard let key = keys[keyURL.absoluteString] else {
                                throw SDDownloadError.missingKey
                            }
                            data = try SDCrypto.aesDecrypt(data, key: key,
                                                           iv: segment.iv ?? Data(repeating: 0, count: 16))
                        }
                        try data.write(to: tempDir.appendingPathComponent(Self.tempSegName(index)),
                                       options: .atomic)
                    } catch {
                        errorLock.lock()
                        if batchError == nil { batchError = error }
                        errorLock.unlock()
                    }
                    errorLock.lock()
                    completed += 1
                    let done = completed
                    errorLock.unlock()
                    onStatus(SDTaskSnapshot(state: .downloading, current: done,
                                            total: playlist.segments.count))
                }
            }
            group.wait()
            if let batchError { throw batchError }
            if isCancelled(taskID) { throw SDDownloadError.cancelled }

            emit(.saving, onStatus: onStatus)
            let isTS = Self.isTSStream(tempDir: tempDir, hasInit: initData != nil)
            let root = Self.downloadsDir()
            let parentDir = task.seriesName.map { Self.seriesDirectory(for: $0, in: root) } ?? root
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if task.seriesName != nil, let sort = task.episodeSort {
                let siblings = (try? FileManager.default.contentsOfDirectory(
                    at: parentDir, includingPropertiesForKeys: nil)) ?? []
                for sibling in siblings
                where Self.episodeSort(fromFolderName: sibling.lastPathComponent) == sort {
                    try? FileManager.default.removeItem(at: sibling)
                }
            }
            let folder = parentDir.appendingPathComponent(Self.uniqueFolderName(base: task.title, in: parentDir),
                                                          isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ext = isTS ? "ts" : "m4s"
            for index in 0..<playlist.segments.count {
                let source = tempDir.appendingPathComponent(Self.tempSegName(index))
                let dest = folder.appendingPathComponent(String(format: "seg_%06d.%@", index, ext))
                try FileManager.default.moveItem(at: source, to: dest)
            }
            if !isTS, let initData {
                try initData.write(to: folder.appendingPathComponent("init.mp4"))
            }
            let playlistText = Self.buildLocalPlaylist(segments: playlist.segments, isTS: isTS)
            let playlistURL2 = folder.appendingPathComponent("playlist.m3u8")
            try playlistText.write(to: playlistURL2, atomically: true, encoding: .utf8)
            onStatus(SDTaskSnapshot(state: .done(output: ""), current: playlist.segments.count,
                                    total: playlist.segments.count, outputURL: playlistURL2,
                                    isHLSFolder: true))
        } catch {
            var message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if let host = URL(string: task.url)?.host { message += " (\(host))" }
            if error is SDDownloadError, case SDDownloadError.cancelled = error {
                onStatus(SDTaskSnapshot(state: .failed(message: "已取消"), current: 0, total: 0))
            } else {
                emit(.failed(message: message), onStatus: onStatus)
            }
        }
    }

    private func fetchText(_ url: URL) throws -> String {
        let data = try fetcher.fetchData(url, byteRange: nil, retries: 3)
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: 本地产物工具（纯静态，供宿主与测试复用）

    public static func tempSegName(_ index: Int) -> String {
        String(format: "seg_%06d.bin", index)
    }

    public static func isTSStream(tempDir: URL, hasInit: Bool) -> Bool {
        guard !hasInit,
              let handle = try? FileHandle(forReadingFrom: tempDir.appendingPathComponent(tempSegName(0))) else {
            return false
        }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1))?.first == 0x47
    }

    public static func buildLocalPlaylist(segments: [SDSegment], isTS: Bool) -> String {
        let maxDuration = segments.map(\.duration).max() ?? 0
        let target = max(1, Int(maxDuration.rounded(.up)))
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3",
                     "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-PLAYLIST-TYPE:VOD"]
        if !isTS { lines.append(#"#EXT-X-MAP:URI="init.mp4""#) }
        let ext = isTS ? "ts" : "m4s"
        for (index, segment) in segments.enumerated() {
            lines.append("#EXTINF:\(String(format: "%.5f", max(0.001, segment.duration))),")
            lines.append(String(format: "seg_%06d.%@", index, ext))
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// 从「第NN集」目录名解析集号（与 iOS DownloadManager.episodeSort 同口径）
    public static func episodeSort(fromFolderName name: String) -> Int? {
        let pattern = #"第\s*(\d+)\s*集"#
        guard let range = name.range(of: pattern, options: .regularExpression) else { return nil }
        let digits = name[range].filter { $0.isNumber }
        return Int(digits)
    }

    public static func cleanTitle(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"\s*[-–—|｜]\s*[^-–—|｜]{1,20}$"#, options: .regularExpression) {
            let tail = String(text[range])
            if tail.rangeOfCharacter(from: .decimalDigits) == nil { text.removeSubrange(range) }
        }
        for word in ["免费在线观看", "在线观看", "高清在线", "免费播放"] {
            text = text.replacingOccurrences(of: word, with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func sanitizeTitle(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned = cleanTitle(raw)
        guard !cleaned.isEmpty else { return nil }
        let scalars = cleaned.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || "._- ".unicodeScalars.contains($0)
        }
        var text = String(String.UnicodeScalarView(scalars)).replacingOccurrences(of: " ", with: "_")
        text = text.replacingOccurrences(of: #"[_\-]{2,}"#, with: "_", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if text.count > 80 { text = String(text.prefix(80)) }
        return text.isEmpty ? nil : text
    }

    public static func uniqueFolderName(base: String, in dir: URL) -> String {
        var candidate = base
        var counter = 1
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = "\(base)(\(counter))"
            counter += 1
        }
        return candidate
    }
}
