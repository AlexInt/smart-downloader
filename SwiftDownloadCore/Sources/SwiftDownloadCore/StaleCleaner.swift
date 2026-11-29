import Foundation

// MARK: - 保留期清理（B6，与 iOS StaleDownloadService 同口径，去掉行为数据依赖）

/// 超过保留期且从未播放过的已下载集，启动时自动移除。
/// Mac 暂无 SQLite 行为数据（C1 未做），「从未播放」暂时无法判定——
/// 只要落盘时间超期即列为候选；等 C1 落库后接入播放进度/点赞/收藏守卫。
/// 偏好由宿主存储（macOS UserDefaults），核心只认参数。
public enum SDStaleCleaner {
    public struct Candidate: Sendable {
        public let folderURL: URL
        public let seriesName: String
        public let sort: Int
        public let ageDays: Int
        public let bytes: Int64
    }

    /// 扫描超过 olderThanDays 天的已下载集（只两级结构：剧名/第NN集/playlist.m3u8）。
    /// olderThanDays <= 0 = 关闭清理。
    public static func candidates(olderThanDays: Int, root: URL? = nil, now: Date = Date()) -> [Candidate] {
        guard olderThanDays > 0 else {
            print("MAC_DBG [cleanup] skip reason=disabled olderThan=\(olderThanDays)")
            return []
        }
        let fm = FileManager.default
        let dir = root ?? SDDownloadEngine.downloadsDir()
        guard let seriesDirs = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            print("MAC_DBG [cleanup] rootScan FAIL root=\(dir.path)")
            return []
        }
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 24 * 3600)
        var result: [Candidate] = []
        for seriesURL in seriesDirs {
            guard (try? seriesURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let episodes = (try? fm.contentsOfDirectory(
                at: seriesURL, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for folder in episodes {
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
                                        bytes: SDDownloadEngine.directorySize(folder)))
            }
        }
        print("MAC_DBG [cleanup] candidates=\(result.count) olderThan=\(olderThanDays)d")
        return result
    }

    /// 执行清理：删除候选目录（不弹确认，与 iOS 口径一致）。
    /// playedGuard：宿主传入「该集是否播过」的判定（Mac 当前传 nil = 全部按未播处理）。
    @discardableResult
    public static func clean(candidates: [Candidate],
                             playedGuard: ((Candidate) -> Bool)? = nil) -> Int {
        var removed = 0
        for candidate in candidates {
            if let playedGuard, playedGuard(candidate) { continue }
            do {
                try FileManager.default.removeItem(at: candidate.folderURL)
                removed += 1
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
