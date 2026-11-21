import SwiftUI

// MARK: - 半屏 sheet 统一组件（2026-11-21）
//
// 用户要求：竖屏选集、倍速、剧集页「管理选集」用同一个半屏组件，标题/关闭按钮位置一致。
// 统一规则：
//   - 标题在左、关闭 X 在右（44pt 命中区，可见约 12.8pt）；
//   - 系统 .sheet + 下拉把手 + 20pt 圆角；
//   - 背景、标题色、关闭色由主题给出（纸本 / 选集墨本 / 倍速墨本）。
// 不要再各页手写 `.presentationDetents` 或自绘底部高度窗。

struct HalfSheetTheme {
    let background: Color
    let title: Color
    let close: Color

    /// 纸本页（剧集管理）
    static let paper = HalfSheetTheme(
        background: DWColor.paper,
        title: DWColor.paperInk,
        close: DWColor.paperIcon)

    /// 选集面板（墨本 #101214）
    static let episode = HalfSheetTheme(
        background: DWColor.episodePanel,
        title: DWColor.overlayInk,
        close: DWColor.overlayInk)

    /// 倍速面板（墨本 #1C1E1F）
    static let rate = HalfSheetTheme(
        background: DWColor.ratePanel,
        title: DWColor.overlayInk,
        close: DWColor.overlayInk)
}

/// 半屏内容容器：统一标题行 + 关闭按钮 + 主题背景。
struct HalfSheet<Content: View>: View {
    let title: String
    let theme: HalfSheetTheme
    let onClose: () -> Void
    private let content: () -> Content

    init(title: String,
         theme: HalfSheetTheme,
         onClose: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.theme = theme
        self.onClose = onClose
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(DWFont.serif(20, .medium))
                    .foregroundStyle(theme.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    PaperXShape()
                        .stroke(theme.close,
                                style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .frame(width: 32, height: 32)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, DWLayout.edge)
            .padding(.top, 18)
            .padding(.bottom, 10)

            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.background.ignoresSafeArea())
    }
}

extension View {
    /// 统一半屏呈现：系统 sheet + 下拉把手 + 20pt 圆角 + 主题背景。
    /// `selection` 仅给需要「默认定在某一档、关闭后复位」的面板（目前是剧集管理）。
    func halfSheet<Content: View>(
        isPresented: Binding<Bool>,
        detents: Set<PresentationDetent>,
        theme: HalfSheetTheme,
        selection: Binding<PresentationDetent>? = nil,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            if let selection {
                content()
                    .presentationDetents(detents, selection: selection)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(20)
                    .presentationBackground(theme.background)
            } else {
                content()
                    .presentationDetents(detents)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(20)
                    .presentationBackground(theme.background)
            }
        }
    }
}
