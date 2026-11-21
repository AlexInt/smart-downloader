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
    static let paperCornerRadius: CGFloat = 12
    static let horizontalPadding: CGFloat = 14
    static let iconSize: CGFloat = 18
    static let iconTextGap: CGFloat = 12
    static let cardPadding: CGFloat = 6
    static let anchorGap: CGFloat = 8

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
        shadow: .black.opacity(0.35),
        shadowRadius: 18,
        shadowY: 8)

    static let paper = AnchoredMenuTheme(
        width: AnchoredMenuMetrics.paperWidth,
        rowHeight: AnchoredMenuMetrics.paperRowHeight,
        cornerRadius: AnchoredMenuMetrics.paperCornerRadius,
        horizontalPadding: AnchoredMenuMetrics.horizontalPadding,
        iconSize: 15,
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
        shadow: DWColor.paperInk.opacity(0.14),
        shadowRadius: 14,
        shadowY: 6)
}

struct AnchoredMenu: View {
    let items: [AnchoredMenuItem]
    let theme: AnchoredMenuTheme
    let onSelect: (AnchoredMenuItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button {
                    onSelect(item)
                } label: {
                    HStack(spacing: theme.iconTextGap) {
                        Image(systemName: item.icon)
                            .font(.system(size: theme.iconSize, weight: .regular))
                            .foregroundStyle(theme.icon)
                            .frame(width: 20)
                        Text(item.title)
                            .font(theme.textFont)
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if item.isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.selected)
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
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadius)
                .fill(theme.background))
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadius)
                .stroke(theme.border, lineWidth: theme.borderWidth))
        .shadow(color: theme.shadow, radius: theme.shadowRadius, y: theme.shadowY)
        .accessibilityElement(children: .contain)
    }
}

private struct AnchoredMenuRowStyle: ButtonStyle {
    let theme: AnchoredMenuTheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.pressed : Color.clear)
    }
}
