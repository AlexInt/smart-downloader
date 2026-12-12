import Foundation

// MARK: - seek 锁与拖动预览判据（纯逻辑，无 AVFoundation / UI）
//
// 2026-11-16「松手才 seek」：seekPan .changed 只挂预览（fraction + 时间气泡），
// 真正 seek 在抬手时提交。长按 2x 与 seek 互斥（谁先起手独占触摸），
// 这条仲裁规则原来散在 VM 的几个 guard 里，抽到本类型后可单测。

public enum SeekPolicy {
    /// 进度比例钳到 0...1（拖动预览的 fraction 不做这一步会越界）
    public static func clamp(_ fraction: Double) -> Double {
        min(max(fraction, 0), 1)
    }

    /// 长按 2x 能否起手：若 seek 已独占本次触摸，则不允许插队
    public static func canBeginFastForward(seekGestureActive: Bool) -> Bool {
        !seekGestureActive
    }

    /// 拖动预览是否允许：长按 2x 独占期间不允许挂一个永远不会提交的预览目标
    public static func allowsPreview(fastForwarding: Bool) -> Bool {
        !fastForwarding
    }

    /// seek 是否允许提交：长按 2x 独占期间不得提交
    public static func allowsCommit(fastForwarding: Bool, hasItem: Bool, durationValid: Bool) -> Bool {
        !fastForwarding && hasItem && durationValid
    }

    /// 时间气泡文案：给定总时长与比例算目标时间（秒）；时长非法时返回 nil（不显示气泡）
    public static func previewTime(duration: Double, fraction: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        return duration * clamp(fraction)
    }

    /// 吞单击窗：横滑抬手后开 tapSuppression 秒的窗，吞掉 SwiftUI tap 的误触发
    public static func tapSuppressionDeadline(now: Date, suppression: TimeInterval) -> Date {
        now.addingTimeInterval(suppression)
    }
}
