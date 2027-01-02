import XCTest
import SQLite3
@testable import SwiftDownloadCore

final class DramaAPITests: XCTestCase {
    private let key = "2acf7e91e9864673"
    private let iv = "1c29882d3ddfcfd6"

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "sd-api-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDramaURLParse() throws {
        let target = try XCTUnwrap(SDDramaTarget.parse("https://example.com/drama/video/3445/ep-3/"))
        XCTAssertEqual(target.site, "https://example.com")
        XCTAssertEqual(target.dramaID, "3445")
        XCTAssertEqual(target.episodeNumber, 3)
        XCTAssertNil(SDDramaTarget.parse("https://example.com/other/3445"))
    }

    func testSourceConstantAndEnvelopeDecrypt() throws {
        let source = """
        USERNAME = "dev"
        PASSWORD = "secret"
        AES_KEY = b"1234567890abcdef"
        AES_IV = b"fedcba0987654321"
        """
        XCTAssertEqual(SDDramaSession.sourceConstant("AES_KEY", in: source), "1234567890abcdef")
        XCTAssertEqual(SDDramaSession.sourceConstant("USERNAME", in: source), "dev")

        let payload = #"{"data":{"drama_name":"测试","episodeAll":[]}}"#
        let encrypted = try SDCrypto.aesEncryptPadded(Data(payload.utf8),
                                                     key: Data(key.utf8), iv: Data(iv.utf8))
        let decrypted = try SDDramaSession.decryptPayload(encrypted.base64EncodedString(),
                                                          keyString: key, ivString: iv)
        let inner = decrypted["data"] as? [String: Any]
        XCTAssertEqual(inner?["drama_name"] as? String, "测试")
    }

    func testFetchInfoCachesTokenAndFiltersAds() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        var loginCount = 0
        let session = SDDramaSession(
            target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { site, path, token, extra, constants in
            XCTAssertEqual(site, "https://smoke.test")
            XCTAssertEqual(constants.aesKey, self.key)
            if path == "api/account/login" {
                loginCount += 1
                XCTAssertEqual(extra["username"], "dev")
                return ["data": ["token": "token-42"]]
            }
            XCTAssertEqual(path, "api/playlet/play")
            XCTAssertEqual(token, "token-42")
            let data: [String: Any] = [
                "drama_name": "测试剧",
                "update_status": "更新中",
                "episodeAll": [
                    ["id": 1, "sort": 2, "is_adv": true, "access": ["can_play": 1]],
                    ["id": 2, "sort": 2, "access": ["can_play": 1]],
                    ["id": 3, "sort": 1, "access": ["can_play": 0]],
                ],
            ]
            return ["data": data]
        }

        let info = try session.fetchInfo()
        XCTAssertEqual(info.name, "测试剧")
        XCTAssertEqual(info.episodes.count, 2)
        XCTAssertEqual(info.episodes.first?.sort, 1)
        XCTAssertFalse(info.episodes.first?.playable ?? true)
        XCTAssertEqual(loginCount, 1)

        _ = try session.fetchInfo()
        XCTAssertEqual(loginCount, 1, "token 命中缓存后不得重复登录")
    }

    func testRecommendationTagsDoNotRequireEpisodeList() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        var plays = 0
        let session = SDDramaSession(target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { _, path, _, extra, _ in
            if path == "api/account/login" { return ["data": ["token": "fixture"]] }
            XCTAssertEqual(extra["playlet_id"], "42")
            plays += 1
            if plays == 1 { return ["data": ["tags": ["校园", "悬疑", "校园"]]] }
            if plays == 2 { return ["data": ["tags": "城市 旅行"]] }
            if plays == 3 { return ["data": ["tags": [String]()]] }
            return ["data": [:]]
        }
        XCTAssertEqual(try session.fetchRecommendationTags(), "校园 / 悬疑")
        XCTAssertEqual(try session.fetchRecommendationTags(), "城市 / 旅行")
        XCTAssertEqual(try session.fetchRecommendationTags(), "")
        XCTAssertNil(try session.fetchRecommendationTags())
    }

    func testFreshVideoURLRefetchesAndReportsMissing() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        var callCount = 0
        let session = SDDramaSession(
            target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { _, path, _, _, _ in
            if path == "api/account/login" { return ["data": ["token": "t"]] }
            callCount += 1
            let data: [String: Any] = ["episodeAll": [
                ["id": 7, "sort": 1, "video_url": "https://cdn.test/\(callCount).m3u8"],
            ]]
            return ["data": data]
        }
        XCTAssertEqual(try session.freshVideoURL(for: 7), "https://cdn.test/1.m3u8")
        XCTAssertEqual(try session.freshVideoURL(for: 7), "https://cdn.test/2.m3u8")
        XCTAssertThrowsError(try session.freshVideoURL(for: 99)) { error in
            XCTAssertEqual(error as? SDDramaAPIError, .episodeMissing)
        }
    }

    func testBadBodyCarriesEvidence() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        let session = SDDramaSession(
            target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { _, _, _, _, _ in
            throw SDDramaAPIError.badBody(status: 403, contentType: "text/html",
                                          bytes: 12, snippet: "<html>deny</html>")
        }
        XCTAssertThrowsError(try session.freshVideoURL(for: 1)) { error in
            guard let apiError = error as? SDDramaAPIError else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertTrue(apiError.diagnostic.contains("HTTP 状态：403"))
            XCTAssertTrue(apiError.diagnostic.contains("<html>deny</html>"))
        }
    }

    /// iOS 剧集页要自己合并落库：`persist: false` 不能写库，但元数据要原样返回。
    func testFetchInfoWithoutPersistReturnsMetadataAndSkipsDB() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-api-\(UUID().uuidString).sqlite3")
        SDDramaDatabase.ensureMigrated(dbURL: dbURL)
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbURL.path + suffix))
            }
        }
        let session = SDDramaSession(
            target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { _, path, _, _, _ in
            if path == "api/account/login" { return ["data": ["token": "t"]] }
            return ["data": [
                "drama_name": "测试剧",
                "update_status": "更新中",
                "cover_img": "https://pic.test/c.jpg",
                "description": "接口简介",
                "tags": ["悬疑", "都市"],
                "total_serial": 8,
                "episodeAll": [["id": 1, "sort": 1, "access": ["can_play": 1]]],
            ]]
        }

        let info = try session.fetchInfo(dbURL: dbURL, persist: false)
        XCTAssertEqual(info.name, "测试剧")
        XCTAssertEqual(info.cover, "https://pic.test/c.jpg")
        XCTAssertEqual(info.intro, "接口简介")
        XCTAssertEqual(info.tags, "悬疑 都市")
        XCTAssertEqual(info.episodeCount, 8)
        XCTAssertEqual(info.episodes.count, 1)
        XCTAssertNil(SDDramaCache.load(site: "https://smoke.test", dramaID: "42", dbURL: dbURL),
                     "persist=false 不得写库")
    }

    /// 站点改错误码后旧逻辑会一直用坏 token 重试；现在任何 apiError 都清缓存。
    func testTokenClearedOnAnyAPIError() throws {
        let source = "USERNAME = \"dev\"\nPASSWORD = \"secret\"\nAES_KEY = \"\(key)\"\nAES_IV = \"\(iv)\"\n"
        defaults.set("stale-token", forKey: "SDDramaAPI.token.https://smoke.test")
        let session = SDDramaSession(
            target: SDDramaTarget(site: "https://smoke.test", dramaID: "42", episodeNumber: 1),
            source: source, defaults: defaults) { _, path, _, _, _ in
            if path == "api/account/login" { return ["data": ["token": "fresh-token"]] }
            throw SDDramaAPIError.apiError("HTTP 0 errcode=-9 new code")
        }
        XCTAssertThrowsError(try session.fetchInfo(persist: false))
        XCTAssertNil(defaults.string(forKey: "SDDramaAPI.token.https://smoke.test"),
                     "apiError 后 token 必须清掉")
    }
}
