import XCTest
@testable import PlayerCore

final class OrientationPolicyTests: XCTestCase {
    func testGravityAngle() {
        XCTAssertEqual(OrientationPolicy.gravityAngle(x: 0, y: -1), 0, accuracy: 0.001, "竖屏持机")
        XCTAssertEqual(OrientationPolicy.gravityAngle(x: 1, y: 0), 90, accuracy: 0.001, "顶朝右")
        XCTAssertEqual(OrientationPolicy.gravityAngle(x: -1, y: 0), -90, accuracy: 0.001, "顶朝左")
    }

    func testFlatSkipped() {
        XCTAssertTrue(OrientationPolicy.isFlat(x: 0, y: 0), "完全平放")
        XCTAssertTrue(OrientationPolicy.isFlat(x: 0.2, y: 0.2))
        XCTAssertFalse(OrientationPolicy.isFlat(x: 0, y: -1))
    }

    func testEnterRequiresLandscapeAndReady() {
        XCTAssertTrue(OrientationPolicy.shouldEnter(angle: 60, videoIsLandscape: true, isReady: true))
        XCTAssertFalse(OrientationPolicy.shouldEnter(angle: 60, videoIsLandscape: false, isReady: true))
        XCTAssertFalse(OrientationPolicy.shouldEnter(angle: 60, videoIsLandscape: true, isReady: false))
        XCTAssertFalse(OrientationPolicy.shouldEnter(angle: 40, videoIsLandscape: true, isReady: true))
    }

    func testHysteresisBand() {
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 90), .enter)
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: -90), .enter)
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 20), .exit, "滞后带下沿")
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 0), .exit)
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 40), .none, "45° 抖动区不动作")
    }

    func testUpsideDownPortraitDoesNotTriggerLandscape() {
        for angle in [150.0, -150, 180, -180, .infinity, -.infinity, .nan] {
            XCTAssertFalse(OrientationPolicy.shouldEnter(angle: angle, videoIsLandscape: true, isReady: true))
            XCTAssertNotEqual(OrientationPolicy.fullscreenIntent(angle: angle), .enter)
        }
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 180), .exit)
        XCTAssertEqual(OrientationPolicy.fullscreenIntent(angle: 130), .none)
    }

    func testRotationFollowsDeviceDirection() {
        XCTAssertEqual(OrientationPolicy.rotationAngle(forGravityAngle: 90), -.pi / 2)
        XCTAssertEqual(OrientationPolicy.rotationAngle(forGravityAngle: -90), .pi / 2)
    }

    func testStableWindow() {
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(OrientationPolicy.isStable(since: start, now: start.addingTimeInterval(0.3)))
        XCTAssertTrue(OrientationPolicy.isStable(since: start, now: start.addingTimeInterval(0.6)))
    }
}
