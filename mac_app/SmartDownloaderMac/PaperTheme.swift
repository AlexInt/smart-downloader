import SwiftUI
import AppKit

// MARK: - macOS 纸本主题（与 iOS Shared/DesignTokens.swift 的纸本 token 一一对应）
//
// iOS 的 DWColor.paper* 是同一套浅/深成对值；macOS 不能直接编译 iOS 的 UIKit 版
// DesignTokens.swift，所以这里只做**镜像**：新增/改色必须两边同步，View 里禁止裸 hex。

private func paperDynamic(_ light: String, _ dark: String) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(hex: isDark ? dark : light)
    })
}

private extension NSColor {
    convenience init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

enum PaperColor {
    static let paper = paperDynamic("#F2F0EA", "#14171A")
    static let paperInk = paperDynamic("#1C1E1F", "#EDEAE2")
    static let paperInkSub = paperDynamic("#8C9190", "#9BA0A1")
    static let paperIcon = paperDynamic("#5A5F60", "#B3B8B8")
    static let paperCinnabar = paperDynamic("#A05243", "#C46F5D")
    static let paperGold = paperDynamic("#B8892F", "#D3A64B")
    static let paperChipSel = paperDynamic("#E2DED5", "#2A2E30")
    static let paperChipIdle = paperDynamic("#EAE7DF", "#1E2224")
    static let paperHairline = paperDynamic("#E0DBD1", "#2A2E2F")
    static let paperDivider = paperDynamic("#DDD9D0", "#2C3031")
    static let paperRule = paperDynamic("#E4E0D6", "#262A2B")
    static let paperLineIdle = paperDynamic("#B9BCB9", "#4C5253")
    static let paperSwitchOff = paperDynamic("#C9CCC9", "#3B4142")
    static let paperKnob = paperDynamic("#F7F5F0", "#EDEAE2")
    static let paperField = paperDynamic("#E7E4DE", "#1F2325")
    static let paperFieldLine = paperDynamic("#C2BFB8", "#3A4041")
    static let paperCanvas = paperDynamic("#EDEAE2", "#1A1E20")
    static let paperTrack = paperDynamic("#C4C7C3", "#3A4041")
    static let paperTrackFill = paperDynamic("#35393B", "#E8E6DF")
    static let paperFaint = paperDynamic("#A2A6AD", "#6E7476")
}

enum PaperFont {
    static func cn(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

/// 手绘关闭叉（SVG path 自绘，不用系统符号）：两笔对角线，圆头笔触，纸本线稿风格
struct PaperCloseShape: Shape {
    func path(in rect: CGRect) -> Path {
        let inset = min(rect.width, rect.height) * 0.28
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + inset, y: rect.minY + inset))
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset))
        path.move(to: CGPoint(x: rect.maxX - inset, y: rect.minY + inset))
        path.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY - inset))
        return path
    }
}

/// 海报墙专用：保持原网格占位与按钮行为，悬停只放大视觉，不改变布局。
struct PosterHoverButtonStyle: ButtonStyle {
    var enabled = true

    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(content: configuration.label, enabled: enabled)
    }

    private struct HoverLabel<Content: View>: View {
        let content: Content
        let enabled: Bool
        @State private var hovered = false

        var body: some View {
            let active = enabled && hovered
            content
                .scaleEffect(active ? 1.02 : 1)
                .shadow(color: .black.opacity(active ? 0.14 : 0), radius: 4, y: 2)
                .animation(.easeOut(duration: 0.16), value: active)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}
