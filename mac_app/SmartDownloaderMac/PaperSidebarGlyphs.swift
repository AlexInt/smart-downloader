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

/// 设置（齿轮，16×16）：中心圆 + 八枚短齿（简化线稿）。
struct PaperSidebarSettingsShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - 2.4 * k, y: center.y - 2.4 * k,
                                   width: 4.8 * k, height: 4.8 * k))
        for index in 0..<8 {
            let angle = Double(index) * Double.pi / 4
            let inner = 4.0 * k
            let outer = 6.6 * k
            path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
            path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
        }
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
