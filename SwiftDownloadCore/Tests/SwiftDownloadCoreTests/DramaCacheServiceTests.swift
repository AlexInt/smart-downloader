import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class DramaCacheServiceTests: XCTestCase {
    private var dbURL: URL!

    override func setUp() {
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-cache-\(UUID().uuidString).sqlite3")
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + suffix))
        }
    }

    func testSaveLoadAndReconcileDownloadMirror() throws {
        let episodes = [
            SDCachedEpisode(id: 101, sort: 1, playable: true, canPlay: true),
            SDCachedEpisode(id: 102, sort: 2, playable: false, canPlay: true),
        ]
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "42", name: "测试剧",
                              updateStatus: "更新中", cover: "cover", intro: "简介", tags: "悬疑 都市",
                              episodeCount: 12, apiDetail: "{\"raw\":true}", pageMeta: "{\"tags_source\":\"api\"}",
                              episodes: episodes, dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertEqual(loaded.name, "测试剧")
        XCTAssertEqual(loaded.apiDetail, "{\"raw\":true}")
        XCTAssertEqual(loaded.episodes.count, 2)
        XCTAssertEqual(loaded.episodes.first?.sort, 1)
        XCTAssertEqual(SDDramaCache.episodeTotal(site: "https://smoke.test", dramaID: "42", dbURL: dbURL), 12)

        SDDramaCache.markDownloaded(site: "https://smoke.test", dramaID: "42",
                                    episodeID: 101, folder: "测试剧/第01集", dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL)?
            .episodes.first?.folder, "测试剧/第01集")

        SDDramaCache.reconcileDownloaded(site: "https://smoke.test", dramaID: "42",
                                         foldersByEpisodeID: [102: "测试剧/第02集"], dbURL: dbURL)
        let reconciled = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertFalse(reconciled.episodes[0].downloaded)
        XCTAssertTrue(reconciled.episodes[1].downloaded)
    }

    func testEpisodeListRollsBackOnPartialWriteFailure() throws {
        let site = "https://smoke.test"
        SDDramaCache.saveEpisodeList(site: site, dramaID: "42", name: "旧剧",
                                     updateStatus: nil, episodes: [SDCachedEpisode(id: 101, sort: 1, playable: true)], dbURL: dbURL)
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TRIGGER fail_episode_insert BEFORE INSERT ON drama_episodes
            WHEN NEW.episode_id = 99 BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        SDDramaCache.saveEpisodeList(site: site, dramaID: "42", name: "新剧",
                                     updateStatus: nil, episodes: [SDCachedEpisode(id: 99, sort: 2, playable: true)], dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: site, dramaID: "42", dbURL: dbURL))
        XCTAssertEqual(loaded.name, "旧剧")
        XCTAssertEqual(loaded.episodes.map(\.id), [101])
    }

    func testAmbiguousLegacyNameNeverGuessesMostRecentDrama() throws {
        for (site, id, episodeID) in [("https://different-one.test", "1", 101), ("https://different-two.test", "2", 201)] {
            SDDramaCache.saveEpisodeList(site: site, dramaID: id, name: "同名剧", updateStatus: nil,
                                        episodes: [SDCachedEpisode(id: episodeID, sort: 1, playable: true)], dbURL: dbURL)
        }
        XCTAssertNil(SDDramaCache.seriesIdentity(forSeriesName: "同名剧", dbURL: dbURL))
    }

    func testStorageReservationSeparatesSameNameAcrossSites() throws {
        let one = "https://one.test", two = "https://two.test"
        SDDramaCache.saveEpisodeList(site: one, dramaID: "7", name: "Demo Show 第二季", updateStatus: nil,
                                     episodes: [SDCachedEpisode(id: 101, sort: 1, playable: true)], dbURL: dbURL)
        let first = SDDramaCache.storageName(for: "Demo Show 第二季", site: one, dramaID: "7", dbURL: dbURL)
        SDDramaCache.saveEpisodeList(site: two, dramaID: "7", name: "Demo_Show 第二季", updateStatus: nil,
                                     episodes: [SDCachedEpisode(id: 201, sort: 1, playable: true)], dbURL: dbURL)
        let second = SDDramaCache.storageName(for: "Demo_Show 第二季", site: two, dramaID: "7", dbURL: dbURL)
        XCTAssertNotEqual(SDDownloadEngine.macSeriesStem(first), SDDownloadEngine.macSeriesStem(second))
        XCTAssertEqual(SDDownloadEngine.seasonNumber(fromSeriesName: second), 2)
        XCTAssertEqual(SDDramaCache.storageName(for: "Changed title", site: one, dramaID: "7", dbURL: dbURL), first)
        XCTAssertEqual(SDDramaCache.seriesIdentity(forSeriesName: first, dbURL: dbURL)?.site, one)
        XCTAssertEqual(SDDramaCache.seriesIdentity(forSeriesName: second, dbURL: dbURL)?.site, two)
    }

    func testSeriesIdentityResolvesSanitizedSeriesName() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "7", name: "剧/名:测试",
                              updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 77, sort: 3, playable: true)], dbURL: dbURL)
        let normalized = try XCTUnwrap(SDDownloadEngine.sanitizeTitle("剧/名:测试"))
        let identity = try XCTUnwrap(SDDramaCache.seriesIdentity(forSeriesName: normalized, dbURL: dbURL))
        XCTAssertEqual(identity.dramaID, "7")
        XCTAssertEqual(identity.episodeIDsBySort[3], 77)
    }

    func testSaveDetailKeepsWholePayloadAndReplacesRelated() throws {
        let fields: [String: Any] = [
            "api_title": "详情标题", "episode_count": 10, "score": 8.5,
            "cover": "detail-cover", "access": ["trial_episode_count": 2],
            "urge": ["count": 3], "show_new": true,
        ]
        let episodes = [SDDetailEpisode(id: 1, sort: 1, title: "第一集", duration: 90,
                                        resolution: "1080P", isNew: true, accessState: "free",
                                        canPlay: true, contentType: "video", isTrial: false)]
        let related = [SDRecommendation(videoID: 9, title: "推荐剧", cover: "rec-cover",
                                        tags: "悬疑", playCount: 100, playCountText: "100",
                                        serializeStatusText: "更新中", contentAccessType: "free")]
        SDDramaCache.saveDetail(site: "https://smoke.test", dramaID: "42",
                                rawJSON: "{\"raw\":\"detail\"}", fields: fields,
                                episodes: episodes, related: related, dbURL: dbURL)

        guard let db = SDDramaDatabase.open(dbURL: dbURL) else { return XCTFail("open failed") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT api_detail, api_title, episode_count, score, access_json, urge_json, show_new
        FROM drama_cache WHERE site=? AND drama_id=?;
        """
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "{\"raw\":\"detail\"}")
        XCTAssertEqual(SDBind.columnText(stmt, 1), "详情标题")
        XCTAssertEqual(SDBind.columnInt(stmt, 2), 10)
        XCTAssertEqual(SDBind.columnDouble(stmt, 3), 8.5)
        XCTAssertTrue((SDBind.columnText(stmt, 4) ?? "").contains("trial_episode_count"))
        XCTAssertEqual(SDBind.columnInt(stmt, 6), 1)
        sqlite3_finalize(stmt)

        stmt = nil
        XCTAssertEqual(sqlite3_prepare_v2(db,
            "SELECT title, is_new, can_play, content_type FROM drama_episodes WHERE site=? AND drama_id=?;",
            -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "第一集")
        XCTAssertEqual(SDBind.columnInt(stmt, 1), 1)
        XCTAssertEqual(SDBind.columnInt(stmt, 2), 1)
        sqlite3_finalize(stmt)

        stmt = nil
        XCTAssertEqual(sqlite3_prepare_v2(db,
            "SELECT title, position FROM drama_related WHERE site=? AND drama_id=?;",
            -1, &stmt, nil), SQLITE_OK)
        SDBind.text(stmt, 1, "https://smoke.test")
        SDBind.text(stmt, 2, "42")
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(SDBind.columnText(stmt, 0), "推荐剧")
        XCTAssertEqual(SDBind.columnInt(stmt, 1), 0)
        sqlite3_finalize(stmt)
    }

    /// 行先被 `saveInfo` 建过时，`saveDetail` 的 upsert 必须把整包与抓取时间写进去，
    /// 且再次调用要能覆盖（2026-12-12 冒烟抓到的真实缺陷）。
    func testSaveDetailUpsertsPayloadOnExistingRow() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "42", name: "已有行",
                              updateStatus: nil, cover: "dom", intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 1, sort: 1, playable: true)], dbURL: dbURL)
        let fields: [String: Any] = ["api_title": "第一次", "episode_count": 5]
        SDDramaCache.saveDetail(site: "https://smoke.test", dramaID: "42",
                                rawJSON: "{\"v\":1}", fields: fields, episodes: [], related: [],
                                dbURL: dbURL)
        var loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertEqual(loaded.apiDetail, "{\"v\":1}")
        XCTAssertNotNil(loaded.detailFetchedAt)
        XCTAssertEqual(loaded.episodeCount, 5)

        SDDramaCache.saveDetail(site: "https://smoke.test", dramaID: "42",
                                rawJSON: "{\"v\":2}", fields: ["api_title": "第二次"],
                                episodes: [], related: [], dbURL: dbURL)
        loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL))
        XCTAssertEqual(loaded.apiDetail, "{\"v\":2}")
        XCTAssertEqual(loaded.name, "已有行", "saveDetail 不能覆盖下载接口写入的剧名")
    }

    /// 下载接口的集列表合并：新增集入、消失集删、已下载与详情元数据都不被覆盖；
    /// 也不能把 DOM/详情写入的 cover/intro/tags 冲成 nil（与 saveInfo 的分工）。
    func testSaveEpisodeListDropsVanishedAndPreservesMetadata() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "1", name: "剧一",
                              updateStatus: "更新中", cover: "cover-1", intro: "简介-1", tags: "悬疑",
                              episodeCount: 12, apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 11, sort: 1, playable: true),
                                         SDCachedEpisode(id: 12, sort: 2, playable: true)],
                              dbURL: dbURL)
        SDDramaCache.markDownloaded(site: "https://smoke.test", dramaID: "1",
                                    episodeID: 11, folder: "剧一/第01集", dbURL: dbURL)

        SDDramaCache.saveEpisodeList(site: "https://smoke.test", dramaID: "1", name: "剧一",
                                     updateStatus: "已完结",
                                     episodes: [SDCachedEpisode(id: 12, sort: 2, playable: true),
                                                SDCachedEpisode(id: 13, sort: 3, playable: true)],
                                     dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "1", dbURL: dbURL))
        XCTAssertEqual(loaded.cover, "cover-1")
        XCTAssertEqual(loaded.intro, "简介-1")
        XCTAssertEqual(loaded.tags, "悬疑")
        XCTAssertEqual(loaded.updateStatus, "已完结")
        XCTAssertEqual(loaded.episodes.map(\.id), [12, 13])
        XCTAssertNil(loaded.episodes.first(where: { $0.id == 11 }))
        XCTAssertEqual(loaded.episodes.first(where: { $0.id == 12 })?.downloaded, false)
    }

    /// 下载回调早于集列表落库时，镜像行要被补建；下一次集列表补齐 sort 后仍保持已下载。
    func testMarkDownloadedUpsertsMissingRow() throws {
        SDDramaCache.markDownloaded(site: "https://smoke.test", dramaID: "2",
                                    episodeID: 500, folder: "剧二/第05集", dbURL: dbURL)
        XCTAssertNil(SDDramaCache.load(site: "https://smoke.test", dramaID: "2", dbURL: dbURL),
                     "sort 未补齐前不上选集列表")

        SDDramaCache.saveEpisodeList(site: "https://smoke.test", dramaID: "2", name: "剧二",
                                     updateStatus: nil,
                                     episodes: [SDCachedEpisode(id: 500, sort: 5, playable: true)],
                                     dbURL: dbURL)
        let episode = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "2", dbURL: dbURL)?
            .episodes.first)
        XCTAssertTrue(episode.downloaded)
        XCTAssertEqual(episode.folder, "剧二/第05集")
        XCTAssertEqual(episode.sort, 5)
    }

    /// 磁盘索引只有集号：按 sort 对账要能正确映射到服务端集 id。
    func testReconcileDownloadedBySort() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "3", name: "剧三",
                              updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 31, sort: 1, playable: true),
                                         SDCachedEpisode(id: 32, sort: 2, playable: true)],
                              dbURL: dbURL)
        SDDramaCache.reconcileDownloaded(site: "https://smoke.test", dramaID: "3",
                                         foldersBySort: [2: "剧三/第02集"], dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "3", dbURL: dbURL))
        XCTAssertEqual(loaded.episodes.first(where: { $0.sort == 1 })?.downloaded, false)
        XCTAssertEqual(loaded.episodes.first(where: { $0.sort == 2 })?.folder, "剧三/第02集")
    }

    /// 追更行只列未完结的剧，并带上「最后一集是否已下载」。
    func testChasingRows() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "4", name: "连载剧",
                              updateStatus: "更新中", cover: "c", intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 41, sort: 1, playable: true),
                                         SDCachedEpisode(id: 42, sort: 2, playable: true)],
                              dbURL: dbURL)
        SDDramaCache.markDownloaded(site: "https://smoke.test", dramaID: "4",
                                    episodeID: 42, folder: "连载剧/第02集", dbURL: dbURL)
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "5", name: "已完结剧",
                              updateStatus: "已完结", cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 51, sort: 1, playable: true)], dbURL: dbURL)

        let rows = SDDramaCache.chasingRows(dbURL: dbURL)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.dramaID, "4")
        XCTAssertEqual(rows.first?.lastEpisodeDownloaded, true)
    }

    /// 页面元数据合并：本轮没抓到 tags 时保留旧值，绝不被空串覆盖。
    func testSavePageMetaKeepsTagsWhenMissing() throws {
        SDDramaCache.savePageMeta(site: "https://smoke.test", dramaID: "6",
                                  update: ["cover": "c1", "intro": "i1", "tags": "悬疑 都市"],
                                  dbURL: dbURL)
        SDDramaCache.savePageMeta(site: "https://smoke.test", dramaID: "6",
                                  update: ["cover": "c2"], dbURL: dbURL)
        let loaded = try XCTUnwrap(SDDramaCache.load(site: "https://smoke.test", dramaID: "6", dbURL: dbURL))
        XCTAssertEqual(loaded.cover, "c2")
        XCTAssertEqual(loaded.intro, "i1")
        XCTAssertEqual(loaded.tags, "悬疑 都市")

        SDDramaCache.savePageMeta(site: "https://smoke.test", dramaID: "6",
                                  update: ["tags": ""], dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.load(site: "https://smoke.test", dramaID: "6", dbURL: dbURL)?.tags,
                       "悬疑 都市")
    }

    func testSeriesIdentityBySite() throws {
        SDDramaCache.saveInfo(site: "https://smoke.test", dramaID: "8", name: "剧八",
                              updateStatus: nil, cover: nil, intro: nil, tags: nil, episodeCount: nil,
                              apiDetail: nil, pageMeta: nil,
                              episodes: [SDCachedEpisode(id: 81, sort: 1, playable: true)], dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.seriesIdentity(site: "https://smoke.test", dramaID: "8", dbURL: dbURL)?
            .episodeIDsBySort[1], 81)
        XCTAssertNil(SDDramaCache.seriesIdentity(site: "https://smoke.test", dramaID: "missing", dbURL: dbURL))
    }

    func testDownloadedDramaRoutesOnlyWhenAllEpisodesMap() throws {
        let site = "https://smoke.test"
        func seed(_ id: String, _ name: String) {
            SDDramaCache.saveInfo(site: site, dramaID: id, name: name, updateStatus: "连载中",
                                  cover: nil, intro: nil, tags: nil, episodeCount: 2,
                                  apiDetail: nil, pageMeta: nil,
                                  episodes: [SDCachedEpisode(id: 1, sort: 1, playable: true),
                                             SDCachedEpisode(id: 2, sort: 2, playable: true)], dbURL: dbURL)
        }
        seed("1", "合成剧")
        seed("2", "合成剧第二季")
        XCTAssertEqual(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [1,2], dbURL: dbURL)?.dramaID, "1")
        XCTAssertEqual(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [2], macSeason: 2, dbURL: dbURL)?.dramaID, "2")
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [3], dbURL: dbURL))
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [1,1], macSeason: 1, dbURL: dbURL))
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [1,nil], macSeason: 1, dbURL: dbURL))
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "无身份的本地文件", episodeSorts: [1], dbURL: dbURL))
        seed("3", "合成剧")
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [1], macSeason: 1, dbURL: dbURL))
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "合成剧", episodeSorts: [1], dbURL: dbURL))
    }

    func testCardMetadataReadsRawCountAndRelatedFallback() throws {
        let site = "https://smoke.test"
        SDDramaCache.saveInfo(site: site, dramaID: "11", name: "本剧", updateStatus: nil,
            cover: nil, intro: nil, tags: "悬疑 都市", episodeCount: 1,
            apiDetail: #"{"play_count":128000}"#, pageMeta: nil,
            episodes: [SDCachedEpisode(id: 1, sort: 1, playable: true)], dbURL: dbURL)
        // Subsequent payload missing these fields should not erase known metadata.
        SDDramaCache.saveInfo(site: site, dramaID: "11", name: "本剧", updateStatus: nil,
            cover: nil, intro: nil, tags: nil, episodeCount: 1, apiDetail: "{}", pageMeta: nil,
            episodes: [SDCachedEpisode(id: 1, sort: 1, playable: true)], dbURL: dbURL)
        SDDramaCache.saveDetail(site: site, dramaID: "11", rawJSON: "{}",
            fields: [:], episodes: [], related: [SDRecommendation(videoID: 12, title: "推荐", cover: nil,
                tags: "甜宠 古装", playCount: nil, playCountText: "8.6万", serializeStatusText: nil, contentAccessType: nil)],
            dbURL: dbURL)
        let values = SDDramaCache.cardMetadata(for: [(site,"11"),(site,"12"),(site,"13")], dbURL: dbURL)
        XCTAssertEqual(values["\(site)#11"]?.playCount, 128000)
        XCTAssertEqual(values["\(site)#11"]?.tags, "悬疑 / 都市")
        XCTAssertEqual(values["\(site)#12"]?.playCount, 86000)
        XCTAssertEqual(values["\(site)#12"]?.displayPlayCount, "8.6万")
        XCTAssertEqual(values["\(site)#12"]?.tags, "甜宠 / 古装")
        XCTAssertNil(values["\(site)#13"]?.playCount)
        XCTAssertEqual(values["\(site)#13"]?.displayPlayCount, "—")
    }

    func testV6MigrationAddsRecommendationTagsWithoutRewritingExistingData() throws {
        let site = "https://smoke.test"
        SDDramaCache.saveInfo(site: site, dramaID: "1", name: "测试剧", updateStatus: nil, cover: nil,
            intro: nil, tags: "校园 悬疑", episodeCount: 1, apiDetail: nil, pageMeta: nil,
            episodes: [SDCachedEpisode(id: 77, sort: 1, playable: true)], dbURL: dbURL)
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        XCTAssertEqual(sqlite3_exec(db, """
            INSERT INTO drama_favorites (site,drama_id,updated_at,dirty) VALUES ('https://smoke.test','1',123,0);
            DROP TABLE drama_recommendation_tags;
            PRAGMA user_version=6;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertTrue(SDDramaCache.saveRecommendationTags(site: site, videoID: 2,
            tags: "冒险 旅行", dbURL: dbURL))
        XCTAssertEqual(SDDramaCache.authoritativeRecommendationTags(site: site, videoIDs: [1,2], dbURL: dbURL),
                       [1: "校园 / 悬疑", 2: "冒险 / 旅行"])
        XCTAssertEqual(SDDramaCache.load(site: site, dramaID: "1", dbURL: dbURL)?.episodes.map(\.id), [77])
        XCTAssertNil(SDDramaCache.load(site: site, dramaID: "2", dbURL: dbURL))
        let migrated = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(migrated) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(migrated, "SELECT updated_at,dirty FROM drama_favorites WHERE drama_id='1'", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(stmt, 0), 123)
        XCTAssertEqual(sqlite3_column_int(stmt, 1), 0)
    }

    func testRecommendationTagsUseIndependentAuthoritativeCacheBeforeListTag() throws {
        let site = "https://smoke.test"
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: dbURL))
        defer { sqlite3_close(db) }
        // 直接造完整标签缓存，验证现有推荐渲染路径，而不是先写实现。
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS drama_recommendation_tags (
                site TEXT NOT NULL, drama_id TEXT NOT NULL, tags TEXT NOT NULL,
                checked_at REAL NOT NULL, PRIMARY KEY (site, drama_id)
            );
            INSERT INTO drama_recommendation_tags VALUES ('https://smoke.test','42','校园 悬疑 都市', 1);
            """, nil, nil, nil), SQLITE_OK)
        let card = SDRecommendation(videoID: 42, title: "样张", cover: "/tmp/cover.jpg",
            tags: "校园", playCount: 53000, playCountText: "5.3万",
            serializeStatusText: "新", contentAccessType: nil)
        SDDramaCache.saveRelated(site: site, dramaID: "1", items: [card], dbURL: dbURL)
        let result = SDDramaCache.enrichedRecommendations(site: site, items:
            SDDramaCache.relatedDramas(site: site, dramaID: "1", dbURL: dbURL), dbURL: dbURL)
        XCTAssertEqual(result.first?.tags, "校园 / 悬疑 / 都市")
        XCTAssertEqual(result.first?.videoID, card.videoID)
        XCTAssertEqual(result.first?.cover, card.cover)
        XCTAssertEqual(result.first?.playCount, card.playCount)
        XCTAssertNil(SDDramaCache.load(site: site, dramaID: "42", dbURL: dbURL),
                     "补查卡片不能创建空详情或剧集记录")
        SDDramaCache.saveInfo(site: site, dramaID: "42", name: "样张", updateStatus: nil,
            cover: nil, intro: nil, tags: "悬疑 旅行", episodeCount: 1, apiDetail: nil,
            pageMeta: nil, episodes: [SDCachedEpisode(id: 77, sort: 1, playable: true)], dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.enrichedRecommendations(site: site, items: [card], dbURL: dbURL)
            .first?.tags, "悬疑 / 旅行", "新鲜详情优先")
    }

    func testPosterBadgeSceneDataAndRecommendationEnrichment() {
        let site = "https://smoke.test"
        XCTAssertEqual(SDDramaCardMetadata.parseCount("6.6W播放"), 66_000)
        XCTAssertEqual(SDDramaCardMetadata(playCountText: "6.6W播放").displayPlayCount, "6.6万")
        XCTAssertEqual(SDDramaCardMetadata.parseCount("12.5w+播放"), 125_000)
        XCTAssertNil(SDDramaCardMetadata.parseCount("播放未知"))
        XCTAssertEqual(SDPosterBadge.downloaded(countText: "5 集", sizeText: "251.5 MB").secondary, "251.5 MB")
        XCTAssertEqual(SDPosterBadge.profile(progress: "第 7 集 / 20 集", status: "观看中")?.secondary, "共 20 集")
        XCTAssertEqual(SDPosterBadge.profile(progress: "20集", status: "已收藏", finished: true)?.secondary, "已下完")
        XCTAssertEqual(SDPosterBadge.recommendation(status: "连载中", access: "vip")?.secondary, "VIP")
        XCTAssertNil(SDPosterBadge.recommendation(status: nil, access: nil))
        SDDramaCache.saveInfo(site: site, dramaID: "12", name: "样张", updateStatus: nil,
            cover: nil, intro: nil, tags: "甜宠 都市", episodeCount: 1,
            apiDetail: #"{"play_count":128000}"#, pageMeta: nil, episodes: [], dbURL: dbURL)
        let inputs = [
            SDRecommendation(videoID: 12, title: "已知", cover: nil, tags: nil, playCount: nil,
                playCountText: "6.6W播放", serializeStatusText: "连载", contentAccessType: nil),
            SDRecommendation(videoID: 13, title: "缺失", cover: nil, tags: nil, playCount: nil,
                playCountText: nil, serializeStatusText: nil, contentAccessType: nil)]
        let items = SDDramaCache.enrichedRecommendations(site: site, items: inputs, dbURL: dbURL)
        XCTAssertEqual(items.map(\.videoID), [12, 13])
        XCTAssertEqual(items[0].tags, "甜宠 / 都市")
        XCTAssertEqual(items[0].playCount, 66000)
        XCTAssertEqual(items[0].playCountText, "6.6万")
        XCTAssertNil(items[1].playCount)
        XCTAssertNil(items[1].tags)
    }

    func testLegacyRecommendationCardMetadataDoesNotReplaceTitle() {
        let site = "https://smoke.test"
        let values: [(Int, String, String?, String, Int?, String?)] = [
            (101, "5.1W更新至第8集 样例甲", "新", "样例甲", 51_000, "新"),
            (102, "3.5W更新至第3集 样例乙", "新", "样例乙", 35_000, "新"),
            (103, "4.9W更新至第10集 样例丙", nil, "样例丙", 49_000, "更新至第10集"),
            (104, "完结5.8W播放 样例丁", nil, "样例丁", 58_000, "完结"),
            (105, "新世界", nil, "新世界", nil, nil),
            (106, "2027年的旅行", nil, "2027年的旅行", nil, nil),
            (107, "新2027年的旅行", nil, "新2027年的旅行", nil, nil),
            (108, "5W日记", nil, "5W日记", nil, nil),
            (109, "新\n8.2W\n更新至第12集\n多行样例", nil, "多行样例", 82_000, "新")
        ]
        let items = values.map { id, raw, badge, _, _, _ in
            SDRecommendation(videoID: id, title: raw, cover: "cover-\(id)", tags: "悬疑",
                             playCount: nil, playCountText: nil, serializeStatusText: badge, contentAccessType: nil)
        }
        SDDramaCache.saveRelated(site: site, dramaID: "1", items: items, dbURL: dbURL)
        XCTAssertEqual(SDDramaCache.relatedDramas(site: site, dramaID: "1", dbURL: dbURL).first?.title, "样例甲")
        // 模拟新版首次打开旧数据库：直接写回污染字段，验证读取层也能恢复，无需用户清缓存。
        if let db = SDDramaDatabase.open(dbURL: dbURL) {
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "UPDATE drama_related SET title=?, play_count=NULL, play_count_text=NULL, serialize_status_text=? WHERE related_video_id=?", -1, &stmt, nil), SQLITE_OK)
            for row in values {
                sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
                SDBind.text(stmt, 1, row.1); SDBind.text(stmt, 2, row.2); SDBind.int(stmt, 3, row.0)
                XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            }
            sqlite3_finalize(stmt)
        }
        let fallback = SDDramaCache.cardMetadata(for: [(site, "101")], dbURL: dbURL)
        XCTAssertEqual(fallback["\(site)#101"]?.playCount, 51_000)
        let rows = SDDramaCache.relatedDramas(site: site, dramaID: "1", dbURL: dbURL)
        let rendered = SDDramaCache.enrichedRecommendations(site: site, items: rows, dbURL: dbURL)
        XCTAssertEqual(rendered.map(\.title), values.map { Optional($0.3) })
        XCTAssertEqual(rendered.map(\.playCount), values.map { $0.4 })
        XCTAssertEqual(rendered.map(\.serializeStatusText), values.map { $0.5 })
        XCTAssertEqual(rendered.map(\.videoID), values.map { Optional($0.0) })
        XCTAssertEqual(rendered.map(\.cover), items.map(\.cover))
        XCTAssertEqual(rendered[0].playCountText, "5.1万")
        XCTAssertEqual(rendered[0].tags, "悬疑")
        XCTAssertNil(rendered[4].playCount)
    }

    func testPlayCountParsingAndUnknownLast() {
        XCTAssertEqual(SDDramaCardMetadata.parseCount("2.3亿"), 230_000_000)
        XCTAssertEqual(SDDramaCardMetadata.parseCount("1.2K+"), 1200)
        XCTAssertEqual(SDDramaCardMetadata.parseCount("12,345"), 12345)
        XCTAssertNil(SDDramaCardMetadata.parseCount("未知"))
        XCTAssertNil(SDDramaCardMetadata.parseCount("-5"))
        let counts: [Int?] = [nil, 120, 0, 120, nil, 300]
        XCTAssertEqual(SDDramaCardMetadata.ordered(Array(counts.indices), ascending: true) { counts[$0] }, [2,1,3,5,0,4])
        XCTAssertEqual(SDDramaCardMetadata.ordered(Array(counts.indices), ascending: false) { counts[$0] }, [5,1,3,2,0,4])
    }

    func testLibraryRoutesOldFlatAndEachSeasonUsingDiskScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-card-route-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = "https://smoke.test"
        for (name,id,dir) in [("旧版样张","11","旧版样张"),
                               ("分季样张","12","分季样张/S01"),
                               ("分季样张第二季","13","分季样张/S02")] {
            let folder = root.appendingPathComponent(dir)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1,2,3]).write(to: folder.appendingPathComponent("第01集.mp4"))
            SDDramaCache.saveInfo(site: site, dramaID: id, name: name, updateStatus: nil,
                cover: nil, intro: nil, tags: "都市", episodeCount: 2,
                apiDetail: #"{"play_count":12000}"#, pageMeta: nil,
                episodes: [SDCachedEpisode(id: 1, sort: 1, playable: true), SDCachedEpisode(id: 2, sort: 2, playable: true)], dbURL: dbURL)
        }
        let scanned = SDLibrary.scanAll(roots: [root])
        XCTAssertEqual(scanned.count, 3)
        var ids = Set<String>()
        for item in scanned {
            let target = try XCTUnwrap(SDDramaCache.downloadedDramaTarget(seriesName: try XCTUnwrap(item.seriesName),
                episodeSorts: [item.episodeSort], macSeason: item.seasonNumber, requireCompleteMapping: false, dbURL: dbURL))
            ids.insert(target.dramaID)
            let drama = try XCTUnwrap(SDDramaCache.load(site: target.site, dramaID: target.dramaID, dbURL: dbURL))
            let files = SDEpisodeIndex.downloadedFiles(seriesName: try XCTUnwrap(drama.name), roots: [root])
            XCTAssertEqual(files[1]?.resolvingSymlinksInPath(), item.url.resolvingSymlinksInPath())
        }
        XCTAssertEqual(ids, ["11","12","13"])
        // A real identity still routes even if a local-only or duplicate episode is present.
        XCTAssertEqual(SDDramaCache.downloadedDramaTarget(seriesName: "旧版样张", episodeSorts: [1,1,3,nil],
            requireCompleteMapping: false, dbURL: dbURL)?.dramaID, "11")
        XCTAssertNil(SDDramaCache.downloadedDramaTarget(seriesName: "未知", episodeSorts: [1], requireCompleteMapping: false, dbURL: dbURL))
    }
}
