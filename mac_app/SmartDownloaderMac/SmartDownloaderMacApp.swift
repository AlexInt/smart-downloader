import SwiftUI
import SwiftDownloadCore

@main
struct SmartDownloaderMacApp: App {
    init() {
        MacDebugLogMirror.start()
    }

    @State private var address = ""
    @State private var command: BrowserCommand?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var statusText = ""
    @State private var showDownloads = false
    @State private var downloads = DownloadService()
    @State private var dramaTarget: DramaTargetBox?
    /// 侧边栏当前页（2026-12-11 用户拍板「像 magpie 一样增加侧边栏」）
    @State private var sidebarSelection: MacSidebarItem.Kind = .browse

    var body: some Scene {
        WindowGroup("观影") {
            HStack(spacing: 0) {
                MacSidebar(selection: $sidebarSelection,
                           downloadsBadge: downloads.activeTasks().count)
                content(for: sidebarSelection)
            }
            .frame(minWidth: 900, minHeight: 520)
            .paperModal(isPresented: $showDownloads) {
                DownloadsPanel(onClose: { showDownloads = false })
                    .frame(width: 380, height: 480)
            }
            .paperModal(item: $dramaTarget) { box in
                DramaDetailView(target: box.target, downloads: downloads,
                                onClose: { dramaTarget = nil })
                    .frame(width: 860, height: 620)
            }
            .onAppear {
                SDDramaDatabase.ensureMigrated(dbURL: SDDramaDatabase.dbURL())
                DownloadPreferences.cleanOnLaunch()
            }
        }
        .defaultSize(width: 1180, height: 760)
    }

    @ViewBuilder
    private func content(for kind: MacSidebarItem.Kind) -> some View {
        switch kind {
        case .browse:
            BrowserView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText,
                downloads: downloads,
                onShowDownloads: { showDownloads = true },
                onOpenDrama: { target in dramaTarget = DramaTargetBox(target: target) }
            )
        case .downloads:
            MacDownloadsView(service: downloads)
        case .profile:
            MacProfileView()
        case .settings:
            BrowserView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText,
                downloads: downloads,
                onShowDownloads: { showDownloads = true },
                onOpenDrama: { target in dramaTarget = DramaTargetBox(target: target) }
            )
        }
    }
}

/// 纸本浮层（替代 macOS sheet）：sheet 模态没有关闭按钮、点外部区域也不响应；
/// 自绘遮罩层点空白区即关，浮层头部另有关闭叉（PaperCloseShape）+ Esc。
/// 视觉与 iOS 弹层同一套纸本 token。
struct PaperModal<Content: View>: View {
    @Binding var isPresented: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if isPresented {
                Rectangle()
                    .fill(Color.black.opacity(0.28))
                    .contentShape(Rectangle())
                    .onTapGesture { isPresented = false }
                    .ignoresSafeArea()
                content()
                    .background(RoundedRectangle(cornerRadius: 14).fill(PaperColor.paper))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
                    .transition(.opacity)
                    .onTapGesture { } // 挡住浮层内部的点击，避免穿透到遮罩
            }
        }
        .animation(.easeOut(duration: 0.15), value: isPresented)
    }
}

private struct PaperModalModifier<Item: Identifiable, ModalContent: View>: ViewModifier {
    @Binding var item: Item?
    @ViewBuilder let modalContent: (Item) -> ModalContent

    func body(content: Content) -> some View {
        content.overlay(
            PaperModal(isPresented: Binding(get: { item != nil },
                                            set: { if !$0 { item = nil } })) {
                if let item { modalContent(item) }
            }
        )
    }
}

private struct PaperModalBoolModifier<ModalContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder let modalContent: () -> ModalContent

    func body(content: Content) -> some View {
        content.overlay(PaperModal(isPresented: $isPresented, content: modalContent))
    }
}

extension View {
    /// Identifiable 数据驱动的纸本浮层（点外部区域/Esc 关闭）
    func paperModal<Item: Identifiable>(item: Binding<Item?>,
                                        @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        modifier(PaperModalModifier(item: item, modalContent: content))
    }

    /// 布尔驱动的纸本浮层（点外部区域/Esc 关闭）
    func paperModal(isPresented: Binding<Bool>,
                    @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(PaperModalBoolModifier(isPresented: isPresented, modalContent: content))
    }
}

private struct DramaTargetBox: Identifiable {
    let target: SDDramaTarget
    var id: String { "\(target.site)#\(target.dramaID)" }
}
