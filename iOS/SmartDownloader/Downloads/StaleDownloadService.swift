import Foundation

// MARK: - 启动清理：很久没看且从没播过的已下载剧集（Service）
//
// 用户拍板 2026-11-20：超过配置期限 + 从未播放的集在启动时自动移除，
// 默认期限 15 天，可在「我的 → 设置 → 下载管理」调整或关闭自动清理；
// 以后要看用户会自己重新下载。删之前不弹确认。
//
// 口径（只看「剧名/第NN集/playlist.m3u8」两级结构）：
//   - 落盘时间取集目录的创建时间，缺失才退回修改时间；没有时间就跳过（不猜）
//   - 「从未播放」= episode_actions / local_actions 里没有播放进度，
//     且没有点赞/收藏（点赞收藏过的一律保留，避免误删行为数据）
//   - 只产候选，不删文件：删除统一由 DownloadManager.removeStaleDownloads 调
//     既有 deleteTasks(ids:) 完成，保证 tasks / 磁盘 / 行为数据三处一致
//
// 线程：本 Service 只做文件枚举 + SQLite 读，调用方在后台队列执行；
// 结果回主线程交给 DownloadManager 删除。

enum StaleDownloadService {

    struct Candidate {
        let folderURL: URL
        let seriesName: String
        let sort: Int
        let ageDays: Int
        let bytes: Int64
        let inode: UInt64
        let modification: Date?
        func stillEligible(olderThanDays: Int, now: Date = Date()) -> Bool {
            guard olderThanDays > 0,
                  let values = try? folderURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                  let date = values.creationDate ?? values.contentModificationDate,
                  date < now.addingTimeInterval(-Double(olderThanDays) * 86_400) else { return false }
            let identity = EpisodeActionsStore.identity(seriesName: seriesName, sort: sort,
                playlistURL: folderURL.appendingPathComponent("playlist.m3u8"))
            let actions = EpisodeActionsStore.actions(for: identity)
            return !EpisodeActionsStore.openedForPlayback(identity)
                && actions.positionSeconds <= 0 && !actions.liked && !actions.saved
        }
        func stillMatchesFile() -> Bool {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: folderURL.path) else { return false }
            return (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == inode && (attrs[.modificationDate] as? Date) == modification
        }
    }

    /// 扫描超过 olderThanDays 天、且从未有过任何观看/互动行为的已下载集
    static func candidates(olderThanDays: Int, now: Date = Date()) -> [Candidate] {
        guard olderThanDays > 0 else {
            print("CACHE OK[cleanup] skip reason=disabled olderThan=\(olderThanDays)")
            return []
        }
        let fm = FileManager.default
        let root = DownloadEngine.downloadsDir
        guard let seriesDirs = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            print("CACHE FAIL[cleanup] reason=rootScan root=\(root.path)")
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
                      let sort = DownloadManager.episodeSort(fromFolderName: folder.lastPathComponent) else { continue }

                // 创建时间比 playlist.m3u8 更接近「下载完成时刻」（下载完成才写 playlist），
                // 与 loadLibrary 的历史条目排序同一口径
                let values = try? folder.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                guard let attrs = try? fm.attributesOfItem(atPath: folder.path),
                      let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
                      let downloadedAt = values?.creationDate ?? values?.contentModificationDate,
                      downloadedAt < cutoff else { continue }

                let playlist = folder.appendingPathComponent("playlist.m3u8")
                let identity = EpisodeActionsStore.identity(
                    seriesName: seriesURL.lastPathComponent, sort: sort, playlistURL: playlist)
                let actions = EpisodeActionsStore.actions(for: identity)
                // 播过 / 点过赞 / 收藏过都算用过，一律不删
                guard actions.positionSeconds <= 0, !actions.liked, !actions.saved else { continue }

                result.append(Candidate(folderURL: folder,
                                        seriesName: seriesURL.lastPathComponent,
                                        sort: sort,
                                        ageDays: Int(now.timeIntervalSince(downloadedAt) / (24 * 3600)),
                                        bytes: DiskUsageService.directorySize(folder),
                                        inode: inode, modification: attrs[.modificationDate] as? Date))
            }
        }
        print("CACHE OK[cleanup] candidates=\(result.count) olderThan=\(olderThanDays)d")
        return result
    }
}
