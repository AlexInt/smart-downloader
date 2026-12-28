import Foundation

// MARK: - 已下载库扫描与去重（B5，与 iOS DownloadedEpisodeIndex 同口径）

/// 已下载集索引：磁盘 →「集号 → 目录」。同集多目录收敛成一份（无后缀优先，其次最新），
/// 其余记进 duplicates 供日志/清理。调用方只读 `bySort`，不要各自再扫目录。
public struct SDEpisodeIndex: Sendable {
    public struct Entry: Sendable {
        public let sort: Int
        public let folderURL: URL
        public let folderName: String
    }

    public let bySort: [Int: Entry]
    public let duplicates: [(sort: Int, kept: String, dropped: String)]
    public let unparsed: [URL]
    public let seriesDirectory: URL

    /// 集目录里的可播放单文件（mp4/m4v/mov）——「第一个」不确定（目录序无保证），
    /// 取最新修改的视频文件（review M5，2026-12-11）。
    public static func playableSingleFile(_ dir: URL, fileManager: FileManager) -> URL? {
        guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return files
            .filter { isPlayableVideoFile($0) }
            .max { stamp($0) < stamp($1) }
    }

    /// HLS 的初始化片段及进行中的重封装不是独立视频。
    public static func isPlayableVideoFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()),
              name != "init.mp4", !name.hasSuffix(".remux.mp4"), !name.hasPrefix(".") else { return false }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    /// 磁盘对账（2026-12-11 统一下载通道的事实源）：剧名 →「已下载集号集合」。
    /// 扫 tx/<剧名(剥季尾巴)>/<SNN>/ 下的 epNN.mp4（MP4-only 布局终态）。
    /// 浮层按钮「已下载✓」、选集格 done 态、已下载面板都以这份为准——
    /// SQLite 的 downloaded 标记不可靠（浮层管道不回写、旧布局迁移后路径失效）。
    ///
    /// **只认这部剧自己的那一季**（2026-12-12 用户实报「有五个姐姐的我 S01 没下载却显示
    /// 下载了几集」）：「X」与「X第二季」剥完季号后 stem 相同、共享同一个剧目录，
    /// 各自的集放在 S01 / S02 子目录里；把 S* 全扫等于把第二季下过的集算到第一季头上。
    public static func downloadedSorts(seriesName: String, fileManager: FileManager = .default) -> [Int] {
        downloadedFiles(seriesName: seriesName, fileManager: fileManager).keys.sorted()
    }

    /// 返回实际完整 MP4 路径，而不是只有集号；供 Finder/删除和缓存对账共同使用。
    public static func downloadedFiles(seriesName: String, fileManager: FileManager = .default, roots: [URL]? = nil) -> [Int: URL] {
        var results: [Int: URL] = [:]
        for root in roots ?? SDDownloadEngine.libraryRoots(fileManager: fileManager) {
            results.merge(downloadedFiles(seriesName: seriesName, root: root, fileManager: fileManager)) { first, _ in first }
        }
        return results
    }

    private static func downloadedFiles(seriesName: String, root: URL, fileManager: FileManager) -> [Int: URL] {
        let stem = SDDownloadEngine.macSeriesStem(seriesName)
        let season = SDDownloadEngine.seasonNumber(fromSeriesName: seriesName)
        // 兼容之前未安全化的目录（只读，且必须仍在根目录内）。
        let legacy = SDDownloadEngine.seriesDisplayName(seriesName) ?? seriesName
        let folders = Set([stem, legacy]).map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { SDDownloadEngine.isInside($0, root: root) }
        let seasonDirs = folders.flatMap { (try? fileManager.contentsOfDirectory(
            at: $0, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] }
            .filter { Self.seasonNumber(ofDirectory: $0.lastPathComponent) == season }
        var result: [Int: URL] = [:]
        // Native season directories win; old flat directories are still real downloaded files.
        // Never use the unqualified stem's flat files for season 2 or later.
        let fullNames = Set([seriesName, SDDownloadEngine.sanitizeTitle(seriesName) ?? seriesName])
        let flatDirs = (season == 1 ? folders : fullNames.map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { $0.lastPathComponent != stem && SDDownloadEngine.isInside($0, root: root) })
        for dir in seasonDirs.sorted(by: { $0.path < $1.path }) + flatDirs.sorted(by: { $0.path < $1.path }) {
            guard SDDownloadEngine.isInside(dir, root: root) else { continue }
            let index = scan(seriesDirectory: dir)
            for (sort, entry) in index.bySort where result[sort] == nil {
                guard SDDownloadEngine.isInside(entry.folderURL, root: root) else { continue }
                let url = entry.folderURL
                if isPlayableVideoFile(url) {
                    result[sort] = url
                } else if let mp4 = playableSingleFile(url, fileManager: fileManager),
                          SDDownloadEngine.isInside(mp4, root: root) {
                    result[sort] = mp4
                } else {
                    let playlist = url.appendingPathComponent("playlist.m3u8")
                    if SDDownloadEngine.isInside(playlist, root: root),
                       let text = try? String(contentsOf: playlist, encoding: .utf8),
                       text.contains("#EXT-X-ENDLIST") {
                        result[sort] = url
                    }
                }
            }
        }
        return result
    }

    /// 季目录名（S1 / S01 / s02）→ 季号；不是季目录返回 nil
    static func seasonNumber(ofDirectory name: String) -> Int? {
        guard let first = name.first, first == "S" || first == "s" else { return nil }
        return Int(name.dropFirst())
    }

    private static func stamp(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return values?.contentModificationDate ?? values?.creationDate ?? .distantPast
    }

    public static func scan(seriesDirectory dir: URL) -> SDEpisodeIndex {
        let fm = FileManager.default
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var grouped: [Int: [URL]] = [:]
        var unparsed: [URL] = []
        for item in subs {
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                // SNN 季目录是上一层结构、不是集——跳过（M6：混合布局时根层 scan 会
                // 再看到 SNN 目录，不能把它当 unparsed 集收录出坏条目）
                if item.lastPathComponent.range(of: #"^S\s*\d+$"#, options: .regularExpression) != nil {
                    continue
                }
                // 「第NN集」两级布局（存量）或 epNN 导出中间态（切片未清时残留）
                guard fm.fileExists(atPath: item.appendingPathComponent("playlist.m3u8").path)
                      || playableSingleFile(item, fileManager: fm) != nil else { continue }
                guard let sort = SDDownloadEngine.episodeSort(fromFolderName: item.lastPathComponent) else {
                    unparsed.append(item)
                    continue
                }
                grouped[sort, default: []].append(item)
            } else if isPlayableVideoFile(item) {
                guard let sort = SDDownloadEngine.episodeSort(fromFolderName: item.lastPathComponent) else {
                    unparsed.append(item)
                    continue
                }
                // 平铺 MP4 终态（2026-12-11 用户两次拍板）：
                // 「epNN.mp4」或「剧名_sNepNN.mp4」直接躺剧目录，导出成功后集目录已删
                grouped[sort, default: []].append(item)
            }
        }

        var bySort: [Int: Entry] = [:]
        var duplicates: [(sort: Int, kept: String, dropped: String)] = []
        for (sort, folders) in grouped {
            let keep = preferredEpisodeFolder(folders, sort: sort) ?? folders[0]
            bySort[sort] = Entry(sort: sort, folderURL: keep, folderName: keep.lastPathComponent)
            if folders.count > 1 {
                for folder in folders where folder != keep {
                    duplicates.append((sort, keep.lastPathComponent, folder.lastPathComponent))
                }
            }
        }
        let sortedDupes = duplicates.sorted { $0.sort < $1.sort }
        return SDEpisodeIndex(bySort: bySort, duplicates: sortedDupes,
                              unparsed: unparsed, seriesDirectory: dir)
    }

    /// 按剧名扫（剧目录由 `SDDownloadEngine.seriesDirectory(for:)` 推导）。
    /// iOS 侧原先自己算一遍目录再扫，现在两个 App 都走这一个入口。
    public static func scan(seriesName: String, fileManager: FileManager = .default) -> SDEpisodeIndex {
        scan(seriesDirectory: SDDownloadEngine.seriesDirectory(for: seriesName, in: nil))
    }

    /// 集号 → 目录名（缓存对账/镜像用的形态）
    public var folderNamesBySort: [Int: String] {
        bySort.mapValues(\.folderName)
    }

    /// 集号 → playlist.m3u8（播放侧槽位用的形态）
    public var playlistsBySort: [Int: URL] {
        bySort.mapValues { $0.folderURL.appendingPathComponent("playlist.m3u8") }
    }

    public var isEmpty: Bool { bySort.isEmpty }

    /// 同集多份时的优先规则：终态 epNN.mp4 最优先 → 无「(1)」后缀目录 → 创建时间最新（与 iOS 同规则）。
    public static func preferredEpisodeFolder(_ urls: [URL], sort: Int) -> URL? {
        guard urls.count > 1 else { return urls.first }
        let epFlat = String(format: "ep%d.mp4", sort)
        if let exact = urls.first(where: { $0.lastPathComponent == epFlat }) { return exact }
        let base = String(format: "第%02d集", sort)
        if let exact = urls.first(where: { $0.lastPathComponent == base }) { return exact }
        func stamp(_ url: URL) -> Date {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return values?.creationDate ?? values?.contentModificationDate ?? .distantPast
        }
        return urls.max { stamp($0) < stamp($1) }
    }
}

// MARK: - 已下载库条目 + 扫描（Downloads/<剧名>/<集>/playlist.m3u8 两级 + 散装 + 单文件）

/// 一条已下载记录（值类型；宿主自己决定 UI 形态）
public struct SDLibraryItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case hlsFolder          // playlist.m3u8 所在目录
        case singleFile         // mp4/m4v/mov 单文件
    }

    public let id: String           // 稳定 key：playlist 或文件的路径
    public let title: String
    public let seriesName: String?
    public let seasonNumber: Int?   // 剧名/SNN/ 两层布局的季号（S02 → 2）；无季层为 nil
    public let episodeSort: Int?
    public let url: URL
    public let kind: Kind
    public let createdAt: Date?
    public let sizeBytes: Int64?
}

public enum SDLibrary {
    /// 「S02」「S2」→ 2；非季目录返回 nil
    public static func seasonNumber(fromDirName name: String) -> Int? {
        guard let range = name.range(of: #"^S\s*(\d+)$"#, options: .regularExpression) else { return nil }
        return Int(name[range].filter { $0.isNumber })
    }

    /// 扫描整个下载根目录，产出已下载列表。
    /// 剧目录（含 剧名/SNN/ 两层季布局）内部按 SDEpisodeIndex 去重（同集只留一份）；
    /// 顶层散装 HLS 与 mp4 单文件也收录。
    public static func scanAll(roots: [URL]? = nil) -> [SDLibraryItem] {
        var seen = Set<String>()
        return (roots ?? SDDownloadEngine.libraryRoots()).flatMap { scan(root: $0) }.filter {
            seen.insert($0.url.resolvingSymlinksInPath().standardizedFileURL.path).inserted
        }
    }

    public static func scan(root: URL? = nil) -> [SDLibraryItem] {
        let fm = FileManager.default
        let dir = root ?? SDDownloadEngine.downloadsDir()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var items: [SDLibraryItem] = []
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            guard SDDownloadEngine.isInside(entry, root: dir) else { continue }
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                let playlist = entry.appendingPathComponent("playlist.m3u8")
                if fm.fileExists(atPath: playlist.path) {
                    items.append(makeItem(title: entry.lastPathComponent, playlist: playlist,
                                          series: nil, season: nil, sort: nil))
                    continue
                }
                let seriesName = entry.lastPathComponent
                // 剧名/SNN/ 两层季布局（2026-12-11 用户拍板）：季目录逐层进列表。
                // review M6：季目录不能「非空即跳过根层」——混合存量（老「第NN集/」目录 +
                // 新 SNN 目录共存）时两层都要收录。
                let subs = (try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                let seasonDirs = subs.filter {
                    ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false)
                        && seasonNumber(fromDirName: $0.lastPathComponent) != nil
                }
                if !seasonDirs.isEmpty {
                    for seasonDir in seasonDirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        let season = seasonNumber(fromDirName: seasonDir.lastPathComponent) ?? 0
                        appendEpisodes(in: seasonDir, seriesName: seriesName, season: season, fm: fm, into: &items)
                    }
                }
                // 根层剩余集（老「第NN集/」目录 + 平铺 MP4）——与季目录共存时也收录（M6）
                appendEpisodes(in: entry, seriesName: seriesName, season: nil, fm: fm, into: &items)
            } else if SDEpisodeIndex.isPlayableVideoFile(entry) {
                items.append(makeSingleFile(entry))
            }
        }
        return items
    }

    /// 收录一个目录下的集（SNN 季目录或单层剧目录）：同集去重 + MP4 优先 + 平铺 MP4。
    private static func appendEpisodes(in dir: URL, seriesName: String, season: Int?,
                                       fm: FileManager, into items: inout [SDLibraryItem]) {
        let index = SDEpisodeIndex.scan(seriesDirectory: dir)
        for dup in index.duplicates {
            print("MAC_DBG [Library] 同集去重 series=\(seriesName) sort=\(dup.sort) "
                  + "keep=\(dup.kept) drop=\(dup.dropped)")
        }
        let kept = index.bySort.values.map(\.folderURL)
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) + index.unparsed
        for ep in kept {
            guard SDDownloadEngine.isInside(ep, root: dir) else { continue }
            let isDir = (try? ep.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDir {
                // epNN.mp4 平铺终态（2026-12-11 用户拍板）：条目就是 MP4 本身，无集目录。
                // sort 从文件名自解析：文件名里的 _sNNepNN 已含季号语义。
                items.append(makeSingleFile(ep, series: seriesName,
                                            season: season,
                                            sort: SDDownloadEngine.episodeSort(fromFolderName: ep.lastPathComponent)))
                continue
            }
            // 集目录：优先 MP4 单文件（导出后 HLS 已删）；无 MP4 才回退 playlist.m3u8
            if let mp4 = SDEpisodeIndex.playableSingleFile(ep, fileManager: fm) {
                items.append(makeSingleFile(mp4, series: seriesName, season: season,
                                            sort: SDDownloadEngine.episodeSort(fromFolderName: mp4.lastPathComponent)
                                                                    ?? SDDownloadEngine.episodeSort(fromFolderName: ep.lastPathComponent)))
            } else {
                let epPlaylist = ep.appendingPathComponent("playlist.m3u8")
                items.append(makeItem(title: ep.lastPathComponent, playlist: epPlaylist,
                                      series: seriesName, season: season,
                                      sort: SDDownloadEngine.episodeSort(fromFolderName: ep.lastPathComponent)))
            }
        }
    }

    /// 目录里第一个可播放单文件（mp4/m4v/mov）——SDLibrary 侧别名，指 SDEpisodeIndex 的实现。
    private static func playableSingleFile(_ dir: URL, fileManager: FileManager) -> URL? {
        SDEpisodeIndex.playableSingleFile(dir, fileManager: fileManager)
    }

    private static func makeItem(title: String, playlist: URL, series: String?, season: Int?, sort: Int?) -> SDLibraryItem {
        SDLibraryItem(id: playlist.standardizedFileURL.path,
                      title: title,
                      seriesName: series,
                      seasonNumber: season,
                      episodeSort: sort,
                      url: playlist,
                      kind: .hlsFolder,
                      createdAt: fileCreatedAt(playlist.deletingLastPathComponent()),
                      sizeBytes: directorySize(playlist.deletingLastPathComponent()))
    }

    private static func makeSingleFile(_ file: URL, series: String? = nil, season: Int? = nil, sort: Int? = nil) -> SDLibraryItem {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        return SDLibraryItem(id: file.standardizedFileURL.path,
                             title: file.deletingPathExtension().lastPathComponent,
                             seriesName: series,
                             seasonNumber: season,
                             episodeSort: sort,
                             url: file,
                             kind: .singleFile,
                             createdAt: values?.creationDate ?? values?.contentModificationDate,
                             sizeBytes: Int64(values?.fileSize ?? 0))
    }

    static func fileCreatedAt(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    static func directorySize(_ url: URL) -> Int64? {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// 删除一条记录：HLS 删整个集目录，单文件删文件本身。返回是否删除成功。
    @discardableResult
    public static func delete(item: SDLibraryItem, allowedRoots: [URL]? = nil) -> Bool {
        let target = item.kind == .hlsFolder
            ? item.url.deletingLastPathComponent()
            : item.url
        if let allowedRoots, !allowedRoots.contains(where: { SDDownloadEngine.isInside(target, root: $0) }) { return false }
        do {
            try FileManager.default.removeItem(at: target)
            print("MAC_DBG [Library] deleted \(target.path)")
            return true
        } catch {
            print("MAC_DBG [Library] delete FAILED \(target.path): \(error.localizedDescription)")
            return false
        }
    }
}

/// A final episode alone never proves an entire series has been saved.
public enum SDSeriesCompletion {
    public static func isComplete(requiredSorts: Set<Int>, advertisedTotal: Int?, downloadedSorts: Set<Int>) -> Bool {
        !requiredSorts.isEmpty && (advertisedTotal ?? 0) <= requiredSorts.count
            && requiredSorts.isSubset(of: downloadedSorts)
    }
}
