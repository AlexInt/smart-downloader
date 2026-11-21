import UIKit

// MARK: - 竖屏播放卡片的 UIKit 图标
//
// 画布几何与 `PlayerOverlayGlyphs.swift`（SwiftUI Canvas 版）逐点一致：竖屏卡片换成
// UIKit 后 SwiftUI 的 Canvas 用不了，但**坐标不能重估**——改图元时两处必须同步
//（与 `PlayerMoreMenu.swift` 的 `playerMoreMenuCleanIcon` 同一处理方式）。
//
// 绘制基类沿用全屏控制层的 `FullscreenGlyphView`（同一条 CGContext 管线、同一套
// tintColor 重绘约定），只是这里不画 44 方钮底。

// MARK: 播放三角（画布 19:57：27.7×26.36 实心白三角，容器 56×56）

/// 中部大按钮的三角：宽 27.7、高 26.3636，尖端朝右。
final class PortraitPlayGlyphView: FullscreenGlyphView {
    init() {
        super.init(drawsBackground: false) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let h = bounds.height > 0 ? bounds.height : 1
        let w = bounds.width
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: 0, y: 0))
        tri.addLine(to: CGPoint(x: w, y: h / 2))
        tri.addLine(to: CGPoint(x: 0, y: h))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(tintColor.cgColor)
        ctx.fillPath()
    }
}

// MARK: 展开箭头（画布 2:132：14×14 内 7.875×3.94 的 V 形 @(3.0625,4.8125)，描边 1.4）

final class PortraitChevronGlyphView: FullscreenGlyphView {
    /// true = 朝上（胶囊里是朝上的 V，暗示面板从下方升起）
    var pointsUp = true {
        didSet {
            guard pointsUp != oldValue else { return }
            setNeedsDisplay()
        }
    }

    init() {
        super.init(drawsBackground: false) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = bounds.width / 14
        ctx.setStrokeColor(tintColor.cgColor)
        ctx.setLineWidth(1.4 * s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let p = CGMutablePath()
        if pointsUp {
            p.move(to: CGPoint(x: 3.0625 * s, y: 8.75 * s))
            p.addLine(to: CGPoint(x: (3.0625 + 3.9375) * s, y: 4.8125 * s))
            p.addLine(to: CGPoint(x: (3.0625 + 7.875) * s, y: 8.75 * s))
        } else {
            p.move(to: CGPoint(x: 3.0625 * s, y: 4.8125 * s))
            p.addLine(to: CGPoint(x: (3.0625 + 3.9375) * s, y: 8.75 * s))
            p.addLine(to: CGPoint(x: (3.0625 + 7.875) * s, y: 4.8125 * s))
        }
        ctx.addPath(p)
        ctx.strokePath()
    }
}

// MARK: 清屏（画布 19:37 外框 + 两枚箭头：未清屏向内，清屏态向外）

/// 2026-11-21 用户要求：清屏按钮不要只靠变色表达状态。外框沿用原「画面适配」方框。
final class PortraitCleanScreenGlyphView: FullscreenGlyphView {
    var isCleanScreen = false {
        didSet {
            guard isCleanScreen != oldValue else { return }
            setNeedsDisplay()
        }
    }

    init() {
        super.init(drawsBackground: false) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = bounds.width / 24
        ctx.setStrokeColor(tintColor.cgColor)
        ctx.setLineWidth(1.5 * s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // 外框 18.8 r4.6 @(2.6,2.6)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 2.6 * s, y: 2.6 * s,
                                                     width: 18.8 * s, height: 18.8 * s),
                                 cornerRadius: 4.6 * s).cgPath)
        ctx.strokePath()

        let p = CGMutablePath()
        if isCleanScreen {
            // 向外：两枚箭头分别指向左上 / 右下
            p.move(to: CGPoint(x: 11 * s, y: 11 * s))
            p.addLine(to: CGPoint(x: 7.5 * s, y: 7.5 * s))
            p.move(to: CGPoint(x: 7.5 * s, y: 7.5 * s))
            p.addLine(to: CGPoint(x: 9.7 * s, y: 7.5 * s))
            p.move(to: CGPoint(x: 7.5 * s, y: 7.5 * s))
            p.addLine(to: CGPoint(x: 7.5 * s, y: 9.7 * s))

            p.move(to: CGPoint(x: 13 * s, y: 13 * s))
            p.addLine(to: CGPoint(x: 16.5 * s, y: 16.5 * s))
            p.move(to: CGPoint(x: 16.5 * s, y: 16.5 * s))
            p.addLine(to: CGPoint(x: 14.3 * s, y: 16.5 * s))
            p.move(to: CGPoint(x: 16.5 * s, y: 16.5 * s))
            p.addLine(to: CGPoint(x: 16.5 * s, y: 14.3 * s))
        } else {
            // 向内：两枚箭头相对，指向中心
            p.move(to: CGPoint(x: 7.5 * s, y: 7.5 * s))
            p.addLine(to: CGPoint(x: 11 * s, y: 11 * s))
            p.move(to: CGPoint(x: 11 * s, y: 11 * s))
            p.addLine(to: CGPoint(x: 8.8 * s, y: 11 * s))
            p.move(to: CGPoint(x: 11 * s, y: 11 * s))
            p.addLine(to: CGPoint(x: 11 * s, y: 8.8 * s))

            p.move(to: CGPoint(x: 16.5 * s, y: 16.5 * s))
            p.addLine(to: CGPoint(x: 13 * s, y: 13 * s))
            p.move(to: CGPoint(x: 13 * s, y: 13 * s))
            p.addLine(to: CGPoint(x: 15.2 * s, y: 13 * s))
            p.move(to: CGPoint(x: 13 * s, y: 13 * s))
            p.addLine(to: CGPoint(x: 13 * s, y: 15.2 * s))
        }
        ctx.addPath(p)
        ctx.strokePath()
    }
}

// MARK: 音量 / 静音（画布 22:36：喇叭 10×18 @(14,13) 描边 2 + 声波，静音斜线）

/// 竖屏右下角版本：**无 44 方钮底**（全屏那份 `VolumeGlyphView` 带钮底，勿混用）。
final class PortraitVolumeGlyphView: FullscreenGlyphView {
    var muted = false {
        didSet {
            guard muted != oldValue else { return }
            setNeedsDisplay()
        }
    }

    init() {
        super.init(drawsBackground: false) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = bounds.width / 44
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        ctx.setStrokeColor(tintColor.cgColor)
        ctx.setLineWidth(2 * s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // 喇叭轮廓（画布 22:36：10×18 @(14,13)，描边 2）
        let horn = CGMutablePath()
        horn.move(to: P(14, 19))
        horn.addLine(to: P(18, 19))
        horn.addLine(to: P(24, 13))
        horn.addLine(to: P(24, 31))
        horn.addLine(to: P(18, 25))
        horn.addLine(to: P(14, 25))
        horn.closeSubpath()
        ctx.addPath(horn)
        ctx.strokePath()
        if muted {
            ctx.move(to: P(15, 15))
            ctx.addLine(to: P(31, 31))
            ctx.setLineWidth(2.2 * s)
            ctx.setLineCap(.round)
            ctx.strokePath()
        } else {
            // 声波：圆心 (24,22) r9 ±55°（与全屏同一段弧）
            ctx.addArc(center: P(24, 22), radius: 9 * s,
                       startAngle: -55 * .pi / 180, endAngle: 55 * .pi / 180, clockwise: false)
            ctx.setLineWidth(1.8 * s)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

// MARK: 星形收藏 / 心形点赞（18 基准，卡片用 26）

enum PortraitActionGlyphs {
    /// 五角星：画布 18×18 内 14×13.4 实心星 @(2,1.8)，内外半径比 0.382
    /// （与 `OverlayStarGlyph` 同一套点；全屏那份 `makeStarGlyph` 用 0.42，两者本就不同源）
    static func star() -> FullscreenGlyphView {
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 18
            let rect = CGRect(x: 2 * s, y: 1.8 * s, width: 14 * s, height: 13.4 * s)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerR = rect.width / 2
            let innerR = outerR * 0.382
            let star = CGMutablePath()
            for i in 0..<10 {
                let r = i.isMultiple(of: 2) ? outerR : innerR
                let angle = -Double.pi / 2 + Double(i) * .pi / 5
                let p = CGPoint(x: center.x + cos(angle) * r,
                                y: center.y + sin(angle) * r * (rect.height / rect.width))
                i == 0 ? star.move(to: p) : star.addLine(to: p)
            }
            star.closeSubpath()
            ctx.addPath(star)
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        }
    }

    /// 心形：画布 18×18 内 14×12 实心心 @(2,3.5)，两瓣圆弧 + 下端尖角
    static func heart() -> FullscreenGlyphView {
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 18
            let w = 14 * s, h = 12 * s
            let x = 2 * s, y = 3.5 * s
            let heart = CGMutablePath()
            heart.move(to: CGPoint(x: x + w / 2, y: y + h))
            heart.addCurve(to: CGPoint(x: x, y: y + h * 0.32),
                           control1: CGPoint(x: x + w * 0.22, y: y + h * 0.78),
                           control2: CGPoint(x: x, y: y + h * 0.58))
            heart.addCurve(to: CGPoint(x: x + w / 2, y: y + h * 0.22),
                           control1: CGPoint(x: x, y: y + h * 0.02),
                           control2: CGPoint(x: x + w * 0.34, y: y - h * 0.06))
            heart.addCurve(to: CGPoint(x: x + w, y: y + h * 0.32),
                           control1: CGPoint(x: x + w * 0.66, y: y - h * 0.06),
                           control2: CGPoint(x: x + w, y: y + h * 0.02))
            heart.addCurve(to: CGPoint(x: x + w / 2, y: y + h),
                           control1: CGPoint(x: x + w, y: y + h * 0.58),
                           control2: CGPoint(x: x + w * 0.78, y: y + h * 0.78))
            heart.closeSubpath()
            ctx.addPath(heart)
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        }
    }
}

// MARK: 全屏入口（斜向双箭头 ↖↘：指向外放大，画布 26 基准）

enum PortraitFullscreenGlyph {
    static func make() -> FullscreenGlyphView {
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 26
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(1.6 * s)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let path = CGMutablePath()
            // 左上箭头：斜线 + 角（尖 (6,6)，角线到 (6,11.5) / (11.5,6)）
            path.move(to: CGPoint(x: 11 * s, y: 11 * s))
            path.addLine(to: CGPoint(x: 6 * s, y: 6 * s))
            path.move(to: CGPoint(x: 6 * s, y: 11.5 * s))
            path.addLine(to: CGPoint(x: 6 * s, y: 6 * s))
            path.addLine(to: CGPoint(x: 11.5 * s, y: 6 * s))
            // 右下箭头：斜线 + 角（尖 (20,20)，角线到 (20,14.5) / (14.5,20)）
            path.move(to: CGPoint(x: 15 * s, y: 15 * s))
            path.addLine(to: CGPoint(x: 20 * s, y: 20 * s))
            path.move(to: CGPoint(x: 20 * s, y: 14.5 * s))
            path.addLine(to: CGPoint(x: 20 * s, y: 20 * s))
            path.addLine(to: CGPoint(x: 14.5 * s, y: 20 * s))
            ctx.addPath(path)
            ctx.strokePath()
        }
    }
}
