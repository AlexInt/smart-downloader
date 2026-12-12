import Foundation

// MARK: - 片尾判定（纯逻辑，无 AVFoundation）
//
// 片尾态（2026-11-14 用户拍板）：播完停在末帧，点按不得从头重播；
// 重看走横向 seek 拖离片尾，拖回正片区间后点按恢复正常播放语义。
// 阈值 0.2s 原来埋在 VM 的 if 里，抽到这里后可单测边界（含时长非法/零值兜底）。

public enum PlaybackEndPolicy {
    /// 末帧判定窗口（秒）：距片尾小于这个值时算「在片尾」
    public static let tailWindow: TimeInterval = 0.2

    /// 是否处于片尾停帧态。
    /// - Parameters:
    ///   - current: 当前播放时间（秒）
    ///   - duration: 总时长（秒）
    /// - Returns: true = 片尾（点按不得复活）；false = 正片。
    /// 时长非有限数或 ≤0 时返回 false（元数据未就绪，不误判片尾）。
    public static func isAtEnd(current: Double, duration: Double) -> Bool {
        guard duration.isFinite, duration > 0, current.isFinite else { return false }
        return current >= duration - tailWindow
    }

    /// 横向 seek 后是否已拖离片尾（拖回正片区间 → 点按恢复正常播放）。
    public static func isBackInContent(seekTime: Double, duration: Double) -> Bool {
        !isAtEnd(current: seekTime, duration: duration)
    }
}
