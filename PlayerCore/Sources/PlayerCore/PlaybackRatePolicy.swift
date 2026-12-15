import Foundation

// MARK: - 播放倍速记账（纯逻辑，无 AVFoundation / UI 依赖）
//
// 背景（架构评审 ⑩「播放域可测接缝」）：AVPlayer.rate 只在真正播放时才等于倍速，
// 暂停/缓冲时为 0，所以「目标倍速」必须由这一层记账（VM 的 playbackRate 属性），
// applyRate() 再按当前播放意图下发。此前这套口径只活在一堆 if 里，无法单测。
//
// 本类型把口径抽成纯函数：给定播放状态 + 是否长按 2x + 常驻倍速档，回答
// 「AVPlayer.rate 应该设成多少、还是保持不动」。VM 调用它下发，测试覆盖全部分支。

public enum PlaybackRatePolicy {
    /// 倍速档位（用户拍板移除 3.0× 后五档），降序；UI 抽屉与 VM 共用这一份。
    public static let rateOptions: [Double] = [2.0, 1.5, 1.25, 1.0, 0.75]

    /// 长时间快进档（瞬态，松手还原到常驻倍速）
    public static let fastForwardRate: Double = 2.0

    /// 播放控制状态——只关心「是否在播」，与 AVPlayerTimeControlStatus 的具体枚举解耦。
    public enum PlaybackState: Equatable {
        case playing
        case buffering     // waitingToPlayAtSpecifiedRate
        case paused         // 用户主动暂停（含片尾 actionAtItemEnd）
    }

    /// 目标速率校验（档位外不生效）
    public static func isValidRate(_ rate: Double) -> Bool {
        rateOptions.contains(rate)
    }

    /// 长按 2x 开始时：无条件把目标速率拨到 2.0
    public static func beginFastForward() -> Double { fastForwardRate }

    /// 松手还原：暂停态保持不动（AVPlayer 不动仍停着），其它状态回到常驻倍速。
    /// - Returns: nil = 不下发（保持当前 rate），non-nil = 要设置的 rate
    public static func endFastForward(state: PlaybackState, baseRate: Double) -> Double? {
        if state == .paused { return nil }
        return normalized(baseRate)
    }

    /// 常驻倍速切换后的下发值：播放中/缓冲中立即生效，暂停中只记账不下发
    /// （AVPlayer.rate=0 时盲设 rate 会直接开播）。
    public static func applyRate(state: PlaybackState, targetRate: Double) -> Double? {
        if state == .paused { return nil }
        return normalized(targetRate)
    }

    /// 档位过滤 + 默认值兜底（0 或非法值回落到 1.0）
    public static func normalized(_ rate: Double) -> Double {
        rate > 0 && isValidRate(rate) ? rate : 1.0
    }

    /// 倍速数字文案：先按两位小数格式化再去末位 0（2.0→"2"、1.25→"1.25"、0.75→"0.75"）
    public static func label(_ rate: Double) -> String {
        // %.2f → "2.00" / "1.50" / "1.25"，剥到小数点后只剩一位或没有：
        // "2.00"→"2.0"→"2"，"1.50"→"1.5"，"1.25" 保留（末位非 0）。
        var text = String(format: "%.2f", rate)
        while text.hasSuffix("0") { text = String(text.dropLast()) }
        if text.hasSuffix(".") { text = String(text.dropLast()) }
        return text
    }
}
