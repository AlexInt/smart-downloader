import XCTest
@testable import PlayerCore

/// 手势判据单测（原 iOS 侧靠真机手势肉眼验，抽到 PlayerCore 后可纯逻辑覆盖）。
final class PlayerGesturePolicyTests: XCTestCase {
    func testScrubDeltaUsesScreenWidth() {
        // 一屏宽 ≈ 全片时长（相对 scrub，落点无关）
        XCTAssertEqual(PlayerGesturePolicy.scrubDelta(translationX: 100, screenWidth: 400), 0.25)
        XCTAssertEqual(PlayerGesturePolicy.scrubDelta(translationX: -80, screenWidth: 400), -0.2)
        XCTAssertEqual(PlayerGesturePolicy.scrubDelta(translationX: 100, screenWidth: 0), 0)
    }

    func testAxisLock() {
        XCTAssertTrue(PlayerGesturePolicy.shouldClaimSeek(dx: 10, dy: 2), "横向主导且过 6pt 认领")
        XCTAssertFalse(PlayerGesturePolicy.shouldClaimSeek(dx: 5, dy: 2), "未过轴锁距离")
        XCTAssertFalse(PlayerGesturePolicy.shouldClaimSeek(dx: 10, dy: 20), "竖向主导不认领")
    }

    func testEdgeGuard() {
        XCTAssertTrue(PlayerGesturePolicy.isInEdgeGuard(startX: 20))
        XCTAssertFalse(PlayerGesturePolicy.isInEdgeGuard(startX: 30))
        XCTAssertFalse(PlayerGesturePolicy.isInEdgeGuard(startX: 45))
    }

    func testPageTurnByDistanceOrVelocity() {
        // 位移超 28% 页高 → 按手指方向翻页
        XCTAssertEqual(PlayerGesturePolicy.pageTurnStep(dy: -60, velocityY: 0, pageHeight: 200), 1)
        XCTAssertEqual(PlayerGesturePolicy.pageTurnStep(dy: 60, velocityY: 0, pageHeight: 200), -1)
        // 位移不够但速度够
        XCTAssertEqual(PlayerGesturePolicy.pageTurnStep(dy: -10, velocityY: -700, pageHeight: 200), 1)
        XCTAssertEqual(PlayerGesturePolicy.pageTurnStep(dy: 10, velocityY: 700, pageHeight: 200), -1)
        // 都不够不翻
        XCTAssertEqual(PlayerGesturePolicy.pageTurnStep(dy: 10, velocityY: 100, pageHeight: 200), 0)
    }
}
