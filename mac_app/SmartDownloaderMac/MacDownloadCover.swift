import Foundation
import SwiftDownloadCore

/// 下载目录封面（2026-12-15 需求：Mac 下载文件的文件夹里必须放一张封面图；
/// 已经下过视频、但文件夹里没有图的补上）。
///
/// 放哪：
/// - 当前 Mac 平铺布局 `<下载根>/<剧名>/S01/<文件>`：`S01/cover.jpg` 与 `<剧名>/cover.jpg`
///   各一份（季目录里挨着视频文件，剧目录里按剧找）；
/// - 旧两级布局 `<下载根>/<剧名>/第NN集/...`：`<剧名>/cover.jpg`。
///
/// 图从哪来：`MacCoverCache` 本地 15 天缓存；没有/过期就开一次隐藏 WebView 收割
/// （与剧集页/我的页同一个 `MacCoverHarvester`，站点图床是密文，URLSession 直拉必失败）。
/// 收割失败只记日志，下次启动补扫时再试。
///
/// 线程约定：主线程只负责排队和 WebKit 收割；查库、探测和封面写盘在 utility 串行队列。
enum MacDownloadCovers {
    static let fileName = "cover.jpg"

    private struct Job {
        let site: String
        let dramaID: String
        var directories: [URL]
    }

    private static var jobs: [Job] = []
    private static var busy = false
    private static let ioQueue = DispatchQueue(label: "smartdownloader.download-cover", qos: .utility)

    // MARK: - 下载完成入口

    /// 一集下载落盘时调用（任意线程；内部切主线程排队）。
    /// - Parameter downloadedPath: 刚下载完的产物路径（HLS 集目录 / playlist.m3u8 / 最终 MP4 均可）。
    static func install(site: String, dramaID: String, downloadedPath: String) {
        guard !site.isEmpty, !dramaID.isEmpty else { return }
        let directories = missingDirectories(coverDirectories(for: URL(fileURLWithPath: downloadedPath)))
        guard !directories.isEmpty else { return }
        print("MAC_DBG [DownloadCover] install key=\(site)#\(dramaID) path=\(downloadedPath) dirs=\(directories.map(\.path))")
        DispatchQueue.main.async {
            enqueue(site: site, dramaID: dramaID, directories: directories)
        }
    }

    // MARK: - 存量补图

    /// 扫描当前下载目录，把「已经下过视频、文件夹里还没有 cover.jpg」的目录补上封面。
    /// 启动时 / 进下载页 / 改下载目录后调用；扫描与写盘在后台，WebKit 收割回主线程串行。
    static func backfillMissingCovers() {
        ioQueue.async {
            let root = SDDownloadEngine.downloadsDir().standardizedFileURL
            let candidates = backfillCandidates(root: root)
            guard !candidates.isEmpty else {
                print("MAC_DBG [DownloadCover] backfill 无缺图目录 root=\(root.path)")
                return
            }
            let summary = candidates.map {
                "\($0.site)#\($0.dramaID)→\($0.directories.map(\.lastPathComponent))"
            }
            print("MAC_DBG [DownloadCover] backfill 缺图 \(candidates.count) 组 root=\(root.path) \(summary)")
            DispatchQueue.main.async {
                for candidate in candidates {
                    enqueue(site: candidate.site, dramaID: candidate.dramaID,
                            directories: candidate.directories)
                }
            }
        }
    }

    private struct BackfillCandidate {
        let site: String
        let dramaID: String
        var directories: [URL]
    }

    /// 后台扫描（只读 DB/磁盘；不碰 UI/WebKit）。
    private static func backfillCandidates(root: URL) -> [BackfillCandidate] {
        let fm = FileManager.default
        let rootPath = root.path
        var byKey: [String: BackfillCandidate] = [:]
        func add(site: String, dramaID: String, dirs: [URL]) {
            let key = "\(site)#\(dramaID)"
            var candidate = byKey[key] ?? BackfillCandidate(site: site, dramaID: dramaID, directories: [])
            for dir in dirs where !candidate.directories.contains(where: {
                $0.standardizedFileURL.path == dir.standardizedFileURL.path
            }) {
                candidate.directories.append(dir)
            }
            byKey[key] = candidate
        }

        // 1) 数据库记录（最准）：drama_episodes.folder 指向 HLS 目录或最终 MP4。
        for record in SDDramaCache.recordedFolders() {
            let url = URL(fileURLWithPath: record.folder).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let dirs = coverDirectories(for: url).filter { dir in
                let path = dir.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { return false }
                var dirFlag: ObjCBool = false
                return fm.fileExists(atPath: path, isDirectory: &dirFlag)
                    && dirFlag.boolValue && !hasCover(dir)
            }
            guard !dirs.isEmpty else { continue }
            add(site: record.site, dramaID: record.dramaID, dirs: dirs)
        }

        // 2) 目录扫描兜底：库里有「剧名→身份」缓存，但目录记录缺失（旧下载/被清库）。
        let summaries = SDDramaCache.cachedSummaries()
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for seriesDir in children {
            guard (try? seriesDir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  !hasCover(seriesDir), containsDownloadedVideo(seriesDir) else { continue }
            let dirName = seriesDir.lastPathComponent
            var matched = false
            for summary in summaries {
                guard let name = summary.name else { continue }
                let stem = SDDownloadEngine.seriesDisplayName(name) ?? name
                let exact = SDDownloadEngine.sanitizeTitle(name) == dirName
                let stripped = SDDownloadEngine.sanitizeTitle(stem) == dirName
                guard exact || stripped else { continue }
                matched = true
                var dirs = [seriesDir]
                let season = SDDownloadEngine.seasonNumber(fromSeriesName: name)
                let seasonDir = seriesDir.appendingPathComponent(String(format: "S%02d", season),
                                                                 isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: seasonDir.path, isDirectory: &isDir), isDir.boolValue,
                   !hasCover(seasonDir) {
                    dirs.insert(seasonDir, at: 0)
                }
                add(site: summary.site, dramaID: summary.dramaID, dirs: dirs)
            }
            if !matched {
                print("MAC_DBG [DownloadCover] backfill 未认出剧名 dir=\(seriesDir.path)")
            }
        }
        return Array(byKey.values)
    }

    // MARK: - 目录规则

    /// 由下载产物路径推出要放封面的文件夹：
    /// - 当前平铺布局：`<剧名>/S01/<集目录或文件>` → `[S01, 剧名]`
    /// - 旧两级布局：`<剧名>/第NN集/...` → `[剧名]`
    static func coverDirectories(for path: URL) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: path.path, isDirectory: &isDir)
        var folder = (exists && !isDir.boolValue) ? path.deletingLastPathComponent() : path
        if looksLikeEpisodeContainer(folder) {
            folder = folder.deletingLastPathComponent()
        }
        if folder.lastPathComponent.range(of: #"^S\s*\d+$"#, options: .regularExpression) != nil {
            return [folder, folder.deletingLastPathComponent()]
        }
        return [folder]
    }

    /// 集容器目录（含 playlist.m3u8 或名字是 epNN / 剧名_sNNepNN / 第NN集）；
    /// 导出成功后 HLS 集目录会被删，此时靠名字识别。
    private static func looksLikeEpisodeContainer(_ dir: URL) -> Bool {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("playlist.m3u8").path) {
            return true
        }
        let name = dir.lastPathComponent
        return name.range(of: #"(?:^|[_\s])s\s*\d+\s*ep\s*\d+$|^ep\s*\d+$|第\s*\d+\s*集"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func hasCover(_ dir: URL) -> Bool {
        let cover = dir.appendingPathComponent(fileName)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cover.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return ((try? cover.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 0
    }

    /// 剧目录（`<剧名>/S01/...`）里至少有一个视频产物：MP4/MOV 或 HLS 播放列表。
    private static func containsDownloadedVideo(_ dir: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator {
            if ["mp4", "m4v", "mov", "m3u8"].contains(url.pathExtension.lowercased()) { return true }
        }
        return false
    }

    // MARK: - 主线程串行队列

    private static func missingDirectories(_ directories: [URL]) -> [URL] {
        let fm = FileManager.default
        return directories.filter { dir in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue && !hasCover(dir)
        }
    }

    private static func enqueue(site: String, dramaID: String, directories: [URL]) {
        guard !directories.isEmpty else { return }
        let missing = directories
        let key = "\(site)#\(dramaID)"
        if let index = jobs.firstIndex(where: { "\($0.site)#\($0.dramaID)" == key }) {
            jobs[index].directories = merged(jobs[index].directories, missing)
            print("MAC_DBG [DownloadCover] queue merge key=\(key) dirs=\(jobs[index].directories.map(\.lastPathComponent))")
            return
        }
        jobs.append(Job(site: site, dramaID: dramaID, directories: missing))
        print("MAC_DBG [DownloadCover] queue key=\(key) dirs=\(missing.map(\.lastPathComponent))")
        pump()
    }

    private static func merged(_ lhs: [URL], _ rhs: [URL]) -> [URL] {
        var result = lhs
        for url in rhs where !result.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
            result.append(url)
        }
        return result
    }

    private static func pump() {
        guard !busy, !jobs.isEmpty else { return }
        busy = true
        let job = jobs.removeFirst()
        let key = "\(job.site)#\(job.dramaID)"
        ioQueue.async {
            let missing = missingDirectories(job.directories)
            guard !missing.isEmpty else {
                DispatchQueue.main.async { finishOne() }
                return
            }
            if let cached = MacCoverCache.validURL(site: job.site, dramaID: job.dramaID) {
                let ok = write(cached, to: missing)
                print("MAC_DBG [DownloadCover] cache \(ok ? "ok" : "FAIL") key=\(key)")
                DispatchQueue.main.async { finishOne() }
                return
            }
            DispatchQueue.main.async {
                print("MAC_DBG [DownloadCover] harvest key=\(key)")
                let target = SDDramaTarget(site: job.site, dramaID: job.dramaID, episodeNumber: 1)
                MacCoverHarvester.harvest(target: target) { url in
                    ioQueue.async {
                        let ok = url.map { write($0, to: missing) } ?? false
                        print("MAC_DBG [DownloadCover] harvest \(ok ? "ok" : "FAIL") key=\(key)")
                        DispatchQueue.main.async { finishOne() }
                    }
                }
            }
        }
    }

    /// 让出一次主队列，避免命中缓存时 pump 递归过深。
    private static func finishOne() {
        busy = false
        DispatchQueue.main.async { pump() }
    }

    /// 把封面写到目标目录的 `cover.jpg`（已有不覆盖）。返回是否所有目标目录现在都有图。
    @discardableResult
    private static func write(_ cover: URL, to directories: [URL]) -> Bool {
        guard let data = try? Data(contentsOf: cover), !data.isEmpty else { return false }
        let fm = FileManager.default
        for dir in directories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if hasCover(dir) { continue }
            let dest = dir.appendingPathComponent(fileName)
            do {
                try data.write(to: dest, options: .atomic)
                print("MAC_DBG [DownloadCover] wrote \(dest.path) bytes=\(data.count)")
            } catch {
                print("MAC_DBG [DownloadCover] write FAIL \(dest.path) err=\(error.localizedDescription)")
            }
        }
        return directories.allSatisfy { dir in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return true }
            return hasCover(dir)
        }
    }
}
