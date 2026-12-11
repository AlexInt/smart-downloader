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

/// 左侧竖栏：宽 168，纸底 + 右侧 0.5pt 分隔线。
struct MacSidebar: View {
    @Binding var selection: MacSidebarItem.Kind
    var downloadsBadge: Int = 0
    var onShowSettings: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            section(MacSidebarSection.use.rawValue)
            row(MacSidebarItem(id: .browse), glyph: AnyView(PaperSidebarBrowseShape()
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 16, height: 16)))
            row(MacSidebarItem(id: .downloads, badge: downloadsBadge), glyph: AnyView(PaperSidebarDownloadShape()
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 16, height: 16)))
            row(MacSidebarItem(id: .profile), glyph: AnyView(PaperSidebarProfileShape()
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 16, height: 16)))

            section(MacSidebarSection.library.rawValue)
            row(MacSidebarItem(id: .settings), glyph: AnyView(PaperSidebarSettingsShape()
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 16, height: 16)))

            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .padding(.horizontal, 10)
        .frame(width: 168)
        .background(PaperColor.paper)
        .overlay(alignment: .trailing) {
            Rectangle().fill(PaperColor.paperHairline).frame(width: 0.5)
        }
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
