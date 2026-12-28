// 同集去重冒烟（审查 P1-⑭ 固化入库）——AGENTS 24「同一部剧的同一集只允许一条记录」
// 声称的 5 项断言此前只在排障会话里跑过（产物 out/library_check_v2…v10 已被
// .gitignore 忽略、源码不在仓库），承重逻辑无可跑回归。本文件即为那份冒烟。
//
// 编译（依赖清单在 build.sh 里统一维护，共享包先编成模块）：
//   bash iOS/smoke/build.sh
// 运行（SMARTDOWNLOADER_DIR 指向 fixture 根，DownloadEngine.downloadsDir 会重定向过去）：
//   SMARTDOWNLOADER_DIR="$PWD/out/dedup-fixture" ./deduptest
//
// 断言（与 conventions-browser-downloads.md「同集去重」验收口径一致）：
//   1. 同集双目录只列一条：磁盘造 第01集 + 第01集(1)，loadLibrary 每集号只收一条且选中无后缀目录
//   2. 播放目录与列表一致：两侧共用 preferredEpisodeFolder（无后缀优先，否则最新），
//      列表落点 == 规则判读（规则漂移立即在这里炸）
//   3. 重试摘旧：registerEpisode 摘掉旧的失败尝试；重试已下载集不夺走能播的那份
//   4. 落盘后只留一条：keeper 为 done 时摘掉同集其余已结束记录（含 done）
//   5. 散装不去重：顶层散装目录各自成条（去重只按「剧名+集号」收口）
//   6. 集号在出生点钉住：registerEpisode 按 sort 判同集（标题漂移也不重复入队），
//      库条目从目录名解析出 sort（task.episodeSort 是全库唯一入口）
//
// 注：多文件 swiftc 只允许 main.swift 写顶层语句，故入口用 @main 包装。

import Foundation
import PlayerCore

@main
struct DedupTest {

    static var failedCount = 0

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok {
            print("PASS  \(name)")
        } else {
            failedCount += 1
            print("FAIL  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
        }
    }

    static func main() {
        let fm = FileManager.default
        let root = DownloadEngine.downloadsDir   // SMARTDOWNLOADER_DIR 重定向（fixture 根）
        try? fm.removeItem(at: root)             // 幂等：上一次运行的残留清掉

        /// 造一个「含 playlist.m3u8 的集目录」
        func makeEpisodeDir(_ path: String) {
            let dir = root.appendingPathComponent(path, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fm.createFile(atPath: dir.appendingPathComponent("playlist.m3u8").path, contents: Data("#EXTM3U\n".utf8))
        }

        // fixture：同集双目录（第01集 无后缀 + 第01集(1) 重下后缀）+ 两个散装目录
        makeEpisodeDir("去重样张/第01集")
        makeEpisodeDir("去重样张/第01集(1)")
        makeEpisodeDir("散装A")
        makeEpisodeDir("散装B")

        // DownloadManager.init() 里就跑 loadLibrary 扫盘，fixture 必须先就位
        let manager = DownloadManager()
        let initialDeadline = Date().addingTimeInterval(5)
        while manager.libraryRevision == 0, Date() < initialDeadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        check("启动后台扫描完成", manager.libraryRevision > 0)

        // ── 断言 1：同集双目录只列一条 ──
        let seriesTasks = manager.tasks.filter { $0.seriesName == "去重样张" }
        check("1a 同集双目录只列一条", seriesTasks.count == 1,
              "实际 \(seriesTasks.count) 条：\(seriesTasks.map { "\($0.title)(\($0.state))" })")
        let libraryRow = seriesTasks.first
        check("1b 选中无后缀目录", libraryRow?.outputURL?.path.hasSuffix("去重样张/第01集/playlist.m3u8") == true,
              "实际 \(libraryRow?.outputURL?.path ?? "nil")")

        // ── 断言 2：播放目录与列表一致（preferredEpisodeFolder 是列表/播放两侧共用规则）──
        let ep1 = root.appendingPathComponent("去重样张/第01集", isDirectory: true)
        let ep1Dup = root.appendingPathComponent("去重样张/第01集(1)", isDirectory: true)
        let preferred = DownloadManager.preferredEpisodeFolder([ep1Dup, ep1], sort: 1)
        check("2a 规则判读选无后缀", preferred?.lastPathComponent == "第01集",
              "实际 \(preferred?.lastPathComponent ?? "nil")")
        check("2b 列表落点 == 规则判读",
              libraryRow?.outputURL?.deletingLastPathComponent().resolvingSymlinksInPath().path == preferred?.resolvingSymlinksInPath().path,
              "列表 \(libraryRow?.outputURL?.deletingLastPathComponent().lastPathComponent ?? "nil") vs 规则 \(preferred?.lastPathComponent ?? "nil")")

        // ── 断言 3：重试摘旧 ──
        // 3a 旧的失败尝试被摘掉：手工登记一条 failed 的 第03集，再 registerEpisode 同名重试
        let oldFailed = DownloadTask(url: "", title: "第03集", seriesName: "去重样张")
        oldFailed.state = .failed("冒烟模拟失败")
        manager.register(oldFailed)
        _ = manager.registerEpisode(title: "第03集", seriesName: "去重样张", sort: 3)
        let sort3Rows = manager.tasks.filter { $0.seriesName == "去重样张" && $0.title == "第03集" }
        check("3a 重试后 第03集 只剩一条且为等待中",
              sort3Rows.count == 1 && sort3Rows.first?.state == .waiting,
              "实际 \(sort3Rows.count) 条：\(sort3Rows.map { "\($0.state)" })")

        // 3b 重试已下载集不夺走能播的那份：keeper 未 done 时 done 的库条目必须活着
        _ = manager.registerEpisode(title: "第01集", seriesName: "去重样张", sort: 1)
        let sort1Rows = manager.tasks.filter { $0.seriesName == "去重样张" && $0.title == "第01集" }
        check("3b 重试已下载集：done 库条目保留 + 新等待条目就位",
              sort1Rows.count == 2
                  && sort1Rows.filter { $0.state == .done }.count == 1
                  && sort1Rows.filter { $0.state == .waiting }.count == 1,
              "实际 \(sort1Rows.map { "\($0.title)(\($0.state))" })")

        // ── 断言 4：落盘后只留一条（keeper done 摘掉同集其余已结束记录，含 done）──
        let oldDone = DownloadTask(url: "", title: "第04集", seriesName: "去重样张")
        oldDone.state = .done
        oldDone.outputURL = root.appendingPathComponent("去重样张/第04集/playlist.m3u8")
        let anotherFailed = DownloadTask(url: "", title: "第04集", seriesName: "去重样张")
        anotherFailed.state = .failed("冒烟模拟失败")
        let newDone = DownloadTask(url: "", title: "第04集", seriesName: "去重样张")
        newDone.state = .done
        newDone.outputURL = root.appendingPathComponent("去重样张/第04集/playlist.m3u8")
        manager.register(oldDone)
        manager.register(anotherFailed)
        manager.register(newDone)
        // 模拟落盘成功的收尾路径：新任务 done 后摘同集旧尝试
        manager.pruneSupersededAttempts(series: "去重样张", sort: 4, keeper: newDone)
        let sort4Rows = manager.tasks.filter { $0.seriesName == "去重样张" && $0.title == "第04集" }
        check("4 落盘后同集只留 keeper 一条",
              sort4Rows.count == 1 && sort4Rows.first?.id == newDone.id,
              "实际 \(sort4Rows.count) 条：\(sort4Rows.map { "\($0.state)" })")

        // ── 断言 5：散装不去重 ──
        let standalone = manager.tasks.filter { $0.seriesName == nil }
        check("5 散装目录各自成条",
              standalone.count == 2 && Set(standalone.map(\.title)) == Set(["散装A", "散装B"]),
              "实际 \(standalone.map(\.title))")

        // ── 断言 6：集号钉在任务上，不再靠「第NN集」字符串 ──
        let before = manager.tasks.count
        _ = manager.registerEpisode(title: "第01集(标题漂移)", seriesName: "去重样张", sort: 1)
        check("6a 同集按 sort 判重（标题不同也不重复入队）",
              manager.tasks.count == before,
              "实际 \(before) → \(manager.tasks.count)")
        let pinned = manager.tasks.first { $0.seriesName == "去重样张" && $0.episodeSort == 1 }
        let renamed = pinned?.title
        pinned?.title = "第99集"   // 模拟目录改名/文案漂移
        check("6b 集号不随标题漂移",
              pinned?.episodeSort == 1,
              "标题 \(renamed ?? "nil") → \(pinned?.title ?? "nil") 集号=\(pinned?.episodeSort.map(String.init) ?? "nil")")
        pinned?.title = renamed ?? ""

        // ── 断言 7：下载态派生只有一份（EpisodePhaseResolver）──
        check("7a 磁盘已完成优先于任务失败",
              EpisodePhaseResolver.phase(available: true, taskState: .failed("x")) == .done)
        check("7b 下载中比例夹紧 0.03…0.99",
              EpisodePhaseResolver.phase(available: false, taskState: .downloading, current: 0, total: 0) == .active(0.03)
                  && EpisodePhaseResolver.phase(available: false, taskState: .downloading,
                                                current: 150, total: 100) == .active(0.99))
        check("7c 失败原因原样透出",
              EpisodePhaseResolver.phase(available: false, taskState: .failed("超时")) == .failed("超时"))

        // ── 断言 8：竖屏触摸的纯判据（轴锁 / 左缘 / 翻页兜底）──
        check("8a 轴锁：横向主导且过 6pt 才认领",
              PlayerGesturePolicy.shouldClaimSeek(dx: 10, dy: 2)
                  && !PlayerGesturePolicy.shouldClaimSeek(dx: 5, dy: 1)
                  && !PlayerGesturePolicy.shouldClaimSeek(dx: 10, dy: 12))
        check("8b 左缘守卫 <30pt 不 seek",
              PlayerGesturePolicy.isInEdgeGuard(startX: 29)
                  && !PlayerGesturePolicy.isInEdgeGuard(startX: 31))
        check("8c 翻页兜底方向与门槛",
              PlayerGesturePolicy.pageTurnStep(dy: -300, velocityY: 0, pageHeight: 874) == 1
                  && PlayerGesturePolicy.pageTurnStep(dy: 300, velocityY: 0, pageHeight: 874) == -1
                  && PlayerGesturePolicy.pageTurnStep(dy: -10, velocityY: 0, pageHeight: 874) == 0)
        check("8d 速度兜底：位移不够但速度够也翻页",
              PlayerGesturePolicy.pageTurnStep(dy: -10, velocityY: -700, pageHeight: 874) == 1)

        // 扫描已经排队后删除旧文件，旧快照不能让条目重新出现。
        let oldLoose = manager.tasks.first { $0.title == "散装A" }!
        let id = oldLoose.id
        let revision = manager.libraryRevision
        manager.refreshLibrary()
        _ = manager.deleteTasks(ids: [id])
        let deadline = Date().addingTimeInterval(5)
        while manager.libraryRevision <= revision + 1, Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        check("刷新期间删除不会复活文件", manager.libraryRevision > revision + 1
              && !manager.tasks.contains { $0.title == "散装A" })

        // 会话内完成的视频被文件 App 删除后，重扫必须摘掉记录。
        makeEpisodeDir("外部删除样张")
        let externallyDeleted = DownloadTask(url: "", title: "外部删除样张")
        externallyDeleted.outputURL = root.appendingPathComponent("外部删除样张/playlist.m3u8")
        externallyDeleted.isHLSFolder = true
        externallyDeleted.state = .done
        manager.register(externallyDeleted)
        try? fm.removeItem(at: root.appendingPathComponent("外部删除样张"))
        let beforeRefresh = manager.libraryRevision
        manager.refreshLibrary()
        let externalDeadline = Date().addingTimeInterval(5)
        while manager.libraryRevision <= beforeRefresh, Date() < externalDeadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        check("外部删除会话内已下载文件后记录消失", !manager.containsTask(id: externallyDeleted.id))

        // 已生成清理候选后刚打开播放，即使播放进度尚未落库，也应保留。
        let recentFolder = root.appendingPathComponent("清理样张/第01集")
        makeEpisodeDir("清理样张/第01集")
        let oldDate = Date().addingTimeInterval(-40 * 86400)
        try? fm.setAttributes([.creationDate: oldDate, .modificationDate: oldDate], ofItemAtPath: recentFolder.path)
        if let candidate = StaleDownloadService.candidates(olderThanDays: 15).first(where: { $0.folderURL.lastPathComponent == "第01集" && $0.seriesName == "清理样张" }) {
            check("未播放旧集最初符合清理条件", candidate.stillEligible(olderThanDays: 15))
            let identity = EpisodeActionsStore.identity(seriesName: candidate.seriesName, sort: candidate.sort,
                playlistURL: recentFolder.appendingPathComponent("playlist.m3u8"))
            EpisodeActionsStore.noteOpenedForPlayback(identity)
            check("候选生成后打开播放则保留", !candidate.stillEligible(olderThanDays: 15))
            check("自动清理关闭则保留", !candidate.stillEligible(olderThanDays: 0))
        } else { check("生成旧集清理候选", false) }

        if failedCount == 0 {
            print("DEDUPTEST PASS all assertions")
        } else {
            print("DEDUPTEST FAIL \(failedCount) 项")
            exit(1)
        }
    }
}
