import Foundation

// MARK: - 触摸仲裁阈值（唯一定义处）
//
// 竖屏卡片 / 全屏控制层 / 分页容器 / 播放状态机共用同一套数字。以前 0.30s·44pt 在
// 卡片与全屏各写一遍（注释写着「两处勿再分叉」），6pt 轴锁、30pt 左缘、28%/600pt/s
// 翻页兜底也散在 Coordinator 里 —— 改手感只能靠 grep 找齐。**新增阈值一律先加到这里**。

public enum PlayerTouchTuning {
    /// 长按 2x：按满 0.30s 才起手（0.15s 会把「起手前顿一下」的横滑误判成 2x）
    public static let longPressDuration: TimeInterval = 0.30
    /// 长按允许的最大位移（识别前；起来后漂移不中断 2x）
    public static let longPressMaxDistance: CGFloat = 44
    /// 长按松手 / 横滑抬手后的吞单击窗（防止同一次抬手被认成单击 → 误暂停）
    public static let tapSuppression: TimeInterval = 0.25
    /// 横滑锁轴：|dx| > |dy| 且 |dx| 超过这个距离才认领
    public static let axisLockDistance: CGFloat = 6
    /// 左缘返回区：起手点 < 30pt 的触摸不进入 seek
    public static let edgeGuard: CGFloat = 30
    /// 翻页兜底：竖向位移 > 28% 页高，或速度 > 600 pt/s
    public static let pageTurnFraction: CGFloat = 0.28
    public static let pageTurnVelocity: CGFloat = 600
}
