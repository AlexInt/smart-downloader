// 数据层写路径冒烟（2026-12-12）——共享包迁移后，iOS 适配器的写映射必须可回归。
//
// 覆盖：
//   1. saveInfo 合并集列表 + markDownloaded + 按集号对账
//   2. savePageMeta 合并（tags 缺省/空串不覆盖旧值）
//   3. saveDetail 字段映射（提升列、每集权限、推荐列表、api_detail 整包）+ detailData 回读
//   4. EpisodeActionsStore 进度/点赞/收藏/历史/点赞剧 + 本地表键格式（带前导 `/`）+ 删除
//
// 编译：bash iOS/smoke/build.sh（共享包先编成模块）
// 运行：SMARTDOWNLOADER_DIR="$PWD/out/data-fixture" ./datatest

import Foundation
import Darwin
import SwiftDownloadCore

@main
struct DataTest {

    static let site = "https://data.test"
    static let dramaID = "9001"
    static var failedCount = 0

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok {
            print("PASS  \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
        } else {
            failedCount += 1
            print("FAIL  \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
        }
    }

    static func main() {
        // 每次跑用全新库，避免上一次的残留影响断言
        let db = DramaCache.dbURL
        try? FileManager.default.createDirectory(at: db.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: db.path + suffix))
        }

        saveInfoAndMirror()
        pageMeta()
        detail()
        actions()

        print(failedCount == 0 ? "DATATEST PASS" : "DATATEST FAIL \(failedCount)")
        exit(failedCount == 0 ? 0 : 1)
    }

    // MARK: 1. 集列表 / 下载镜像 / 按集号对账

    static func saveInfoAndMirror() {
        let info = DramaInfo(name: "数据/样张", updateStatus: "更新中", episodes: [
            ApiDramaEpisode(id: 101, sort: 1, playable: true),
            ApiDramaEpisode(id: 102, sort: 2, playable: true),
        ])
        DramaCache.saveInfo(site: site, dramaID: dramaID, info: info)
        check("saveInfo 集列表", DramaCache.load(site: site, dramaID: dramaID)?.episodes.count == 2)
        check("saveInfo 总集数", DramaCache.episodeTotal(site: site, dramaID: dramaID) == 2)

        // 剧名带 `/`：下载页只有目录名时按安全化规则也要能反查
        let sanitized = DownloadEngine.sanitizeTitle("数据/样张") ?? "数据/样张"
        check("按安全化剧名反查集号", DramaCache.allSorts(forSeriesName: sanitized) == [1, 2])

        DramaCache.markDownloaded(site: site, dramaID: dramaID, episodeID: 102,
                                  folder: "数据样张/第02集")
        let marked = DramaCache.load(site: site, dramaID: dramaID)?.episodes
        check("markDownloaded 写入镜像", marked?.first(where: { $0.id == 102 })?.downloaded == true,
              marked?.first(where: { $0.id == 102 })?.folder ?? "nil")

        // 磁盘只剩第 1 集：对账后 1 已下载、2 复位
        DramaCache.reconcileDownloaded(site: site, dramaID: dramaID, folders: [1: "数据样张/第01集"])
        let reconciled = DramaCache.load(site: site, dramaID: dramaID)?.episodes
        check("按集号对账：第 1 集", reconciled?.first(where: { $0.sort == 1 })?.downloaded == true)
        check("按集号对账：第 2 集复位", reconciled?.first(where: { $0.sort == 2 })?.downloaded == false)
        check("按剧名对账", {
            DramaCache.reconcileDownloaded(seriesName: "数据/样张", folders: [2: "数据样张/第02集"])
            let eps = DramaCache.load(site: site, dramaID: dramaID)?.episodes
            return eps?.first(where: { $0.sort == 1 })?.downloaded == false
                && eps?.first(where: { $0.sort == 2 })?.downloaded == true
        }())
    }

    // MARK: 2. 页面元数据合并

    static func pageMeta() {
        DramaCache.savePageMeta(site: site, dramaID: dramaID,
                                update: ["cover": "dom-cover", "intro": "DOM 简介", "tags": "悬疑 都市"])
        DramaCache.savePageMeta(site: site, dramaID: dramaID, update: ["cover": "dom-cover-2"])
        let entry = DramaCache.load(site: site, dramaID: dramaID)
        check("页面元数据合并封面", entry?.cover == "dom-cover-2")
        check("tags 缺省时保留旧值", entry?.tags == "悬疑 都市")
        check("intro 缺省时保留旧值", entry?.intro == "DOM 简介")

        DramaCache.savePageMeta(site: site, dramaID: dramaID, update: ["tags": ""])
        check("空 tags 不覆盖旧值", DramaCache.load(site: site, dramaID: dramaID)?.tags == "悬疑 都市")
    }

    // MARK: 3. 详情整包落库与回读

    static func detail() {
        let json = """
        {
          "video_id": 9001,
          "title": "数据样张",
          "description": "详情接口简介",
          "cover": "https://pic.test/cover.jpg",
          "actor_list": ["甲", "乙"],
          "episode_count": 3,
          "serialize_status_text": "连载中",
          "is_collected": true,
          "show_new": false,
          "episodes": [
            {"id": 101, "sort": 1, "title": "第一集", "duration": 90, "is_new": true,
             "access": {"state": "free", "can_play": true, "content_type": "video", "is_trial": false}},
            {"id": 102, "sort": 2, "title": "第二集", "is_new": false,
             "access": {"state": "vip", "can_play": false, "content_type": "coin", "is_trial": true}}
          ],
          "related_list": [
            {"video_id": 777, "title": "推荐一", "cover": "https://pic.test/r1.jpg",
             "tags": ["悬疑", "都市"], "play_count": 123, "play_count_text": "12.3W",
             "serialize_status_text": "完结", "content_access_type": "vip"}
          ],
          "access": {"trial_episode_count": 2, "reason": "vip"}
        }
        """
        guard let data = json.data(using: .utf8),
              let detail = try? JSONDecoder().decode(DramaDetailData.self, from: data) else {
            check("详情 JSON 解码", false)
            return
        }
        check("详情 JSON 解码", true)

        DramaCache.saveDetail(site: site, dramaID: dramaID, rawJSON: json, detail: detail)
        let cached = SDDramaCache.load(site: site, dramaID: dramaID)
        check("saveDetail 整包保留", cached?.apiDetail?.contains("\"video_id\"") == true)
        check("saveDetail 提升总集数", cached?.episodeCount == 3)
        check("saveDetail 每集权限", cached?.episodes.first(where: { $0.id == 102 })?.canPlay == false)
        check("saveDetail 每集新集标记", cached?.episodes.first(where: { $0.id == 101 })?.isNew == true)
        check("saveDetail 不动剧名", cached?.name == "数据/样张")
        check("saveDetail 不动 DOM 标签", cached?.tags == "悬疑 都市")
        check("saveDetail 详情封面进列", cached?.cover == "https://pic.test/cover.jpg")

        check("detailData 回读标题", DramaCache.detailData(site: site, dramaID: dramaID)?.title == "数据样张")
        check("详情集数参与总集数", DramaCache.episodeTotal(site: site, dramaID: dramaID) == 3)

        let related = DramaCache.relatedDramas(site: site, dramaID: dramaID)
        check("推荐列表条数", related.count == 1, "\(related.count)")
        check("推荐列表字段", related.first?.videoID == 777
              && related.first?.title == "推荐一"
              && related.first?.tags == ["悬疑", "都市"]
              && related.first?.playCount == 123
              && related.first?.contentAccessType == "vip")
        check("封面桩生效（无本地文件时保留远程 URL）",
              related.first?.cover == "https://pic.test/r1.jpg")
    }

    // MARK: 4. 行为数据

    static func actions() {
        let epID = MediaIdentity.episode(site: site, dramaID: dramaID, episodeID: 101)
        EpisodeActionsStore.savePosition(seconds: 42, total: 120, for: epID)
        var actions = EpisodeActionsStore.actions(for: epID)
        check("进度落库", actions.positionSeconds == 42 && actions.positionTotal == 120)
        check("进度对象", actions.position?.seconds == 42)

        EpisodeActionsStore.setLiked(true, for: epID)
        EpisodeActionsStore.setSaved(true, for: epID)
        actions = EpisodeActionsStore.actions(for: epID)
        check("点赞/收藏落库", actions.liked && actions.saved)

        let watched = EpisodeActionsStore.watchedDramas()
        check("历史行（JOIN 集号）", watched.count == 1 && watched.first?.lastSort == 1,
              "\(watched.count) lastSort=\(watched.first?.lastSort ?? -1)")
        let liked = EpisodeActionsStore.likedDramas()
        check("点赞剧列表", liked.count == 1 && liked.first?.dramaID == dramaID)

        // 本地兜底表：旧数据的键是带前导 `/` 的相对路径，不能换格式
        let file = DownloadEngine.downloadsDir.appendingPathComponent("散装样张/playlist.m3u8")
        let localID = EpisodeActionsStore.localIdentity(for: file)
        let key = EpisodeActionsStore.relativePath(for: file)
        check("本地键带前导斜杠", key.hasPrefix("/"), key)
        EpisodeActionsStore.savePosition(seconds: 5, total: 60, for: localID)
        check("本地进度落库", EpisodeActionsStore.allLocalActions()[key]?.positionSeconds == 5)

        EpisodeActionsStore.removeActions(for: epID)
        EpisodeActionsStore.removeActions(for: localID)
        check("删除集行为数据", EpisodeActionsStore.actions(for: epID).positionTotal == 0)
        check("删除本地行为数据", EpisodeActionsStore.allLocalActions().isEmpty)
    }
}
