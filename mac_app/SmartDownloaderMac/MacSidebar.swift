import SwiftUI
import SwiftDownloadCore

// MARK: - Mac 侧边栏（2026-12-11 用户拍板「像 magpie 一样增加侧边栏」）
//
// 结构参照 magpie：左侧固定竖栏 = 分区标题 + 入口列表 + 底部设置/状态。
// 入口：浏览 / 下载 / 我的（+ 底部设置占位）。
//
// 分层：View 只渲染；数据装配在 ViewModel（MacProfileViewModel / MacDownloadsViewModel）；
// 口径全部走 SwiftDownloadCore（SQLite 镜像 + 磁盘索引），不重复实现。

struct MacSidebarItem: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case browse = "浏览"
        case downloads = "下载"
        case profile = "我的"
        case settings = "设置"
    }

    let id: Kind
    var badge: Int = 0

    var title: String { id.rawValue }
}

enum MacSidebarSection: String, CaseIterable {
    case use = "使用"
    case library = "资料"
}

/// 左侧竖栏：宽 168（收起时 52 只留图标），纸底 + 右侧 0.5pt 分隔线。
/// 收起/展开按钮在侧栏顶部（自绘 chevron 图标，2026-12-11 用户要求）。
struct MacSidebar: View {
    @Binding var selection: MacSidebarItem.Kind
    @Binding var collapsed: Bool
    var downloadsBadge: Int = 0
    var onShowSettings: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggleButton
            if collapsed {
                collapsedRows
            } else {
                expandedRows
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .padding(.horizontal, collapsed ? 6 : 10)
        .frame(width: collapsed ? 52 : 168)
        .background(PaperColor.paper)
        .overlay(alignment: .trailing) {
            Rectangle().fill(PaperColor.paperHairline).frame(width: 0.5)
        }
    }

    /// 收起/展开按钮
    private var toggleButton: some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                withAnimation(.easeOut(duration: 0.16)) { collapsed.toggle() }
            } label: {
                PaperSidebarToggleShape(pointsLeft: !collapsed)
                    .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                    .frame(width: 16, height: 16)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "展开侧边栏" : "收起侧边栏")
        }
        .padding(.horizontal, collapsed ? 0 : 6)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var expandedRows: some View {
        section(MacSidebarSection.use.rawValue)
        row(MacSidebarItem(id: .browse), glyph: browseGlyph)
        row(MacSidebarItem(id: .downloads, badge: downloadsBadge), glyph: downloadGlyph)
        row(MacSidebarItem(id: .profile), glyph: profileGlyph)
        section(MacSidebarSection.library.rawValue)
        row(MacSidebarItem(id: .settings), glyph: settingsGlyph)
    }

    @ViewBuilder
    private var collapsedRows: some View {
        VStack(spacing: 6) {
            iconRow(MacSidebarItem(id: .browse), glyph: browseGlyph)
            iconRow(MacSidebarItem(id: .downloads, badge: downloadsBadge), glyph: downloadGlyph)
            iconRow(MacSidebarItem(id: .profile), glyph: profileGlyph)
            iconRow(MacSidebarItem(id: .settings), glyph: settingsGlyph)
        }
        .padding(.horizontal, 6)
    }

    private var browseGlyph: AnyView {
        AnyView(PaperSidebarBrowseShape()
            .stroke(PaperColor.paperIcon, lineWidth: 1.2)
            .frame(width: 16, height: 16))
    }

    private var downloadGlyph: AnyView {
        AnyView(PaperSidebarDownloadShape()
            .stroke(PaperColor.paperIcon, lineWidth: 1.2)
            .frame(width: 16, height: 16))
    }

    private var profileGlyph: AnyView {
        AnyView(PaperSidebarProfileShape()
            .stroke(PaperColor.paperIcon, lineWidth: 1.2)
            .frame(width: 16, height: 16))
    }

    private var settingsGlyph: AnyView {
        AnyView(PaperSidebarSettingsShape()
            .stroke(PaperColor.paperIcon, lineWidth: 1.2)
            .frame(width: 16, height: 16))
    }

    /// 收起态：只留图标（居中），角标叠在图标右上角
    private func iconRow(_ item: MacSidebarItem, glyph: AnyView) -> some View {
        let selected = selection == item.id
        return ZStack(alignment: .topTrailing) {
            glyph
                .foregroundStyle(selected ? PaperColor.paperInk : PaperColor.paperIcon)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selected ? PaperColor.paperChipSel : Color.clear)
                )
                .contentShape(Rectangle())
            if item.badge > 0 {
                Circle()
                    .fill(PaperColor.paperCinnabar)
                    .frame(width: 7, height: 7)
                    .offset(x: 3, y: -1)
            }
        }
        .frame(width: 40)
        .onTapGesture {
            selection = item.id
            if item.id == .settings { onShowSettings() }
        }
        .help(item.title)
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(PaperFont.cn(11))
            .foregroundStyle(PaperColor.paperFaint)
            .padding(.horizontal, 10)
            .padding(.top, 16)
            .padding(.bottom, 6)
    }

    private func row(_ item: MacSidebarItem, glyph: AnyView) -> some View {
        let selected = selection == item.id
        return HStack(spacing: 9) {
            glyph
                .foregroundStyle(selected ? PaperColor.paperInk : PaperColor.paperIcon)
            Text(item.title)
                .font(PaperFont.cn(13, selected ? .semibold : .regular))
                .foregroundStyle(selected ? PaperColor.paperInk : PaperColor.paperInkSub)
            Spacer(minLength: 0)
            if item.badge > 0 {
                Text("\(item.badge)")
                    .font(PaperFont.cn(10, .semibold))
                    .foregroundStyle(PaperColor.paper)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .background(Capsule().fill(PaperColor.paperCinnabar))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(selected ? PaperColor.paperChipSel : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            // 所有入口都切页（设置页也是一页）；onShowSettings 是给宿主加额外动作的钩子
            selection = item.id
            if item.id == .settings { onShowSettings() }
        }
        .help(item.title)
    }
}
