import XCTest
@testable import PlayerCore

final class SeekPolicyTests: XCTestCase {
    func testClamp() {
        XCTAssertEqual(SeekPolicy.clamp(-0.3), 0)
        XCTAssertEqual(SeekPolicy.clamp(1.5), 1)
        XCTAssertEqual(SeekPolicy.clamp(0.42), 0.42)
    }

    func testFastForwardExclusion() {
        XCTAssertFalse(SeekPolicy.canBeginFastForward(seekGestureActive: true), "seek 已独占，2x 不插队")
        XCTAssertTrue(SeekPolicy.canBeginFastForward(seekGestureActive: false))
        XCTAssertFalse(SeekPolicy.allowsPreview(fastForwarding: true), "2x 期间不挂永不提交的预览")
        XCTAssertFalse(SeekPolicy.allowsCommit(fastForwarding: true, hasItem: true, durationValid: true))
        XCTAssertTrue(SeekPolicy.allowsCommit(fastForwarding: false, hasItem: true, durationValid: true))
        XCTAssertFalse(SeekPolicy.allowsCommit(fastForwarding: false, hasItem: false, durationValid: true))
    }

    func testPreviewTime() {
        XCTAssertEqual(SeekPolicy.previewTime(duration: 200, fraction: 0.25), 50)
        XCTAssertNil(SeekPolicy.previewTime(duration: 0, fraction: 0.5), "时长未就绪不显示气泡")
        XCTAssertNil(SeekPolicy.previewTime(duration: .nan, fraction: 0.5))
    }

    func testTapSuppression() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(SeekPolicy.tapSuppressionDeadline(now: now, suppression: 0.25),
                       now.addingTimeInterval(0.25))
    }
}
