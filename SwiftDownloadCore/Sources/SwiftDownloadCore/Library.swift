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

    public static func scan(seriesDirectory dir: URL) -> SDEpisodeIndex {
        let fm = FileManager.default
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var grouped: [Int: [URL]] = [:]
        var unparsed: [URL] = []
        for folder in subs {
            guard fm.fileExists(atPath: folder.appendingPathComponent("playlist.m3u8").path) else { continue }
            guard let sort = SDDownloadEngine.episodeSort(fromFolderName: folder.lastPathComponent) else {
                unparsed.append(folder)
                continue
            }
            grouped[sort, default: []].append(folder)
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

    /// 无「(1)」后缀的目录优先，其次创建时间最新（与 iOS preferredEpisodeFolder 同规则）
    public static func preferredEpisodeFolder(_ urls: [URL], sort: Int) -> URL? {
        guard urls.count > 1 else { return urls.first }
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
    public let episodeSort: Int?
    public let url: URL
    public let kind: Kind
    public let createdAt: Date?
    public let sizeBytes: Int64?
}

public enum SDLibrary {
    /// 扫描整个下载根目录，产出已下载列表。
    /// 剧目录内部按 SDEpisodeIndex 去重（同集只留一份）；顶层散装 HLS 与 mp4 单文件也收录。
    public static func scan(root: URL? = nil) -> [SDLibraryItem] {
        let fm = FileManager.default
        let dir = root ?? SDDownloadEngine.downloadsDir()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        var items: [SDLibraryItem] = []
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                let playlist = entry.appendingPathComponent("playlist.m3u8")
                if fm.fileExists(atPath: playlist.path) {
                    items.append(makeItem(title: entry.lastPathComponent, playlist: playlist,
                                          series: nil, sort: nil))
                    continue
                }
                // 剧目录：同集去重后每集一条
                let index = SDEpisodeIndex.scan(seriesDirectory: entry)
                for dup in index.duplicates {
                    print("MAC_DBG [Library] 同集去重 series=\(entry.lastPathComponent) sort=\(dup.sort) "
                          + "keep=\(dup.kept) drop=\(dup.dropped)")
                }
                let kept = index.bySort.values.map(\.folderURL)
                    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) + index.unparsed
                for ep in kept {
                    let epPlaylist = ep.appendingPathComponent("playlist.m3u8")
                    items.append(makeItem(title: ep.lastPathComponent, playlist: epPlaylist,
                                          series: entry.lastPathComponent,
                                          sort: SDDownloadEngine.episodeSort(fromFolderName: ep.lastPathComponent)))
                }
            } else if ["mp4", "m4v", "mov"].contains(entry.pathExtension.lowercased()) {
                items.append(makeSingleFile(entry))
            }
        }
        return items
    }

    private static func makeItem(title: String, playlist: URL, series: String?, sort: Int?) -> SDLibraryItem {
        SDLibraryItem(id: playlist.standardizedFileURL.path,
                      title: title,
                      seriesName: series,
                      episodeSort: sort,
                      url: playlist,
                      kind: .hlsFolder,
                      createdAt: fileCreatedAt(playlist.deletingLastPathComponent()),
                      sizeBytes: directorySize(playlist.deletingLastPathComponent()))
    }

    private static func makeSingleFile(_ file: URL) -> SDLibraryItem {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        return SDLibraryItem(id: file.standardizedFileURL.path,
                             title: file.deletingPathExtension().lastPathComponent,
                             seriesName: nil,
                             episodeSort: nil,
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
    public static func delete(item: SDLibraryItem) -> Bool {
        let target = item.kind == .hlsFolder
            ? item.url.deletingLastPathComponent()
            : item.url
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
