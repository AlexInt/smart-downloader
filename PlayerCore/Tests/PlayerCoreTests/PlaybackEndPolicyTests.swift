import XCTest
@testable import PlayerCore

final class PlaybackEndPolicyTests: XCTestCase {
    func testAtEndDetection() {
        XCTAssertTrue(PlaybackEndPolicy.isAtEnd(current: 100, duration: 100), "末帧")
        XCTAssertTrue(PlaybackEndPolicy.isAtEnd(current: 99.9, duration: 100), "距尾 0.1s 算片尾")
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 99.5, duration: 100), "距尾 0.5s 还是正片")
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 10, duration: 100))
    }

    func testInvalidDurationNeverAtEnd() {
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 10, duration: 0))
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 10, duration: -1))
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 10, duration: .nan))
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: .nan, duration: 100))
        XCTAssertFalse(PlaybackEndPolicy.isAtEnd(current: 10, duration: .infinity))
    }

    func testSeekBackToContent() {
        XCTAssertTrue(PlaybackEndPolicy.isBackInContent(seekTime: 90, duration: 100),
                      "拖离片尾 → 点按恢复正常播放")
        XCTAssertFalse(PlaybackEndPolicy.isBackInContent(seekTime: 99.95, duration: 100))
    }
}
