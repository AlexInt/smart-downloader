import Foundation

// MARK: - 保留期清理（B6，与 iOS StaleDownloadService 同口径）

/// 超过保留期且从未播放过的已下载集，启动时自动移除。
/// C1 已落库：身份解析够明确时用 SQLite 行为数据做播放守卫；
/// 解析不到的散装资源仍按「未播」保守处理。
/// 偏好由宿主存储（macOS UserDefaults），核心只认参数。
public enum SDStaleCleaner {
    public struct Candidate: Sendable {
        public let folderURL: URL
        public let seriesName: String
        public let sort: Int
        public let ageDays: Int
        public let bytes: Int64
        public let isSingleFile: Bool
        fileprivate let originalModification: Date?
        fileprivate let originalInode: UInt64?
        public var playbackURL: URL {
            isSingleFile ? folderURL : folderURL.appendingPathComponent("playlist.m3u8")
        }
    }

    /// 扫描超过 olderThanDays 天的已下载集（只两级结构：剧名/第NN集/playlist.m3u8）。
    /// olderThanDays <= 0 = 关闭清理。
    public static func candidates(olderThanDays: Int, root: URL? = nil, now: Date = Date(), includeMP4: Bool = false) -> [Candidate] {
        guard olderThanDays > 0 else {
            print("MAC_DBG [cleanup] skip reason=disabled olderThan=\(olderThanDays)")
            return []
        }
        let fm = FileManager.default
        let dir = root ?? SDDownloadEngine.downloadsDir()
        guard let seriesDirs = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else {
            print("MAC_DBG [cleanup] rootScan FAIL root=\(dir.path)")
            return []
        }
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 24 * 3600)
        var result: [Candidate] = []
        for seriesURL in seriesDirs {
            guard (try? seriesURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  (try? seriesURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
                  SDDownloadEngine.isInside(seriesURL, root: dir) else { continue }
            let episodes = (try? fm.contentsOfDirectory(
                at: seriesURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for folder in episodes {
                guard SDDownloadEngine.isInside(folder, root: dir),
                      (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
                if includeMP4, let season = SDLibrary.seasonNumber(fromDirName: folder.lastPathComponent) {
                    let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
                    for file in files {
                        guard file.pathExtension.lowercased() == "mp4",
                              SDDownloadEngine.isInside(file, root: dir),
                              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
                              values.isRegularFile == true, values.isSymbolicLink != true,
                              let attrs = try? fm.attributesOfItem(atPath: file.path),
                              let modified = attrs[.modificationDate] as? Date, modified < cutoff,
                              let sort = SDDownloadEngine.episodeSort(fromFolderName: file.lastPathComponent),
                              file.deletingPathExtension().lastPathComponent.hasPrefix(seriesURL.lastPathComponent + "_" + String(format: "s%02dep", season)),
                              let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else { continue }
                        let name = season == 1 ? seriesURL.lastPathComponent : "\(seriesURL.lastPathComponent)第\(season)季"
                        result.append(Candidate(folderURL: file, seriesName: name, sort: sort,
                                                ageDays: Int(now.timeIntervalSince(modified) / 86400),
                                                bytes: Int64(values.fileSize ?? 0), isSingleFile: true,
                                                originalModification: modified, originalInode: inode))
                    }
                }
                guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                      fm.fileExists(atPath: folder.appendingPathComponent("playlist.m3u8").path),
                      let sort = SDDownloadEngine.episodeSort(fromFolderName: folder.lastPathComponent) else { continue }
                let values = try? folder.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                guard let downloadedAt = values?.creationDate ?? values?.contentModificationDate,
                      downloadedAt < cutoff else { continue }
                result.append(Candidate(folderURL: folder,
                                        seriesName: seriesURL.lastPathComponent,
                                        sort: sort,
                                        ageDays: Int(now.timeIntervalSince(downloadedAt) / (24 * 3600)),
                                        bytes: SDDownloadEngine.directorySize(folder), isSingleFile: false,
                                        originalModification: nil, originalInode: nil))
            }
        }
        print("MAC_DBG [cleanup] candidates=\(result.count) olderThan=\(olderThanDays)d")
        return result
    }

    /// 执行清理：删除候选目录（不弹确认，与 iOS 口径一致）。
    /// playedGuard 缺省时按 C1 行为数据判定「播过」，播放进度 > 0 即保留。
    @discardableResult
    public static func clean(candidates: [Candidate],
                             onRemoved: ((Candidate) -> Void)? = nil,
                             playedGuard: ((Candidate) -> Bool)? = nil) -> Int {
        let defaultGuard: (Candidate) -> Bool = { candidate in
            let playlist = candidate.playbackURL
            let identity = SDEpisodeActions.identity(seriesName: candidate.seriesName,
                                                     sort: candidate.sort,
                                                     playlistURL: playlist)
            let played = SDEpisodeActions.actions(for: identity).positionTotal > 0
            if played {
                print("MAC_DBG [cleanup] KEEP played id=\(identity.label)")
            }
            return played
        }
        var removed = 0
        for candidate in candidates {
            if (playedGuard ?? defaultGuard)(candidate) { continue }
            // 避免扫描与删除之间用户完成一次新下载，或文件被替换。
            if candidate.isSingleFile {
                guard let values = try? candidate.folderURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.folderURL.path),
                      (attrs[.modificationDate] as? Date) == candidate.originalModification,
                      (attrs[.type] as? FileAttributeType) == .typeRegular,
                      (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == candidate.originalInode else { continue }
            }
            do {
                try FileManager.default.removeItem(at: candidate.folderURL)
                removed += 1
                onRemoved?(candidate)
                print("MAC_DBG [cleanup] removed \(candidate.seriesName)/第\(candidate.sort)集 "
                      + "age=\(candidate.ageDays)d bytes=\(candidate.bytes)")
            } catch {
                print("MAC_DBG [cleanup] remove FAILED \(candidate.folderURL.path): \(error.localizedDescription)")
            }
        }
        return removed
    }
}

extension SDDownloadEngine {
    /// 目录大小（字节）；路径不存在返回 0
    public static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
