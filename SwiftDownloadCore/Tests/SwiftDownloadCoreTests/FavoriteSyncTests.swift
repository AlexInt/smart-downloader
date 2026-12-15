import Foundation
import SQLite3
import XCTest
@testable import SwiftDownloadCore

final class FavoriteSyncTests: XCTestCase {
    private let site = "https://fixture.test"
    private let now = Date(timeIntervalSince1970: 1_765_785_600)
    private var urls: [URL] = []

    override func tearDown() {
        for url in urls {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
        urls.removeAll()
    }

    func testLoginPushesCleanFavoritesAndAppliesWireResponse() throws {
        let rig = makeRig()
        let db = try XCTUnwrap(SDDramaDatabase.open(dbURL: rig.url))
        defer { sqlite3_close(db) }
        XCTAssertTrue(SDDramaFavorites.insertLegacyFavorite(site: site, dramaID: "1", at: now, db: db))
        XCTAssertEqual(sqlite3_exec(db, "UPDATE drama_favorites SET dirty = 0;", nil, nil, nil), SQLITE_OK)
        SDDramaCache.upsertStub(site: site, dramaID: "1", name: "旧收藏", episodeCount: 19, dbURL: rig.url)

        let account = session()
        try login(rig, account: account)
        let push = try rig.transport.next()
        assertRequest(push.request, path: "/api/favorites/sync", bearer: account.accessToken)
        let changes = try push.changes()
        XCTAssertEqual(changes.count, 1)
        let change = try XCTUnwrap(changes.first)
        XCTAssertEqual(Set(change.keys), ["site", "dramaID", "favorite", "updatedAt", "favoritedAt", "name", "episodeCount"])
        XCTAssertEqual(change["site"] as? String, site)
        XCTAssertEqual(change["dramaID"] as? String, "1")
        XCTAssertEqual(change["favorite"] as? Bool, true)
        XCTAssertEqual(change["updatedAt"] as? Int, 1_765_785_600_000)
        XCTAssertEqual(change["favoritedAt"] as? Int, 1_765_785_600_000)
        XCTAssertEqual(change["name"] as? String, "旧收藏")
        XCTAssertEqual(change["episodeCount"] as? Int, 19)
        try push.respond(["items": [change,
            ["site": site, "dramaID": "2", "favorite": true, "updatedAt": 1_765_785_600_999,
             "favoritedAt": 1_765_785_600_999, "name": "异端收藏", "episodeCount": 30],
            ["site": site, "dramaID": "3", "favorite": false, "updatedAt": 1_765_785_601_001]]])
        try rig.waitForState { $0.message == "收藏已同步" }
        XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: rig.url), [])
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: rig.url).map(\.dramaID), ["2", "1"])
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: rig.url).first?.createdAt, "2025-12-15T08:00:00.999Z")
        XCTAssertEqual(SDDramaCache.load(site: site, dramaID: "2", dbURL: rig.url)?.episodeCount, 30)
    }

    func testSignupStartsSyncAndStoresSession() throws {
        let rig = makeRig()
        let account = session()
        try authRequest(rig, action: .signUp, path: "/api/auth/signup").respond(sessionJSON(account))
        let push = try rig.transport.next()
        assertRequest(push.request, path: "/api/favorites/sync", bearer: account.accessToken)
        try push.respond(["items": []])
        try rig.waitForState { $0.isSignedIn && $0.message == "收藏已同步" }
        XCTAssertTrue(rig.store.value?.refreshToken == account.refreshToken)
    }

    func testAuthenticationErrorsKeepFormAvailableWithoutStartingSync() throws {
        let rig = makeRig()
        let cases: [(SDFavoriteSyncService.AccountAction, String, Int, String, String)] = [
            (.signUp, "/api/auth/signup", 403, "email_confirmation_required", "请先确认邮箱，再回来登录"),
            (.signIn, "/api/auth/signin", 403, "email_confirmation_required", "请先确认邮箱，再回来登录"),
            (.signUp, "/api/auth/signup", 409, "email_taken", "此邮箱已注册，请直接登录"),
            (.signIn, "/api/auth/signin", 401, "sign_in_failed", "邮箱或密码不正确"),
            (.signIn, "/api/auth/signin", 400, "bad_request", "请输入有效的邮箱地址和长度为 6 至 72 的密码"),
            (.signUp, "/api/auth/signup", 400, "signup_failed", "注册失败，请检查邮箱和密码后重试"),
            (.signIn, "/api/auth/signin", 503, "upstream_error", "登录失败（HTTP 503），请重试")
        ]
        for (action, path, status, code, message) in cases {
            let request = try authRequest(rig, action: action, path: path)
            try request.respond(["error": code], status: status)
            try rig.waitForState { $0.phase == .signedOut && $0.message == message }
            XCTAssertTrue(rig.store.value == nil)
        }
        XCTAssertTrue(rig.transport.waitUntilRequest(timeout: 0.1) == nil)
    }

    func testAuthenticationDisplaysBackendDetail() throws {
        let rig = makeRig()
        let detail = "请先确认邮箱地址"
        let request = try authRequest(rig, action: .signUp, path: "/api/auth/signup")
        try request.respond(["error": "email_confirmation_required", "detail": detail], status: 403)
        try rig.waitForState { $0.phase == .signedOut && $0.message == detail }
        XCTAssertTrue(rig.store.value == nil)
    }

    func testCredentialValidationMatchesBackendUTF16Limits() throws {
        let rig = makeRig()
        let glyph = "🙂"
        let shortest = String(repeating: glyph, count: 3)
        let longest = String(repeating: glyph, count: 36)
        let email = String(repeating: glyph, count: 159) + "@b"
        XCTAssertTrue(SDFavoriteHTTP.Credentials(email: "\u{FEFF}\(email)\n", password: shortest)?.email == email)
        XCTAssertTrue(SDFavoriteHTTP.Credentials(email: email, password: longest)?.password == longest)

        for (invalidEmail, invalidPassword) in [(email + "b", shortest), ("a@@b", shortest),
                                                ("@b", shortest), ("a@", shortest),
                                                (email, String(shortest.dropLast())), (email, longest + " ")] {
            rig.service.authenticate(.signUp, email: invalidEmail, password: invalidPassword)
            try rig.waitForState { $0.phase == .signedOut && $0.message == "请输入有效的邮箱地址和长度为 6 至 72 的密码" }
        }
        XCTAssertTrue(rig.transport.waitUntilRequest(timeout: 0.1) == nil)
    }

    func testSignOutCancelsAuthenticationAndDiscardsLateSession() throws {
        let rig = makeRig()
        let pending = try authRequest(rig, action: .signIn, path: "/api/auth/signin")
        try rig.waitForState { $0.phase == .authenticating }
        rig.service.signOut()
        try rig.waitForState { $0.phase == .signedOut }
        XCTAssertTrue(pending.cancelled)
        try pending.respond(sessionJSON(session()))
        // The next request observes the queue after the late response was processed.
        _ = try authRequest(rig, action: .signIn, path: "/api/auth/signin")
        XCTAssertTrue(rig.store.value == nil)
    }

    func testInFlightEditsSurviveAndMultipleTriggersBecomeOneRequest() throws {
        let rig = makeRig(saved: session(), debounceDelay: 1)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "1", dbURL: rig.url)
        rig.service.requestSync(.launch)
        let first = try rig.transport.next()
        let old = try XCTUnwrap(try first.changes().first)
        SDDramaFavorites.setFavorite(false, site: site, dramaID: "1", dbURL: rig.url)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "2", dbURL: rig.url)
        rig.service.requestSync(.manual)
        rig.service.requestSync(.foreground)
        XCTAssertNil(rig.transport.waitUntilRequest(timeout: 0.05))
        try first.respond(["items": [old]])
        let next = try rig.transport.next()
        try rig.waitForState { $0.message == "收藏已同步" }
        XCTAssertFalse(SDDramaFavorites.isFavorite(site: site, dramaID: "1", dbURL: rig.url))
        let changes = try next.changes()
        XCTAssertEqual(changes.count, 2)
        let tombstone = try XCTUnwrap(changes.first(where: { $0["dramaID"] as? String == "1" }))
        XCTAssertEqual(Set(tombstone.keys), ["site", "dramaID", "favorite", "updatedAt"])
        XCTAssertEqual(tombstone["favorite"] as? Bool, false)
        XCTAssertGreaterThan(tombstone["updatedAt"] as? Int ?? 0, old["updatedAt"] as? Int ?? 0)
        try next.respond(["items": changes])
        try rig.waitForState { $0.message == "收藏已同步" }
        XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: rig.url), [])
        XCTAssertNil(rig.transport.waitUntilRequest(timeout: 0.1))
    }

    func testMutationsDebounceWhileSignedIn() throws {
        let rig = makeRig(saved: session(), debounceDelay: 0.2)
        rig.service.requestSync(.launch)
        try rig.transport.next().respond(["items": []])
        try rig.waitForState { $0.message == "收藏已同步" }
        for id in ["1", "2", "3"] { SDDramaFavorites.setFavorite(true, site: site, dramaID: id, dbURL: rig.url) }
        XCTAssertNil(rig.transport.waitUntilRequest(timeout: 0.05))
        let push = try rig.transport.next()
        let changes = try push.changes()
        XCTAssertEqual(changes.count, 3)
        try push.respond(["items": changes])
        XCTAssertNil(rig.transport.waitUntilRequest(timeout: 0.3))
    }

    func testExpiredAccessTokenRefreshesBeforePushAndRetries401OnlyOnce() throws {
        let original = session(expiresIn: 10)
        let rig = makeRig(saved: original)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "1", dbURL: rig.url)
        rig.service.requestSync(.launch)
        let refresh = try rig.transport.next()
        let second = session(userID: original.userID)
        try respondRefresh(refresh, previous: original, next: second)
        let firstPush = try rig.transport.next()
        assertRequest(firstPush.request, path: "/api/favorites/sync", bearer: second.accessToken)
        try firstPush.respond(status: 401)
        let third = session(userID: original.userID)
        try respondRefresh(rig.transport.next(), previous: second, next: third)
        let retry = try rig.transport.next()
        assertRequest(retry.request, path: "/api/favorites/sync", bearer: third.accessToken)
        XCTAssertEqual(try retry.changes().first?["updatedAt"] as? Int, try firstPush.changes().first?["updatedAt"] as? Int)
        try retry.respond(status: 401)
        try rig.waitForState { $0.phase == .signedOut && $0.message != nil }
        XCTAssertNil(rig.store.value)
        XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: rig.url)?.count, 1)
        XCTAssertTrue(SDDramaFavorites.isFavorite(site: site, dramaID: "1", dbURL: rig.url))
        XCTAssertNil(rig.transport.waitUntilRequest(timeout: 0.1))
    }

    func testAccountSwitchAndSignOutDiscardPriorResponses() throws {
        let rig = makeRig(saved: session())
        rig.service.requestSync(.launch)
        let old = try rig.transport.next()
        try login(rig, account: session())
        let current = try rig.transport.next()
        XCTAssertTrue(old.cancelled)
        try old.respond(["items": [remote("old")]])
        try current.respond(["items": [remote("current")]])
        try rig.waitForState { $0.message == "收藏已同步" }
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: rig.url).map(\.dramaID), ["current"])
        rig.service.requestSync(.foreground)
        let last = try rig.transport.next()
        rig.service.signOut()
        try rig.waitForState { $0.phase == .signedOut }
        XCTAssertTrue(last.cancelled)
        try last.respond(["items": [remote("late")]])
        // The next wire event proves the previous, already queued callback has been processed.
        _ = try authRequest(rig, action: .signIn, path: "/api/auth/signin")
        XCTAssertEqual(SDDramaFavorites.favorites(dbURL: rig.url).map(\.dramaID), ["current"])
        XCTAssertNil(rig.store.value)
    }

    func testTwoOfflineClientsConvergeAndRetryTransientFailure() throws {
        let owner = session()
        let iOS = makeRig(saved: owner, debounceDelay: 60)
        let macOS = makeRig(saved: session(userID: owner.userID), debounceDelay: 60)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "A", dbURL: iOS.url)
        SDDramaCache.upsertStub(site: site, dramaID: "A", name: "甲剧", episodeCount: 12, dbURL: iOS.url)
        var server: [String: [String: Any]] = [:]
        try exchange(iOS, server: &server)
        try exchange(macOS, server: &server)
        XCTAssertEqual(SDDramaCache.load(site: site, dramaID: "A", dbURL: macOS.url)?.episodeCount, 12)
        SDDramaFavorites.setFavorite(true, site: site, dramaID: "B", dbURL: iOS.url)
        SDDramaFavorites.setFavorite(false, site: site, dramaID: "A", dbURL: macOS.url)
        macOS.service.requestSync(.manual)
        try macOS.transport.next().respond(status: 503)
        try macOS.waitForState { $0.message?.contains("503") == true }
        XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: macOS.url)?.count, 1)
        try exchange(iOS, server: &server)
        try exchange(macOS, server: &server)
        try exchange(iOS, server: &server)
        for rig in [iOS, macOS] {
            XCTAssertEqual(SDDramaFavorites.favorites(dbURL: rig.url).map(\.dramaID), ["B"])
            XCTAssertEqual(SDDramaFavorites.pendingChanges(dbURL: rig.url), [])
        }
    }

    private func exchange(_ rig: Rig, server: inout [String: [String: Any]]) throws {
        rig.service.requestSync(.manual)
        let request = try rig.transport.next()
        for change in try request.changes() {
            let id = try XCTUnwrap(change["dramaID"] as? String)
            let time = try XCTUnwrap(change["updatedAt"] as? Int)
            if time > (server[id]?["updatedAt"] as? Int ?? 0) { server[id] = change }
        }
        try request.respond(["items": Array(server.values)])
        try rig.waitForState { $0.message == "收藏已同步" }
    }

    private func remote(_ id: String) -> [String: Any] {
        ["site": site, "dramaID": id, "favorite": true, "updatedAt": 1_765_785_600_007]
    }

    private func login(_ rig: Rig, account: SDFavoriteSession) throws {
        try authRequest(rig, action: .signIn, path: "/api/auth/signin").respond(sessionJSON(account))
    }

    private func authRequest(_ rig: Rig, action: SDFavoriteSyncService.AccountAction, path: String) throws -> Pending {
        let email = "  account@fixture.test  "
        let password = " \(UUID().uuidString) "
        rig.service.authenticate(action, email: email, password: password)
        let request = try rig.transport.next()
        assertRequest(request.request, path: path)
        let body = try request.body()
        XCTAssertEqual(Set(body.keys), ["email", "password"])
        XCTAssertEqual(body["email"] as? String, "account@fixture.test")
        XCTAssertTrue(body["password"] as? String == password)
        return request
    }

    private func respondRefresh(_ request: Pending, previous: SDFavoriteSession, next: SDFavoriteSession) throws {
        assertRequest(request.request, path: "/api/auth/refresh")
        let body = try request.body()
        XCTAssertEqual(Set(body.keys), ["refreshToken"])
        XCTAssertTrue(body["refreshToken"] as? String == previous.refreshToken)
        try request.respond(sessionJSON(next))
    }

    private func assertRequest(_ request: URLRequest, path: String, bearer: String? = nil) {
        XCTAssertEqual(request.url?.path, path)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == bearer.map { "Bearer \($0)" })
    }

    private func session(userID: String = UUID().uuidString, expiresIn: Int = 3600) -> SDFavoriteSession {
        SDFavoriteSession(accessToken: UUID().uuidString, refreshToken: UUID().uuidString,
                          expiresAt: Int(now.timeIntervalSince1970) + expiresIn, userID: userID)
    }

    private func sessionJSON(_ session: SDFavoriteSession) -> [String: Any] {
        ["accessToken": session.accessToken, "refreshToken": session.refreshToken,
         "expiresAt": session.expiresAt, "userID": session.userID]
    }

    private func makeRig(saved: SDFavoriteSession? = nil, debounceDelay: TimeInterval = 0.15) -> Rig {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-sync-\(UUID()).sqlite3")
        urls.append(url)
        return Rig(url: url, now: now, saved: saved, debounceDelay: debounceDelay)
    }

    private final class Rig {
        let url: URL
        let store: MemoryStore
        let transport = Transport()
        let service: SDFavoriteSyncService
        private let states = States()

        init(url: URL, now: Date, saved: SDFavoriteSession?, debounceDelay: TimeInterval) {
            self.url = url
            store = MemoryStore(saved)
            let http = SDFavoriteHTTP(baseURL: URL(string: "https://fixture.test")!, transport: transport.send)
            let states = self.states
            service = SDFavoriteSyncService(dbURL: url, http: http, store: store, now: { now },
                                           debounceDelay: debounceDelay) { states.history.append($0) }
        }

        func waitForState(_ predicate: (SDFavoriteSyncService.State) -> Bool) throws {
            let deadline = Date().addingTimeInterval(4)
            while !states.history.contains(where: predicate), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            let index = try XCTUnwrap(states.history.firstIndex(where: predicate))
            states.history.removeFirst(index + 1)
        }
    }

    private final class States { var history: [SDFavoriteSyncService.State] = [] }

    private final class MemoryStore: SDFavoriteSessionStore {
        private let lock = NSLock()
        private var stored: SDFavoriteSession?
        init(_ session: SDFavoriteSession?) { stored = session }
        var value: SDFavoriteSession? { lock.lock(); defer { lock.unlock() }; return stored }
        func load() -> SDFavoriteSession? { value }
        func save(_ session: SDFavoriteSession) { lock.lock(); stored = session; lock.unlock() }
        func remove() { lock.lock(); stored = nil; lock.unlock() }
    }

    private final class Transport {
        private let lock = NSLock()
        private let ready = DispatchSemaphore(value: 0)
        private var requests: [Pending] = []

        func send(_ request: URLRequest, completion: @escaping (Data?, URLResponse?, Error?) -> Void) -> () -> Void {
            let pending = Pending(request: request, completion: completion)
            lock.lock()
            requests.append(pending)
            lock.unlock()
            ready.signal()
            return { pending.cancel() }
        }

        func next() throws -> Pending { try XCTUnwrap(waitUntilRequest(timeout: 4)) }

        func waitUntilRequest(timeout: TimeInterval) -> Pending? {
            let deadline = Date().addingTimeInterval(timeout)
            while ready.wait(timeout: .now()) != .success {
                guard Date() < deadline else { return nil }
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            lock.lock()
            defer { lock.unlock() }
            return requests.removeFirst()
        }
    }

    private final class Pending {
        let request: URLRequest
        private let lock = NSLock()
        private var didCancel = false
        private var completion: ((Data?, URLResponse?, Error?) -> Void)?

        init(request: URLRequest, completion: @escaping (Data?, URLResponse?, Error?) -> Void) {
            self.request = request
            self.completion = completion
        }

        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return didCancel }
        func cancel() { lock.lock(); didCancel = true; lock.unlock() }

        func body() throws -> [String: Any] {
            let data = try XCTUnwrap(request.httpBody)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        func changes() throws -> [[String: Any]] { try XCTUnwrap(body()["changes"] as? [[String: Any]]) }

        func respond(_ json: [String: Any] = [:], status: Int = 200) throws {
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                        httpVersion: nil, headerFields: nil))
            let data = try JSONSerialization.data(withJSONObject: json)
            let handler = completion
            completion = nil
            handler?(data, response, nil)
        }
    }
}
