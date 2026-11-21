import SwiftUI

// MARK: - 通用锚定 popup 菜单（2026-11-21）
//
// 播放器「更多」与下载页「排序」共用同一个 SwiftUI 组件；横屏 UIKit 侧复用
// `AnchoredMenuMetrics` 的几何。命名不带 Player 前缀，避免跨域依赖播放器文件。
// 视觉主题：
//   - .playerInk：播放器墨本（深底/白字/大行高）
//   - .paper：纸本页（纸底/墨字/小行高，选中项打朱砂勾）

enum AnchoredMenuMetrics {
    static let playerWidth: CGFloat = 188
    static let paperWidth: CGFloat = 184
    static let playerRowHeight: CGFloat = 46
    static let paperRowHeight: CGFloat = 40
    static let playerCornerRadius: CGFloat = 14
    static let paperCornerRadius: CGFloat = 8
    static let horizontalPadding: CGFloat = 14
    static let iconSize: CGFloat = 18
    static let iconTextGap: CGFloat = 12
    static let cardPadding: CGFloat = 6
    static let anchorGap: CGFloat = 8
    /// 气泡箭头（指向触发 popup 的控件）：宽 × 高。高度要计入 popup 总高，
    /// 调用方用 `height(rows:...) + AnchoredMenuMetrics.arrowHeight` 给 frame。
    static let arrowWidth: CGFloat = 14
    static let arrowHeight: CGFloat = 7

    static func height(rows: Int, rowHeight: CGFloat, cardPadding: CGFloat) -> CGFloat {
        let separators = CGFloat(max(0, rows - 1))
        return CGFloat(rows) * rowHeight + separators + cardPadding * 2
    }
}

struct AnchoredMenuItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var isSelected: Bool = false
    let action: () -> Void
}

/// 气泡箭头：指向触发 popup 的控件（2026-11-21 用户要求「popup 要有箭头指向点它的视图」）。
/// `tipX` = 尖点在菜单宽度内的 x（从菜单左缘量，含箭头前无内容的区域）。
struct AnchoredMenuArrow {
    let tipX: CGFloat
}

/// 气泡外形：圆角矩形 + 顶部一枚指向触发控件的小箭头。
/// 箭头贴近圆角时把尖点夹进直边范围，形状不会在弧线上打出折角。
struct AnchoredMenuBubbleShape: Shape {
    let cornerRadius: CGFloat
    let arrowTipX: CGFloat?
    let arrowWidth: CGFloat
    let arrowHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 1, rect.height > 1 else { return path }
        let arrow = arrowTipX == nil ? 0 : min(arrowHeight, rect.height / 2)
        let top = rect.minY + arrow
        let left = rect.minX
        let right = rect.maxX
        let bottom = rect.maxY
        let r = min(cornerRadius, min(rect.width, bottom - top) / 2)

        path.move(to: CGPoint(x: left + r, y: top))
        if let tip = arrowTipX, arrow > 0 {
            let half = arrowWidth / 2
            // 尖点夹在两条直边之间（圆弧起点内收），否则尖角会落在圆角弧上
            let cx = min(max(left + tip, left + r + half), right - r - half)
            path.addLine(to: CGPoint(x: cx - half, y: top))
            path.addLine(to: CGPoint(x: cx, y: rect.minY + 0.5))
            path.addLine(to: CGPoint(x: cx + half, y: top))
        }
        path.addLine(to: CGPoint(x: right - r, y: top))
        path.addQuadCurve(to: CGPoint(x: right, y: top + r),
                          control: CGPoint(x: right, y: top))
        path.addLine(to: CGPoint(x: right, y: bottom - r))
        path.addQuadCurve(to: CGPoint(x: right - r, y: bottom),
                          control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: left + r, y: bottom))
        path.addQuadCurve(to: CGPoint(x: left, y: bottom - r),
                          control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: left, y: top + r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: top),
                          control: CGPoint(x: left, y: top))
        path.closeSubpath()
        return path
    }
}

struct AnchoredMenuTheme {
    let width: CGFloat
    let rowHeight: CGFloat
    let cornerRadius: CGFloat
    let horizontalPadding: CGFloat
    let iconSize: CGFloat
    let iconTextGap: CGFloat
    let cardPadding: CGFloat

    let background: Color
    let border: Color
    let borderWidth: CGFloat
    let pressed: Color
    let text: Color
    let icon: Color
    let separator: Color
    let selected: Color
    let selectedBackground: Color
    let textFont: Font
    let iconWeight: Font.Weight
    /// 选中勾是否用纸本 1pt 线稿（`PaperCheckShape`）；墨本轨继续用 SF 勾
    let paperCheck: Bool
    let shadow: Color
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    static let playerInk = AnchoredMenuTheme(
        width: AnchoredMenuMetrics.playerWidth,
        rowHeight: AnchoredMenuMetrics.playerRowHeight,
        cornerRadius: AnchoredMenuMetrics.playerCornerRadius,
        horizontalPadding: AnchoredMenuMetrics.horizontalPadding,
        iconSize: AnchoredMenuMetrics.iconSize,
        iconTextGap: AnchoredMenuMetrics.iconTextGap,
        cardPadding: AnchoredMenuMetrics.cardPadding,
        background: DWColor.ratePanel.opacity(0.97),
        border: Color.white.opacity(0.14),
        borderWidth: 1,
        pressed: Color.white.opacity(0.08),
        text: DWColor.overlayInk,
        icon: DWColor.overlayInkSub,
        separator: Color.white.opacity(0.08),
        selected: DWColor.overlayInk,
        selectedBackground: Color.clear,
        textFont: DWFont.cn(15),
        iconWeight: .regular,
        paperCheck: false,
        shadow: .black.opacity(0.35),
        shadowRadius: 18,
        shadowY: 8)

    static let paper = AnchoredMenuTheme(
        width: AnchoredMenuMetrics.paperWidth,
        rowHeight: AnchoredMenuMetrics.paperRowHeight,
        cornerRadius: AnchoredMenuMetrics.paperCornerRadius,
        horizontalPadding: AnchoredMenuMetrics.horizontalPadding,
        iconSize: 14,
        iconTextGap: 10,
        cardPadding: AnchoredMenuMetrics.cardPadding,
        background: DWColor.paper,
        border: DWColor.paperRule,
        borderWidth: 0.5,
        pressed: DWColor.paperInk.opacity(0.05),
        text: DWColor.paperInk,
        icon: DWColor.paperIcon,
        separator: DWColor.paperHairline,
        selected: DWColor.paperCinnabar,
        selectedBackground: DWColor.paperChipSel,
        textFont: DWFont.cn(13),
        iconWeight: .light,
        paperCheck: true,
        // 纸本轨的阴影一律「轻、近」（海报卡 0.16/2/1），不要系统的漂浮大阴影
        shadow: DWColor.paperInk.opacity(0.10),
        shadowRadius: 3,
        shadowY: 1.5)
}

struct AnchoredMenu: View {
    let items: [AnchoredMenuItem]
    let theme: AnchoredMenuTheme
    /// 无箭头 = nil（不占高度）
    var arrow: AnchoredMenuArrow?
    /// 行图标覆盖（item.id → 自绘图标）：需要与页面按钮同源时由调用方注入，
    /// 组件本身不 import 任何域内图元（例：播放页清屏行用 `OverlayCleanScreenGlyph`）
    var icons: [String: AnyView] = [:]
    let onSelect: (AnchoredMenuItem) -> Void

    init(items: [AnchoredMenuItem],
         theme: AnchoredMenuTheme,
         arrow: AnchoredMenuArrow? = nil,
         icons: [String: AnyView] = [:],
         onSelect: @escaping (AnchoredMenuItem) -> Void) {
        self.items = items
        self.theme = theme
        self.arrow = arrow
        self.icons = icons
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button {
                    onSelect(item)
                } label: {
                    HStack(spacing: theme.iconTextGap) {
                        if let custom = icons[item.id] {
                            custom
                                .frame(width: 20, height: 20)
                        } else {
                            Image(systemName: item.icon)
                                .font(.system(size: theme.iconSize, weight: theme.iconWeight))
                                .foregroundStyle(theme.icon)
                                .frame(width: 20)
                        }
                        Text(item.title)
                            .font(theme.textFont)
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if item.isSelected {
                            selectedMark
                        }
                    }
                    .padding(.horizontal, theme.horizontalPadding)
                    .frame(height: theme.rowHeight)
                    .background(item.isSelected ? theme.selectedBackground : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AnchoredMenuRowStyle(theme: theme))

                if index < items.count - 1 {
                    Rectangle()
                        .fill(theme.separator)
                        .frame(height: 1)
                        .padding(.leading, theme.horizontalPadding + 20 + theme.iconTextGap)
                }
            }
        }
        .padding(.vertical, theme.cardPadding)
        .frame(width: theme.width)
        // 箭头高度算在 popup 总高里：调用方给 frame 时用 height(rows:...) + arrowHeight
        .padding(.top, arrow == nil ? 0 : AnchoredMenuMetrics.arrowHeight)
        .background(bubble)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var selectedMark: some View {
        if theme.paperCheck {
            // 纸本轨：1pt 线稿勾（与 PaperGlyphs 同一套），不用 SF 的粗勾
            PaperCheckShape()
                .stroke(theme.selected,
                        style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 8)
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.selected)
        }
    }

    /// 纸片底 + 气泡箭头：填充与描边用同一枚 Path，箭头才会跟着描边
    private var bubble: some View {
        let shape = AnchoredMenuBubbleShape(cornerRadius: theme.cornerRadius,
                                            arrowTipX: arrow?.tipX,
                                            arrowWidth: AnchoredMenuMetrics.arrowWidth,
                                            arrowHeight: AnchoredMenuMetrics.arrowHeight)
        return ZStack {
            shape.fill(theme.background)
            shape.stroke(theme.border, lineWidth: theme.borderWidth)
        }
        .shadow(color: theme.shadow, radius: theme.shadowRadius, y: theme.shadowY)
    }
}

private struct AnchoredMenuRowStyle: ButtonStyle {
    let theme: AnchoredMenuTheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.pressed : Color.clear)
    }
}
