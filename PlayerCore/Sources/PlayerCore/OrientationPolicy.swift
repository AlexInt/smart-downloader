import Foundation

// MARK: - 姿态判稳（纯逻辑，无 CoreMotion / UIKit）
//
// 设备稳定转横 → 进全屏、稳定回竖 → 退出。App 锁竖屏后系统方向通知不可用，
// 改用重力向量算连续倾角 + 滞后阈值 + 稳定窗。这套判据原来埋在
// PlayerOrientationTrigger 的私有方法里，抽到本类型后可纯逻辑单测（架构评审 ⑩ 姿态）。

public enum OrientationPolicy {
    /// 进入全屏阈值（度）：相对竖屏持机
    public static let enterThreshold: Double = 55
    /// 退出阈值（度）：滞后带下沿，覆盖 45° 抖动区
    public static let exitThreshold: Double = 28
    /// 稳定窗：持续满足阈值达此时长才触发（快速甩动不误触发）
    public static let stableInterval: TimeInterval = 0.6
    /// 平放跳过：重力水平分量低于此值时倾角不可信
    public static let minUprightMagnitude: Double = 0.55

    /// 重力向量 → 连续倾角（度，0=竖屏持机，±90=两个横屏转向）
    public static func gravityAngle(x: Double, y: Double) -> Double {
        atan2(x, -y) * 180 / .pi
    }

    /// 设备是否接近平放（倾角不可信）
    public static func isFlat(x: Double, y: Double) -> Bool {
        let horizontal = (x * x + y * y).squareRoot()
        return horizontal <= minUprightMagnitude
    }

    /// 竖屏中的意图判定：仅横屏片源 + 就绪 + 稳定越进入阈值才进入
    public static func shouldEnter(angle: Double, videoIsLandscape: Bool, isReady: Bool) -> Bool {
        guard videoIsLandscape, isReady else { return false }
        return angle.isFinite && abs(angle) >= enterThreshold && abs(angle) <= 180 - enterThreshold
    }

    /// 全屏中的意图判定：
    /// - .enter：越进入阈值
    /// - .exit：回到退出阈值内（滞后带）
    /// - .none：滞后带内（不动作）
    public enum FullscreenIntent: Equatable {
        case enter, exit, none
    }

    public static func fullscreenIntent(angle: Double) -> FullscreenIntent {
        guard angle.isFinite, abs(angle) <= 180 else { return .none }
        let absAngle = abs(angle)
        if absAngle <= exitThreshold || absAngle >= 180 - exitThreshold { return .exit }
        if absAngle >= enterThreshold && absAngle <= 180 - enterThreshold { return .enter }
        return .none
    }

    /// 重力角 → 内容旋转角：+90°（顶朝右）→ -π/2；-90°（顶朝左）→ +π/2
    public static func rotationAngle(forGravityAngle angleDeg: Double) -> Double {
        angleDeg > 0 ? -.pi / 2 : .pi / 2
    }

    /// 稳定窗是否已满足
    public static func isStable(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) >= stableInterval
    }
}
