import XCTest
@testable import PlayerCore

/// 倍速记账单测（架构评审 ⑩）：暂停不盲设 rate、长按 2x 松手还原到档位而非 1.0、
/// 片尾停帧不被误当成「在播」而下发倍速。
final class PlaybackRatePolicyTests: XCTestCase {
    func testRateOptionsAndValidation() {
        XCTAssertEqual(PlaybackRatePolicy.rateOptions, [2.0, 1.5, 1.25, 1.0, 0.75])
        XCTAssertTrue(PlaybackRatePolicy.isValidRate(1.25))
        XCTAssertFalse(PlaybackRatePolicy.isValidRate(3.0), "3.0× 已移除")
    }

    func testApplyRatePausedDoesNotResume() {
        XCTAssertNil(PlaybackRatePolicy.applyRate(state: .paused, targetRate: 1.5),
                     "暂停中盲设 rate 会直接开播——必须不下发")
        XCTAssertEqual(PlaybackRatePolicy.applyRate(state: .playing, targetRate: 1.5), 1.5)
        XCTAssertEqual(PlaybackRatePolicy.applyRate(state: .buffering, targetRate: 1.5), 1.5,
                       "缓冲态也要下发，否则缓冲好后倍速不生效")
    }

    func testEndFastForwardRestoresBaseRate() {
        XCTAssertEqual(PlaybackRatePolicy.endFastForward(state: .playing, baseRate: 1.5), 1.5,
                       "选了 1.5× 长按 2x 松手应回 1.5 而非 1.0")
        XCTAssertEqual(PlaybackRatePolicy.endFastForward(state: .buffering, baseRate: 0.75), 0.75)
        XCTAssertNil(PlaybackRatePolicy.endFastForward(state: .paused, baseRate: 1.5),
                     "片尾停帧/主动暂停：保持 rate 不动")
    }

    func testLabel() {
        XCTAssertEqual(PlaybackRatePolicy.label(2.0), "2")
        XCTAssertEqual(PlaybackRatePolicy.label(1.5), "1.5")
        XCTAssertEqual(PlaybackRatePolicy.label(1.25), "1.25")
        XCTAssertEqual(PlaybackRatePolicy.label(0.75), "0.75")
    }

    func testNormalizedFallback() {
        XCTAssertEqual(PlaybackRatePolicy.normalized(0), 1.0)
        XCTAssertEqual(PlaybackRatePolicy.normalized(3.0), 1.0)
        XCTAssertEqual(PlaybackRatePolicy.normalized(1.25), 1.25)
    }
}
