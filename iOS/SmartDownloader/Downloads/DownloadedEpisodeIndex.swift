import Foundation

/// 已下载集索引：磁盘 →「集号 → 目录」。
///
/// 2026-11-23 之前同一条规则散在四处（DownloadManager 的列表扫描 / 体积对账 /
/// 播放队列的槽位扫描 / 启动清理），其中播放队列那份**不去重**，同集多目录时最后
/// 遍历到的赢——「列表显示的那条」与「播放实际打开的那份」因此可能不是同一份。
///
/// 这里只做一件事：按 `DownloadManager.preferredEpisodeFolder`（无后缀优先，其次最新）
/// 把每个集号收敛成一份，其余目录记进 `duplicates` 供日志/清理使用。
/// 调用方只读 `bySort`，不要各自再扫一遍目录。
struct DownloadedEpisodeIndex {

    struct Entry {
        let sort: Int
        /// 集目录（含 playlist.m3u8）
        let folderURL: URL
        let folderName: String
    }

    /// 集号 → 目录（已去重）
    let bySort: [Int: Entry]
    /// 同集被丢弃的目录（历史重下留下的「第01集(1)」等）
    let duplicates: [(sort: Int, kept: String, dropped: String)]
    /// 目录名解析不出集号的子目录（散装/旧命名）
    let unparsed: [URL]
    let seriesDirectory: URL

    /// 扫一个剧目录。目录不存在时返回空索引（不报错）。
    static func scan(seriesName: String) -> DownloadedEpisodeIndex {
        let dir = DownloadEngine.seriesDirectory(for: seriesName)
        return scan(seriesDirectory: dir)
    }

    static func scan(seriesDirectory dir: URL) -> DownloadedEpisodeIndex {
        let fm = FileManager.default
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var grouped: [Int: [URL]] = [:]
        var unparsed: [URL] = []
        for folder in subs {
            guard fm.fileExists(atPath: folder.appendingPathComponent("playlist.m3u8").path) else { continue }
            guard let sort = DownloadManager.episodeSort(fromFolderName: folder.lastPathComponent) else {
                unparsed.append(folder)
                continue
            }
            grouped[sort, default: []].append(folder)
        }

        var bySort: [Int: Entry] = [:]
        var duplicates: [(sort: Int, kept: String, dropped: String)] = []
        for (sort, folders) in grouped {
            let keep = DownloadManager.preferredEpisodeFolder(folders, sort: sort) ?? folders[0]
            bySort[sort] = Entry(sort: sort, folderURL: keep, folderName: keep.lastPathComponent)
            if folders.count > 1 {
                for folder in folders where folder != keep {
                    duplicates.append((sort, keep.lastPathComponent, folder.lastPathComponent))
                }
            }
        }
        duplicates.sort { $0.sort < $1.sort }
        return DownloadedEpisodeIndex(bySort: bySort, duplicates: duplicates,
                                      unparsed: unparsed, seriesDirectory: dir)
    }

    /// 集号 → 目录名（DownloadManager/镜像对账用的形态）
    var folderNamesBySort: [Int: String] {
        bySort.mapValues(\.folderName)
    }

    /// 集号 → playlist.m3u8（播放侧槽位用的形态）
    var playlistsBySort: [Int: URL] {
        bySort.mapValues { $0.folderURL.appendingPathComponent("playlist.m3u8") }
    }

    var isEmpty: Bool { bySort.isEmpty }
}
