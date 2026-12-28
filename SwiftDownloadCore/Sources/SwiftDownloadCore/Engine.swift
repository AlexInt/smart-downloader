import Foundation
import Darwin

// MARK: - 落盘布局（平台注入）

/// 平台决定「集内容放哪」：
/// - Mac `.macFlat`：`<根>/<剧名>_S02/<剧名>_s02ep10/`（导出 MP4 与播放库共用同一命名）；
/// - iOS：`<根>/<剧名>/第NN集/`（保持历史目录与已下载判定不变）。
/// 只决定父目录与集目录名；同集替换、去重后缀、切片命名等仍由引擎统一处理。
public struct SDDownloadLayout: Sendable {
    public let parentDirectory: @Sendable (SDDownloadTask, URL) -> URL
    public let folderBase: @Sendable (SDDownloadTask) -> String
    public let replaceExistingHLS: Bool

    public init(parentDirectory: @escaping @Sendable (SDDownloadTask, URL) -> URL,
                folderBase: @escaping @Sendable (SDDownloadTask) -> String,
                replaceExistingHLS: Bool = true) {
        self.parentDirectory = parentDirectory
        self.folderBase = folderBase
        self.replaceExistingHLS = replaceExistingHLS
    }

    /// Mac 平铺布局（2026-12-11 用户两次拍板）：
    /// ① 每集不再套「第NN集」子目录，集内容直接躺剧目录下；
    /// ② 目录与 MP4 文件名带剧名 + SXX 季号；剧名里的「第N季」折算成 SNN，无季号默认 S01。
    // 仅 Mac 应用使用：导出前隐藏本次工作目录，不让已下载库展示正在写入的文件。
    public static var macExportStaging: SDDownloadLayout {
        SDDownloadLayout(parentDirectory: macFlat.parentDirectory,
                         folderBase: { _ in ".sd-export-" + UUID().uuidString },
                         replaceExistingHLS: false)
    }

    public static let macFlat = SDDownloadLayout(
        parentDirectory: { task, root in
            guard let seriesName = task.seriesName, task.episodeSort != nil else { return root }
            let season = SDDownloadEngine.seasonNumber(fromSeriesName: seriesName)
            let stem = SDDownloadEngine.macSeriesStem(seriesName)
            return root.appendingPathComponent("\(stem)/\(String(format: "S%02d", season))", isDirectory: true)
        },
        folderBase: { task in
            guard let seriesName = task.seriesName, let sort = task.episodeSort else { return SDDownloadEngine.sanitizeTitle(task.title) ?? "download" }
            let season = SDDownloadEngine.seasonNumber(fromSeriesName: seriesName)
            let stem = SDDownloadEngine.macSeriesStem(seriesName)
            return "\(stem)_\(String(format: "s%02d", season))ep\(String(format: "%02d", sort))"
        }, replaceExistingHLS: false)
}

// MARK: - 核心下载引擎（GCD + 信号量，纯 Foundation）

/// 流程：解析 m3u8（多级选流）→ 预取 AES 密钥 → 流水窗口并发切片下载+解密 → 保存本地 HLS 文件夹。
/// 所有网络调用走注入的 `SDFetching`；状态回写走闭包，UI 层自行切主线程。
public final class SDDownloadEngine: @unchecked Sendable {
    public static let maxConcurrency = 6
    public static let globalSliceBudget = 12
    private static let globalSliceSlots = DispatchSemaphore(value: globalSliceBudget)
    private static let commitLock = NSLock()

    private let fetcher: any SDFetching
    private let layout: SDDownloadLayout
    private var activeCancelled: [String: Bool] = [:]
    private var activeSnapshots: [String: SDTaskSnapshot] = [:]
    private let cancelLock = NSLock()

    public init(fetcher: any SDFetching, layout: SDDownloadLayout = .macFlat) {
        self.fetcher = fetcher
        self.layout = layout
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
    public func forgetTask(_ id: String) {
        cancelLock.lock(); activeCancelled.removeValue(forKey: id); activeSnapshots.removeValue(forKey: id); cancelLock.unlock()
    }
    public func taskIsCancelled(_ id: String) -> Bool { isCancelled(id) }
    private func isCancelled(_ id: String) -> Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return activeCancelled[id] ?? false
    }
    private func recordSnapshot(_ snapshot: SDTaskSnapshot, id: String) {
        cancelLock.lock(); activeSnapshots[id] = snapshot; cancelLock.unlock()
    }

    /// 自定义下载根目录的 UserDefaults 键（Mac 设置页「下载目录」写入，下次读取即生效）
    private static let customDirKey = "sd.downloadRoot"
    /// 设置时记下的卷 UUID：用来识别「同一路径换了另一块盘」，取不到就留空（弱校验）
    private static let customDirUUIDKey = "sd.downloadRoot.uuid"
    /// 可用性检测结果缓存（连续下载多集时别每集都去敲外接盘）
    private static let statusCacheTTL: TimeInterval = 2
    private static let statusLock = NSLock()
    private static var cachedStatus: (at: Date, value: SDDownloadsDirStatus)?

    /// 下载根目录的现状（给 UI 看的一份快照）
    public struct SDDownloadsDirStatus: Sendable {
        /// 用户在设置里选的目录（nil = 一直用默认目录）
        public let configured: URL?
        /// 实际写入用的目录（回落时 != configured）
        public let effective: URL
        /// 正在回落：选定的位置不可用，暂时用默认目录
        public let isFallback: Bool
        /// 回落原因（直接显示给用户）
        public let reason: String?
        /// 配置位置的卷身份能否校验（网络卷之类拿不到 UUID 时为 false，设置页标注“弱校验”）
        public let uuidAvailable: Bool
    }

    /// 用户自选的下载根目录（nil = 用默认目录）。原样返回，不管它现在能不能用。
    public static var customDownloadsDir: URL? {
        guard let path = UserDefaults.standard.string(forKey: customDirKey), !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// 用户主目录路径：macOS 是 `/Users/<name>`，iOS 是 App 沙盒根（`homeDirectoryForCurrentUser` 在 iOS 不可用）。
    static var userHomePath: String {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        #else
        return NSHomeDirectory()
        #endif
    }

    /// 允许的下载位置：用户主目录内，或 macOS 的 `/Volumes/<卷>`（移动硬盘/SMB 卷）及其子目录。
    /// 系统位置（/System、/Library、/private…）继续拒绝——与 Python 版的安全检查同一意图。
    public static func isAllowedDownloadsLocation(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = userHomePath
        if path == home || path.hasPrefix(home + "/") { return true }
        #if os(macOS)
        if path.hasPrefix("/Volumes/") { return true }
        #endif
        return false
    }

    /// 设置下载根目录（传 nil = 回到默认）。
    /// - Returns: nil 表示设置成功；否则是拒绝原因（设置页直接显示给用户）。
    public static func setCustomDownloadsDir(_ url: URL?) -> String? {
        guard let url else {
            UserDefaults.standard.removeObject(forKey: customDirKey)
            UserDefaults.standard.removeObject(forKey: customDirUUIDKey)
            invalidateDownloadsDirCache()
            print("MAC_DBG [DownloadDir] 恢复默认目录 → \(downloadsDir().path)")
            return nil
        }
        let target = url.standardizedFileURL
        guard isAllowedDownloadsLocation(target) else {
            print("MAC_DBG [DownloadDir] 拒绝不允许的位置 path=\(target.path)")
            return "只能选用户主目录或 /Volumes 下移动硬盘里的文件夹"
        }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        if exists, !isDir.boolValue {
            print("MAC_DBG [DownloadDir] 拒绝非目录 path=\(target.path)")
            return "这个位置不是文件夹"
        }
        if !exists {
            // 外接盘拔掉时 `/Volumes/xxx` 本身不存在：不能凭空创建（会误判成“选好了”）
            if target.path.hasPrefix("/Volumes/"), volumeRoot(of: target) == nil {
                print("MAC_DBG [DownloadDir] 拒绝未挂载的卷 path=\(target.path)")
                return "这个位置所在的外接盘现在没有连接"
            }
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } catch {
                print("MAC_DBG [DownloadDir] 创建失败 path=\(target.path) error=\(error.localizedDescription)")
                return "无法创建目录：\(error.localizedDescription)"
            }
        }
        UserDefaults.standard.set(target.path, forKey: customDirKey)
        if let uuid = volumeUUID(of: target) {
            UserDefaults.standard.set(uuid, forKey: customDirUUIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customDirUUIDKey)
        }
        invalidateDownloadsDirCache()
        print("MAC_DBG [DownloadDir] 已设置 path=\(target.path) uuid=\(volumeUUID(of: target) ?? "nil(弱校验)")")
        return nil
    }

    /// 清掉检测缓存（设置变更、App 从后台回到前台时调用）
    public static func invalidateDownloadsDirCache() {
        statusLock.lock()
        cachedStatus = nil
        statusLock.unlock()
    }

    /// 默认下载目录（Mac `~/Downloads/tx`，iOS `Documents/Downloads`），永远认为可用
    public static func defaultDownloadsDir(fileManager: FileManager = .default) -> URL {
        #if os(macOS)
        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/tx", isDirectory: true)
        #else
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        #endif
    }

    /// 下载根目录现状（带 2 秒缓存；缓存让连续下多集时不会反复敲外接盘）
    public static func downloadsDirStatus(fileManager: FileManager = .default) -> SDDownloadsDirStatus {
        // 环境变量直通不缓存：单测/冒烟会在同一进程里换 SMARTDOWNLOADER_DIR，
        // 缓存住第一次的根目录会让后面的用例写到上一个用例的目录里去（已踩过）。
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            let url = URL(fileURLWithPath: custom, isDirectory: true)
            return SDDownloadsDirStatus(configured: url, effective: url, isFallback: false,
                                        reason: nil, uuidAvailable: true)
        }
        statusLock.lock(); defer { statusLock.unlock() }
        if let cached = cachedStatus, Date().timeIntervalSince(cached.at) < statusCacheTTL {
            return cached.value
        }
        let value = computeDownloadsDirStatus(fileManager: fileManager)
        cachedStatus = (Date(), value)
        return value
    }

    private static func computeDownloadsDirStatus(fileManager: FileManager) -> SDDownloadsDirStatus {
        let fallbackDir = defaultDownloadsDir(fileManager: fileManager)
        // 开发/冒烟用环境变量压过一切（也压过回落）
        if let custom = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] {
            let url = URL(fileURLWithPath: custom, isDirectory: true)
            return SDDownloadsDirStatus(configured: url, effective: url, isFallback: false,
                                        reason: nil, uuidAvailable: true)
        }
        guard let configured = customDownloadsDir else {
            ensureDirectory(fallbackDir)
            return SDDownloadsDirStatus(configured: nil, effective: fallbackDir, isFallback: false,
                                        reason: nil, uuidAvailable: true)
        }
        let uuidAvailable = volumeUUID(of: configured) != nil
        if let reason = unavailabilityReason(of: configured) {
            ensureDirectory(fallbackDir)
            print("MAC_DBG [DownloadDir] 回落 configured=\(configured.path) reason=\(reason) → \(fallbackDir.path)")
            return SDDownloadsDirStatus(configured: configured, effective: fallbackDir, isFallback: true,
                                        reason: reason, uuidAvailable: uuidAvailable)
        }
        return SDDownloadsDirStatus(configured: configured, effective: configured, isFallback: false,
                                    reason: nil, uuidAvailable: uuidAvailable)
    }

    /// 位置不可用的原因（nil = 可用）：存在 → 是目录 → 卷身份对得上 → 可写（必要时真写一次探测）
    private static func unavailabilityReason(of url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return "位置不存在（外接盘可能没连接）"
        }
        guard isDir.boolValue else { return "这个位置不是文件夹" }
        if let recorded = UserDefaults.standard.string(forKey: customDirUUIDKey),
           !recorded.isEmpty,
           let current = volumeUUID(of: url),
           current != recorded {
            return "挂载在这里的是另一块磁盘"
        }
        if FileManager.default.isWritableFile(atPath: url.path) { return nil }
        // isWritableFile 在外接盘/网络卷上偶尔误报，真写一次小文件确认（写完即删）
        let probe = url.appendingPathComponent(".sd-write-test")
        do {
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try? FileManager.default.removeItem(at: probe)
            return nil
        } catch {
            return "没有写入权限"
        }
    }

    private static func ensureDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// 卷 UUID（网络卷等可能拿不到 → nil，调用方退化成弱校验）
    private static func volumeUUID(of url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
    }

    /// `/Volumes/<卷>` 的卷根（不是 /Volumes 下的路径时返回 nil）
    private static func volumeRoot(of url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return nil }
        return URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true)
    }

    /// 输出目录：环境变量 SMARTDOWNLOADER_DIR 优先，其次用户自选目录（不可用则**临时回落**到默认目录），
    /// 默认 ~/Downloads/tx（Mac）/ Documents/Downloads（iOS）。
    /// 调用方无需关心回落：要展示“用户选的是哪、为什么回落”请用 `downloadsDirStatus()`。
    public static func downloadsDir(fileManager: FileManager = .default) -> URL {
        downloadsDirStatus(fileManager: fileManager).effective
    }

    /// Current destination plus the app-owned default directory. When an external drive reconnects,
    /// downloads made during fallback remain discoverable. Test roots never access the real library.
    public static func libraryRoots(fileManager: FileManager = .default) -> [URL] {
        let current = downloadsDir(fileManager: fileManager)
        if ProcessInfo.processInfo.environment["SMARTDOWNLOADER_DIR"] != nil { return [current] }
        let fallback = defaultDownloadsDir(fileManager: fileManager)
        if current.resolvingSymlinksInPath().standardizedFileURL == fallback.resolvingSymlinksInPath().standardizedFileURL { return [current] }
        return [current, fallback].filter { url in
            var directory: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
        }
    }

    public static func seriesDirectory(for raw: String, in root: URL? = nil) -> URL {
        (root ?? downloadsDir()).appendingPathComponent(sanitizeTitle(raw) ?? "download", isDirectory: true)
    }

    /// 同步管线：内部派后台线程；状态回写闭包可能在任意线程，宿主负责切主线程。
    /// - Parameters:
    ///   - task: 任务入参
    ///   - taskID: 取消键（一般传任务 id 字符串）
    ///   - onStatus: 状态回调
    ///   - completion: 结束回调（在管线线程触发）
    public func run(task: SDDownloadTask, taskID: String,
                    isCancelled: (@Sendable () -> Bool)? = nil,
                    onStatus: @escaping (SDTaskSnapshot) -> Void,
                    completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            self.perform(task: task, taskID: taskID, isCancelled: isCancelled, onStatus: { snapshot in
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
                         isCancelled external: (@Sendable () -> Bool)?,
                         onStatus: @escaping (SDTaskSnapshot) -> Void) {
        func cancelled() -> Bool { external?() ?? isCancelled(taskID) }
        func fetch(_ url: URL, range: SDByteRange? = nil) throws -> Data {
            if cancelled() { throw SDDownloadError.cancelled }
            if let session = fetcher as? SDURLSessionFetcher {
                return try session.fetchData(url, byteRange: range, retries: 3, cancelled: cancelled)
            }
            return try fetcher.fetchData(url, byteRange: range, retries: 3)
        }
        func playlistTextAt(_ url: URL) throws -> String {
            let data = try fetch(url)
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
        emit(.parsing, onStatus: onStatus)
        do {
            guard let startURL = URL(string: task.url), startURL.scheme != nil else {
                throw SDDownloadError.invalidURL
            }
            var playlistURL = startURL
            var text = try playlistTextAt(playlistURL)
            for _ in 0..<3 {
                if let best = SDPlaylistParser.bestVariantURI(in: text),
                   let resolved = URL(string: best, relativeTo: playlistURL)?.absoluteURL {
                    playlistURL = resolved
                    text = try playlistTextAt(playlistURL)
                } else { break }
            }
            let playlist = SDPlaylistParser.parse(text: text, base: playlistURL)
            guard !playlist.segments.isEmpty else { throw SDDownloadError.emptySegments }
            emit(.downloading, total: playlist.segments.count, onStatus: onStatus)

            var keys: [String: Data] = [:]
            for keyString in playlist.keyURLs {
                guard let keyURL = URL(string: keyString) else { continue }
                keys[keyString] = try fetch(keyURL)
            }
            var initData: Data?
            if let mapURL = playlist.initURL {
                initData = try fetch(mapURL)
            }

            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("sd_" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            // 每集只派发有限数量的工作线程；旧实现每片派发一个 block 再 wait，
            // 长播放列表会让 GCD 为阻塞的 block 大量创建线程，拖慢整个 App。
            let group = DispatchGroup()
            let errorLock = NSLock()
            var batchError: Error?
            var completed = 0
            let workerCount = min(Self.maxConcurrency, playlist.segments.count)
            for worker in 0..<workerCount {
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { group.leave() }
                    for index in stride(from: worker, to: playlist.segments.count, by: workerCount) {
                        if cancelled() { break }
                        Self.globalSliceSlots.wait()
                        defer { Self.globalSliceSlots.signal() }
                        if cancelled() { break }
                        let segment = playlist.segments[index]
                        do {
                            var data = try fetch(segment.url, range: segment.byteRange)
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
                        // 同一任务的进度按完成顺序回调，避免锁外回调交错导致进度倒退。
                        errorLock.lock()
                        completed += 1
                        onStatus(SDTaskSnapshot(state: .downloading, current: completed,
                                                total: playlist.segments.count))
                        errorLock.unlock()
                    }
                }
            }
            group.wait()
            if let batchError { throw batchError }
            if cancelled() { throw SDDownloadError.cancelled }

            emit(.saving, onStatus: onStatus)
            let isTS = Self.isTSStream(tempDir: tempDir, hasInit: initData != nil)
            let root = Self.downloadsDir()
            // 落盘布局由平台注入：Mac 平铺季目录、iOS 保留「剧名/第NN集」。
            let parentDir = layout.parentDirectory(task, root)
            let folderBase = layout.folderBase(task)
            guard Self.isInside(parentDir, root: root, permitRoot: true),
                  Self.isSafeComponent(folderBase) else { throw SDDownloadError.invalidOutputPath }
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            guard Self.isInside(parentDir, root: root, permitRoot: true) else { throw SDDownloadError.invalidOutputPath }

            // staging 与最终文件同卷；旧产物在新清单和所有切片准备完之前绝不动。
            let staging = parentDir.appendingPathComponent(".sd-stage-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            var preserveStaging = false
            defer { if !preserveStaging { try? FileManager.default.removeItem(at: staging) } }
            let ext = isTS ? "ts" : "m4s"
            for index in 0..<playlist.segments.count {
                if cancelled() { throw SDDownloadError.cancelled }
                let source = tempDir.appendingPathComponent(Self.tempSegName(index))
                let dest = staging.appendingPathComponent(String(format: "seg_%06d.%@", index, ext))
                try FileManager.default.moveItem(at: source, to: dest)
            }
            if !isTS, let initData {
                try initData.write(to: staging.appendingPathComponent("init.mp4"))
            }
            let playlistText = Self.buildLocalPlaylist(segments: playlist.segments, isTS: isTS)
            try playlistText.write(to: staging.appendingPathComponent("playlist.m3u8"), atomically: true, encoding: .utf8)
            let folder = try Self.commitPlaylist(staging: staging, parent: parentDir, base: folderBase,
                                                  replaceEpisode: layout.replaceExistingHLS && task.seriesName != nil && task.episodeSort != nil,
                                                  root: root, cancelled: cancelled, preserveStaging: &preserveStaging)
            let playlistURL2 = folder.appendingPathComponent("playlist.m3u8")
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

    /// 只允许真实路径位于已选择目录内，避免标题产生意外子目录。
    public static func isInside(_ candidate: URL, root: URL, permitRoot: Bool = false) -> Bool {
        let parent = root.standardizedFileURL.resolvingSymlinksInPath().path
        let path = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        return (permitRoot && path == parent) || path.hasPrefix(parent + "/")
    }

    private static func isSafeComponent(_ name: String) -> Bool {
        if name.hasPrefix(".sd-export-"), UUID(uuidString: String(name.dropFirst(".sd-export-".count))) != nil { return true }
        return !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\u{0000}")
    }

    /// 只在提交处串行。对已有完整 HLS 目录做同卷原子交换；其余情况只新增，
    /// 从不提前移除旧 MP4，也不删除无法确认归属的目录。
    private static func commitPlaylist(staging: URL, parent: URL, base: String, replaceEpisode: Bool,
                                       root: URL, cancelled: () -> Bool, preserveStaging: inout Bool) throws -> URL {
        commitLock.lock()
        defer { commitLock.unlock() }
        if cancelled() { throw SDDownloadError.cancelled }
        let fm = FileManager.default
        let preferred = parent.appendingPathComponent(base, isDirectory: true)
        guard isInside(preferred, root: root) else { throw SDDownloadError.invalidOutputPath }
        if replaceEpisode, fm.fileExists(atPath: preferred.appendingPathComponent("playlist.m3u8").path),
           (try? preferred.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
            // RENAME_SWAP 原子交换两个目录；交换失败时旧目录仍在原位。
            guard renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, preferred.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if cancelled() {
                // 此刻 staging 持有旧目录；交换回去后 defer 只删除新文件。
                guard renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, preferred.path, UInt32(RENAME_SWAP)) == 0 else {
                    // 恢复失败时保留旧数据到可见的独立备份，不让 staging 清理误删旧文件。
                    let backup = parent.appendingPathComponent("Recovered-" + UUID().uuidString, isDirectory: true)
                    preserveStaging = true
                    try? fm.moveItem(at: staging, to: backup)
                    throw SDDownloadError.network("取消时未能恢复原目录")
                }
                throw SDDownloadError.cancelled
            }
            return preferred
        }
        let folder = parent.appendingPathComponent(uniqueFolderName(base: base, in: parent), isDirectory: true)
        guard isInside(folder, root: root) else { throw SDDownloadError.invalidOutputPath }
        try fm.moveItem(at: staging, to: folder)
        if cancelled() {
            try? fm.removeItem(at: folder)
            throw SDDownloadError.cancelled
        }
        return folder
    }

    public static func macSeriesStem(_ name: String) -> String {
        let normalized = sanitizeTitle(seriesDisplayName(name)) ?? "download"
        var result = ""
        for character in normalized {
            let next = result + String(character)
            if next.utf8.count > 200 { break }
            result = next
        }
        return result.isEmpty ? "download" : result
    }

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
        let target = max(1, Int(max(0, min(maxDuration.isFinite ? maxDuration : 0, 86_400)).rounded(.up)))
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

    /// 剧名里的季号：「第二季」「第2季」「Season 2」「S2」→ 2；无季号 → 1。
    /// 从剧名解析季号：「S2 / Season 2 / 第2季 / 第二季 / 第十二季」。
    /// 中文数字用确定性组合算法（十进制：X十Y = X*10+Y），不用字典遍历——
    /// review M1（2026-12-11）：cnMap Dictionary 无序，「第十一季」含「一」「十」
    /// 两次命中哪个全看字典序，同一剧名跨进程会落到不同季目录。
    public static func seasonNumber(fromSeriesName name: String?) -> Int {
        guard let name, !name.isEmpty else { return 1 }
        let patterns = [#"(?:^|\s)(?:S|Season\s*)(\d+)(?:$|\s)"#,
                        #"第\s*(\d+)\s*季"#,
                        #"第\s*([一二三四五六七八九十]+)\s*季"#]
        for pattern in patterns {
            guard let range = name.range(of: pattern, options: .regularExpression) else { continue }
            let token = String(name[range])
            let digits = token.filter { $0.isNumber }
            if !digits.isEmpty, let n = Int(digits), n > 0 { return n }
            // 中文数字（确定性组合，覆盖 1–99）
            let cn = token.filter { "一二三四五六七八九十".contains($0) }
            if let n = chineseNumber(cn), n > 0 { return n }
        }
        return 1
    }

    /// 剧名剥掉季号尾巴（2026-12-11 用户拍板「s02 就代替了第二季」）：
    /// 「有五个姐姐的我第二季」→「有五个姐姐的我」；「XX 第3季」→「XX」；
    /// 「XX Season 4」→「XX」；「XX S05」→「XX」。无季号尾巴原样返回。
    /// 目录名再走 sanitizeTitle（文件系统非法字符）。
    public static func seriesDisplayName(_ name: String) -> String? {
        let patterns = [#"\s*第\s*([一二三四五六七八九十]+|\d+)\s*季\s*$"#,
                        #"\s*Season\s*\d+\s*$"#,
                        #"(?:^|\s)S\s*\d+\s*$"#]
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in patterns {
            guard let range = trimmed.range(of: pattern, options: .regularExpression) else { continue }
            trimmed = String(trimmed[trimmed.startIndex..<range.lowerBound])
                      .trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return trimmed.isEmpty ? name : trimmed
    }

    /// 中文数字 → 阿拉伯数字（一~九十九；「十」=10、「十四」=14、「二十」=20、「二十三」=23）。
    /// 非法组合（空串 / 连续多个「十」）返回 nil。
    private static func chineseNumber(_ text: some StringProtocol) -> Int? {
        let map: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
                                     "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]
        let chars = text.map { $0 }
        guard !chars.isEmpty, chars.allSatisfy({ map[$0] != nil }) else { return nil }
        // 「十」开头 = 10+尾数；无「十」且单字 = 直接映射；X十Y = X*10+Y
        if let tenFirst = chars.first, tenFirst == "十" {
            guard chars.count <= 2 else { return nil }
            let tail = chars.dropFirst().compactMap { map[$0] }.first
            return 10 + (tail ?? 0)
        }
        if chars.count == 1, let v = map[chars[0]] { return v }
        guard let tenIdx = chars.firstIndex(of: "十"), tenIdx == chars.index(chars.startIndex, offsetBy: 1),
              chars.count <= 3 else { return nil }
        let tens = map[chars[chars.startIndex]] ?? 0
        let ones = chars.count == 3 ? (map[chars[chars.index(chars.startIndex, offsetBy: 2)]] ?? 0) : 0
        return tens * 10 + ones
    }

    /// 从目录/文件名解析集号：两种口径——
    /// 「第NN集[ (n) ]」（两级 HLS 布局，非锚定以兼容「第01集(1)」去重，与 iOS 同规）
    /// 「epNN[.mp4]」（Mac 平铺 MP4 布局，须锚定结尾避免误伤含 "ep" 的普通词；
    /// 匹配前剥掉扩展名，否则 `\d\s*$` 被 ".mp4" 挡住）。
    /// **这是全库唯一的「名字 → 集号」入口**：调用方不要再自己 format/parse。
    public static func episodeSort(fromFolderName name: String) -> Int? {
        let stem = (name as NSString).deletingPathExtension
        for rawText in [stem, name] {
            let text = rawText.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
            // epNN 须锚定结尾（含 sNNepNN 变体，如「剧名_s02ep10」），
            // 避免误伤含 ep 的普通词；第NN集保持非锚定（兼容「第01集(1)」去重后缀）。
            // 注意 sNNepNN 只取 ep 后的数字（s02 是季号，不能混进集号）。
            for pattern in [#"(?:^|_)s\d+ep\s*(\d+)\s*$"#, #"(?:^|\s)ep\s*(\d+)\s*$"#, #"第\s*(\d+)\s*集"#] {
                guard let range = text.range(of: pattern, options: .regularExpression) else { continue }
                let matched = text[range]
                let digits: String
                if matched.range(of: #"ep"#, options: .regularExpression) != nil {
                    // 取最后一个 ep 之后的部分，剥掉季号前缀
                    digits = matched.split(separator: "e").last.map(String.init)?.filter { $0.isNumber } ?? ""
                } else {
                    digits = matched.filter { $0.isNumber }
                }
                if let sort = Int(digits) { return sort }
            }
        }
        return nil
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
