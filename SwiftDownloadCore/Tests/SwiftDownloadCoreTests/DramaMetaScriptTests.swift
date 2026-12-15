import XCTest
@testable import SwiftDownloadCore

final class DramaMetaScriptTests: XCTestCase {

    private func candidate(_ id: String, _ text: String) -> SDRecCoverCandidate {
        SDRecCoverCandidate(videoID: id, text: text, data: Data(id.utf8))
    }

    func testTitleKeyDropsPunctuationAndCase() {
        XCTAssertEqual(SDRecCoverBinder.titleKey("荒岛求生：离队赢家"), "荒岛求生离队赢家")
        XCTAssertEqual(SDRecCoverBinder.titleKey("ABC Def"), "abcdef")
        XCTAssertEqual(SDRecCoverBinder.titleKey(nil), "")
    }

    func testBindsByCardTextBeforeHrefID() {
        // 卡片 href 指向的 id 是错的（站点串图），但卡片文字是正确剧名 → 必须按文字绑
        let candidates = [
            candidate("999", "荒岛求生 离队赢家"),
            candidate("888", "另一部剧"),
        ]
        let result = SDRecCoverBinder.bind(candidates: candidates,
                                           related: [("888", "另一部剧"), ("999", "荒岛求生：离队赢家")])
        XCTAssertEqual(result.bindings.count, 2)
        XCTAssertEqual(result.byTitle, 2)
        XCTAssertEqual(result.unmatched, [])
        // 绑定到接口 id 上，而不是卡片自己的 href id
        XCTAssertEqual(result.bindings.first(where: { $0.id == "888" })?.data, Data("888".utf8))
        XCTAssertTrue(result.bindings.allSatisfy { $0.byTitle })
    }

    func testFallsBackToHrefIDAndDoesNotReuseCandidate() {
        let candidates = [candidate("7", "标题对不上")]
        let result = SDRecCoverBinder.bind(candidates: candidates,
                                           related: [("7", "完全不同的名字")])
        XCTAssertEqual(result.bindings.map(\.id), ["7"])
        XCTAssertEqual(result.byID, 1)
        XCTAssertEqual(result.unmatched, [])
    }

    func testNoRelatedListKeepsHrefIDs() {
        let result = SDRecCoverBinder.bind(candidates: [candidate("1", "x")], related: [])
        XCTAssertEqual(result.bindings.map(\.id), ["1"])
        XCTAssertEqual(result.byID, 1)
    }

    func testUnmatchedIsReported() {
        let result = SDRecCoverBinder.bind(candidates: [], related: [("5", "没有图")])
        XCTAssertEqual(result.unmatched, ["5"])
    }
}
