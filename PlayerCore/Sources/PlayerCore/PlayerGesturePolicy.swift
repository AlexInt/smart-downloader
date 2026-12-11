import CoreGraphics

/// 横向 scrub 的纯几何换算（不依赖 SwiftUI / UIKit，可单测）。
///
/// 2026-11-11 用户拍板「横向 seek 全屏化（方案 A）」后，命中带几何已整体删除：
/// 横向拖动全屏有效、相对映射（拖动位移 / 屏宽 = 进度增量，一屏宽 ≈ 全片时长），
/// 落点无关 —— 「带在哪、盲按落点、带几何与 designFrame 同步」这类问题连根消失。
/// 进度条 HUD 的视觉坐标仍按 DramaPlayerView 的 designFrame（20,744,350），
/// 但那只影响显示，不再有任何手势几何与它耦合。
public struct PlayerGesturePolicy {
    /// 拖动位移 → 进度增量。screenWidth 为分页 scrollView 宽度（点），为 0 时返回 0。
    public static func scrubDelta(translationX: CGFloat, screenWidth: CGFloat) -> Double {
        guard screenWidth > 0 else { return 0 }
        return Double(translationX / screenWidth)
    }

    // MARK: - 竖屏触摸的纯决策（轴锁 / 左缘 / 翻页兜底）
    //
    // 这些判据原来以字面量写在 PlayerPagingScrollView 的 UIKit 回调里，既无法单测、
    // 又和阈值定义分居两处。抽成纯函数后：调用方只喂位移，判定可被冒烟覆盖。

    /// 横滑认领：位移已越过轴锁距离且横向主导（咪咕 45° 判角）
    public static func shouldClaimSeek(dx: CGFloat, dy: CGFloat) -> Bool {
        abs(dx) > PlayerTouchTuning.axisLockDistance && abs(dx) > abs(dy)
    }

    /// 这次位移是否仍是横向（用于「本次触摸是否成为过横向拖动」的翻页兜底判断）
    public static func isHorizontal(dx: CGFloat, dy: CGFloat) -> Bool {
        abs(dx) > abs(dy) && abs(dx) > PlayerTouchTuning.axisLockDistance
    }

    /// 起手点是否落在左缘返回区（该次触摸不 seek）
    public static func isInEdgeGuard(startX: CGFloat) -> Bool {
        startX < PlayerTouchTuning.edgeGuard
    }

    /// 翻页兜底：返回 +1 = 下一页，-1 = 上一页，0 = 不动。
    /// 方向按手指位移符号（UIKit 手指上移 dy<0 → 下一页）；位移不够时看速度。
    public static func pageTurnStep(dy: CGFloat, velocityY: CGFloat, pageHeight: CGFloat) -> Int {
        guard pageHeight > 0 else { return 0 }
        guard abs(dy) > pageHeight * PlayerTouchTuning.pageTurnFraction
                || abs(velocityY) > PlayerTouchTuning.pageTurnVelocity else { return 0 }
        let forward = abs(dy) > 1 ? dy < 0 : velocityY < 0
        return forward ? 1 : -1
    }
}
