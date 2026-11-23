import SwiftUI

// MARK: - 播放器叠层图标（按画布几何重绘 · SwiftUI 版）
//
// 2026-11-21 竖屏卡片换 UIKit 后，这里只剩**竖屏顶栏/更多菜单**仍在用的三枚：
// 更多三点（OverlayMoreGlyph）、倍速表盘（OverlayRateGlyph）、清屏（OverlayCleanScreenGlyph）。
// 其余「画面适配 / 全屏入口 / 播放 / 暂停 / 锁 / 音量 / 亮度 / 下一集 / 箭头 / 星 / 心」
// 已由 `PortraitCardGlyphs.swift`（竖屏，UIKit）与 `PlayerFullscreenControlsView`
// （全屏，UIKit）各自直绘；旧 SwiftUI 版本已删除（2026-11-23），**不要顺手加回来**——
// 需要改这些图元时改 UIKit 那份。
//
// 坐标口径：每个图标在 viewport 内按画布节点本地坐标绘制，调用方只需给外层尺寸。

// MARK: 更多（画布 2:99 / 22:21 三个 2.8pt 圆点，竖向 gap 3）

/// 三个竖排圆点。viewport 20×20（竖屏）/ 16×20（横屏），点径 2.8。
struct OverlayMoreGlyph: View {
    var size: CGSize = CGSize(width: 20, height: 20)
    var color: Color = DWColor.overlayInk

    private let dot: CGFloat = 2.8

    var body: some View {
        // 画布竖屏：三点 y = 2.6 / 8.6 / 14.6（间距 6），x 居中（8.6 + 2.8/2 = 10 = 20/2）
        VStack(spacing: 6 - dot) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(color).frame(width: dot, height: dot)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: 倍速表盘（画布 2:95：12.4 描边圆 @1.8 + 2.4×5.4 指针 @(8,4.2)，描边 1.2）

/// 时钟表盘 + 指针 = 倍速。viewport 16×16。
struct OverlayRateGlyph: View {
    var size: CGFloat = 16
    var color: Color = DWColor.overlayInk

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = canvasSize.width / 16   // 画布 16 基准 → 实际尺寸的换算
            let stroke = 1.2 * s
            // 表盘：12.4 直径居中（1.8..14.2）
            let dial = CGRect(x: 1.8 * s, y: 1.8 * s, width: 12.4 * s, height: 12.4 * s)
            ctx.stroke(Path(ellipseIn: dial), with: .color(color), lineWidth: stroke)
            // 指针：竖线 2.4×5.4 @(8,4.2) —— 表盘中心向上偏
            var hand = Path()
            hand.move(to: CGPoint(x: (8 + 1.2) * s, y: 4.2 * s))
            hand.addLine(to: CGPoint(x: (8 + 1.2) * s, y: (4.2 + 5.4) * s))
            ctx.stroke(hand, with: .color(color),
                       style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: 画面适配 / 清屏（画布 19:37：18.8 r4.6 描边方 @2.6 + 两个 4.3×3.6 角标，描边 1.5）
// MARK: 清屏（外框 + 两枚相对箭头：未清屏向内，清屏态向外）
/// 2026-11-21 用户要求：清屏按钮不要只靠变色表达状态；未清屏时两枚箭头相对（向内），
/// 清屏中箭头朝外（还原界面）。外框沿用原「画面适配」方框，保持同一族图标。
struct OverlayCleanScreenGlyph: View {
    var size: CGFloat = 24
    var color: Color = .white
    var isCleanScreen: Bool = false

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = canvasSize.width / 24
            let stroke = 1.5 * s
            let box = CGRect(x: 2.6 * s, y: 2.6 * s, width: 18.8 * s, height: 18.8 * s)
            ctx.stroke(Path(roundedRect: box, cornerRadius: 4.6 * s),
                       with: .color(color), lineWidth: stroke)

            var p = Path()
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
            ctx.stroke(p, with: .color(color),
                       style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: 全屏进入（斜向双箭头 ↖↘：指向外放大；与「画面适配」四角框拉开形态距离防混淆）
// MARK: 播放三角（画布 19:57：27.7×26.4 实心白三角 @(13,14.82)，容器 56×56）
// MARK: 锁（画布 22:31：44×44 r11 底 #8C9190 a0.42；锁梁 10×8 @(17,11) 描边 2，锁体 14×13 r2.5 @(15,19)）
// MARK: 音量（画布 22:36：44×44 r11 底；喇叭 10×18 @(14,13) 描边 2 + 声波 7×14 @(28,15) 描边 1.8）
//
// **竖屏静音钮与全屏音量钮共用这一枚**（2026-11-15 用户要求「竖屏的静音与非静音 icon
// 改为与全屏的一致」）：全屏带 44 方钮底（`showsChip = true`），竖屏右下角没有钮底，
// 直接画在画面上（默认 false）。几何与全屏 `VolumeGlyphView` 逐点一致——喇叭
// 14…24 / 13…31 描边 2，声波圆心 (24,22) r9 ±55° 描边 1.8，静音斜线 (15,15)-(31,31) 描边 2.2。
// MARK: 亮度（画布 22:25：26×26，内圆 9.2 @8.4 描边 1.7 + 8 根射线 20.8 @2.6 描边 1.7）
// MARK: 下一集（画布 22:41：20×20，三角 8×12 @(4,4) 实心 + 竖线 2.2×13 r1 @(14,3.5)）
// MARK: 展开箭头（画布 2:132：14×14 内 7.875×3.94 的 V 形 @(3.06,4.81)，描边 1.4）
// MARK: 星形收藏（横屏 22:61：18×18 内 14×13.4 实心星 @(2,1.8)）
// MARK: 心形点赞（横屏 22:50：18×18 内 14×12 实心心 @(2,3.5)）