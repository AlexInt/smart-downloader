import XCTest
@testable import SwiftDownloadCore

final class RecommendationTagLoaderTests: XCTestCase {
    func testCacheFirstCoalescesAndBoundsConcurrentRequests() throws {
        let db = FileManager.default.temporaryDirectory.appendingPathComponent("tag-loader-\(UUID()).sqlite3")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: db.path + suffix) } }
        let site = "https://fixture.test"
        SDDramaCache.saveInfo(site: site, dramaID: "1", name: "测试", updateStatus: nil, cover: nil,
            intro: nil, tags: "历史 悬疑", episodeCount: nil, apiDetail: nil, pageMeta: nil, episodes: [], dbURL: db)
        let lock = NSLock()
        var calls: [Int: Int] = [:]
        var active = 0, peak = 0
        let loader = SDRecommendationTagLoader(dbURL: db, fetch: { _, id in
            lock.lock(); calls[id, default: 0] += 1; active += 1; peak = max(peak, active); lock.unlock()
            Thread.sleep(forTimeInterval: 0.06)
            lock.lock(); active -= 1; lock.unlock()
            return id == 7 ? nil : id == 8 ? "" : "校园 冒险"
        })
        let first = expectation(description: "first list"); first.expectedFulfillmentCount = 8
        let second = expectation(description: "overlapping list"); second.expectedFulfillmentCount = 2
        let r1 = loader.load(site: site, videoIDs: [1,2,3,4,5,6,7,8,2]) { id, tags in
            if id == 1 { XCTAssertEqual(tags, "历史 / 悬疑") }
            if id == 7 { XCTAssertNil(tags) }
            if id == 8 { XCTAssertEqual(tags, "") }
            first.fulfill()
        }
        let r2 = loader.load(site: site, videoIDs: [2,3]) { _, tags in
            XCTAssertEqual(tags, "校园 / 冒险"); second.fulfill()
        }
        wait(for: [first, second], timeout: 5)
        withExtendedLifetime([r1,r2]) {}
        XCTAssertNil(calls[1])
        XCTAssertTrue((2...8).allSatisfy { calls[$0] == 1 }, "\(calls)")
        XCTAssertEqual(peak, 3)
        XCTAssertNil(SDDramaCache.load(site: site, dramaID: "2", dbURL: db))
        let reopened = SDRecommendationTagLoader(dbURL: db, fetch: { _, _ in XCTFail("持久缓存命中不应联网"); return nil })
        let third = expectation(description: "persistent tags including explicit empty")
        third.expectedFulfillmentCount = 2
        let r3 = reopened.load(site: site, videoIDs: [2,8]) { _, _ in third.fulfill() }
        wait(for: [third], timeout: 2)
        withExtendedLifetime(r3) {}
        let failure = expectation(description: "failed request cooldown")
        let r4 = loader.load(site: site, videoIDs: [7]) { _, tags in
            XCTAssertNil(tags); failure.fulfill()
        }
        wait(for: [failure], timeout: 2)
        withExtendedLifetime(r4) {}
        XCTAssertEqual(calls[7], 1)
        loader.waitUntilIdle()
        reopened.waitUntilIdle()
    }

    func testCancelledQueuedRequestsDoNotContinueFetching() throws {
        let db = FileManager.default.temporaryDirectory.appendingPathComponent("tag-cancel-\(UUID()).sqlite3")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: db.path + suffix) } }
        let site = "https://fixture.test"
        let started = expectation(description: "three workers"); started.expectedFulfillmentCount = 3
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var called: [Int] = []
        let loader = SDRecommendationTagLoader(dbURL: db, fetch: { _, id in
            lock.lock(); called.append(id); lock.unlock()
            if id != 10 { started.fulfill(); _ = gate.wait(timeout: .now() + 3) }
            return "冒险"
        })
        let old = loader.load(site: site, videoIDs: [1,2,3,4,5,6]) { _, _ in XCTFail("废弃页面不能接收回调") }
        wait(for: [started], timeout: 3)
        old.cancel()
        let fresh = expectation(description: "new page")
        let request = loader.load(site: site, videoIDs: [10]) { _, tags in
            XCTAssertEqual(tags, "冒险"); fresh.fulfill()
        }
        for _ in 0..<3 { gate.signal() }
        wait(for: [fresh], timeout: 4)
        withExtendedLifetime(request) {}
        loader.waitUntilIdle()
        lock.lock(); let result = called; lock.unlock()
        XCTAssertEqual(result.count, 4)
        XCTAssertTrue(result.contains(10))
        XCTAssertEqual(Set(result.filter { $0 != 10 }).count, 3)
    }
}
