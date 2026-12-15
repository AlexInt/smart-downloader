import SwiftUI

// MARK: - 侧边栏图标（纸本线稿，1.2pt 描边，与 iOS PaperGlyphs 同风格）
//
// Mac 侧边栏（2026-12-11 用户拍板「像 magpie 一样增加侧边栏」）的四个入口图标。
// 原则：**代码内不画品牌记号**，但功能图标必须自绘线稿（mac_app 内零 SF Symbol 用法，
// 与 iOS 一致——见 AGENTS「图标坐标一份」）。

/// 浏览（放大镜，16×16）：圆 + 右下斜线。
struct PaperSidebarBrowseShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + k * x, y: rect.minY + k * y)
        }
        var path = Path()
        path.addEllipse(in: CGRect(x: p(2, 2).x, y: p(2, 2).y, width: 9 * k, height: 9 * k))
        path.move(to: p(10.4, 10.4))
        path.addLine(to: p(14, 14))
        return path
    }
}

/// 下载（下行箭头 + 底托，16×16）：竖杆 + 箭头 + 开口托盘。
struct PaperSidebarDownloadShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + k * x, y: rect.minY + k * y)
        }
        var path = Path()
        path.move(to: p(8, 2.6))
        path.addLine(to: p(8, 10))
        path.move(to: p(4.8, 6.8))
        path.addLine(to: p(8, 10))
        path.addLine(to: p(11.2, 6.8))
        // 托盘
        path.move(to: p(2.6, 11.4))
        path.addLine(to: p(2.6, 13.6))
        path.addLine(to: p(13.4, 13.6))
        path.addLine(to: p(13.4, 11.4))
        return path
    }
}

/// 我的（人形，16×16）：头圆 + 肩弧。
struct PaperSidebarProfileShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + k * x, y: rect.minY + k * y)
        }
        var path = Path()
        path.addEllipse(in: CGRect(x: p(5.6, 2.4).x, y: p(5.6, 2.4).y, width: 4.8 * k, height: 4.8 * k))
        path.move(to: p(2.8, 13.6))
        path.addQuadCurve(to: p(13.2, 13.6), control: p(8, 8.4))
        return path
    }
}

/// 设置（齿轮，16×16）——2026-12-12 用户要求「设置的 icon 改为齿轮」。
///
/// 旧版画的是「中心圆 + 八条放射短线」，读起来像太阳/加载图标而不是齿轮。
/// 现在按真正的齿轮剖面来画：8 枚梯形齿（齿顶圆 R / 齿根圆 r，各段用圆弧连），
/// 中间再套一个轴孔圆。全部是描边路径（调用点 `.stroke(lineWidth: 1.2)`），
/// 所以这里只给轮廓，不填色，和侧边栏其它纸本线稿图标同一套画法。
struct PaperSidebarSettingsShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let teeth = 8
        let step = 2 * Double.pi / Double(teeth)
        let tipRadius = 7.4 * k      // 齿顶
        let rootRadius = 5.7 * k     // 齿根
        let hubRadius = 2.1 * k      // 轴孔
        let tipHalf = 0.15 * step    // 齿顶张角的一半
        let rootHalf = 0.30 * step   // 齿根张角的一半（比齿顶宽 → 梯形齿）

        func point(_ angle: Double, _ radius: Double) -> CGPoint {
            CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }

        // 从正上方那枚齿的齿根起笔，顺时针一圈
        let start = -Double.pi / 2 - rootHalf
        var path = Path()
        path.move(to: point(start, rootRadius))
        for index in 0..<teeth {
            let base = -Double.pi / 2 + Double(index) * step
            // 齿左腰（齿根 → 齿顶）
            path.addLine(to: point(base - tipHalf, tipRadius))
            // 齿顶圆弧
            path.addArc(center: center, radius: tipRadius,
                        startAngle: .radians(base - tipHalf),
                        endAngle: .radians(base + tipHalf),
                        clockwise: false)
            // 齿右腰（齿顶 → 齿根）
            path.addLine(to: point(base + rootHalf, rootRadius))
            // 齿间圆弧（齿根弧，连到下一枚齿的起点）
            let nextBase = base + step
            path.addArc(center: center, radius: rootRadius,
                        startAngle: .radians(base + rootHalf),
                        endAngle: .radians(nextBase - rootHalf),
                        clockwise: false)
        }
        path.closeSubpath()
        // 轴孔：单独一条子路径，描边时自然成环
        path.addEllipse(in: CGRect(x: center.x - hubRadius, y: center.y - hubRadius,
                                   width: hubRadius * 2, height: hubRadius * 2))
        return path
    }
}

/// 收藏（心形，16×16）：纸本线稿——两段圆弧心形 + 下方尖角。
struct PaperHeartShape: Shape {
    /// filled = true 时填充实心（已收藏），false = 线稿描边
    var filled: Bool = false

    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + k * x, y: rect.minY + k * y)
        }
        var path = Path()
        // 左半心：两个圆弧
        path.move(to: p(8, 13.4))
        path.addCurve(to: p(1.9, 6.4), control1: p(5.4, 11.2), control2: p(1.9, 8.6))
        path.addArc(center: p(4.9, 5.2), radius: 2.6 * k,
                    startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addArc(center: p(11.1, 5.2), radius: 2.6 * k,
                    startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addCurve(to: p(8, 13.4), control1: p(14.1, 8.6), control2: p(10.6, 11.2))
        return path
    }
}

/// 侧边栏收起/展开（16×16）：左侧一条竖分隔线 + 右侧箭头。
/// pointsLeft = true 表示「收起」（箭头朝左，指向侧栏内侧）。
struct PaperSidebarToggleShape: Shape {
    var pointsLeft: Bool

    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + k * x, y: rect.minY + k * y)
        }
        var path = Path()
        // 竖分隔线
        path.move(to: p(3, 2))
        path.addLine(to: p(3, 14))
        // 箭头（chevron）
        if pointsLeft {
            path.move(to: p(12, 4))
            path.addLine(to: p(8, 8))
            path.addLine(to: p(12, 12))
        } else {
            path.move(to: p(8, 4))
            path.addLine(to: p(12, 8))
            path.addLine(to: p(8, 12))
        }
        return path
    }
}
