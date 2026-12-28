import SwiftUI
import SwiftDownloadCore

@main
struct SmartDownloaderMacApp: App {
    init() {
        MacDebugLogMirror.start()
        // 外观偏好在根部下发一次（NSApp.appearance 是唯一开关；设置页改完走同一入口再下发）
        MacAppearanceStore().apply()
    }

    @State private var address = ""
    @State private var command: BrowserCommand?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var statusText = ""
    @State private var showDownloads = false
    @StateObject private var downloads = DownloadService()
    @State private var dramaTarget: DramaTargetBox?
    /// 剧集页返回栈：「猜你喜欢」点进去是**同页切剧**，返回键要能逐层退回上一部（对齐 iOS 的 push/pop）
    @State private var dramaHistory: [DramaTargetBox] = []
    /// 侧边栏当前页（2026-12-11 用户拍板「像 magpie 一样增加侧边栏」）
    /// 初值 = 设置页「启动时打开」（MacLaunchTab，Service 存 UserDefaults）
    @State private var sidebarSelection: MacSidebarItem.Kind = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") { return .downloads }
        #endif
        return MacLaunchTab.current.sidebarKind
    }()
    /// 侧边栏收起态（只留图标）
    @State private var sidebarCollapsed = false
    /// 数据版本号：剧集页里收藏/删除后关闭时 +1，让常驻的「我的」页重读（收藏分类要当场可见）
    @State private var dataRevision = 0
    @StateObject private var favoriteSync = FavoriteSyncAccountViewModel()

    var body: some Scene {
        WindowGroup("观影") {
            HStack(spacing: 0) {
                MacSidebar(selection: $sidebarSelection,
                           collapsed: $sidebarCollapsed,
                           downloadsBadge: downloads.activeCount)
                // 剧集页是**导航页**不是浮窗（2026-12-11 用户要求）：侧边栏留在左边，
                // 右侧内容区整个换成剧集页，返回就回到原来那页。
                // ZStack 而不是 switch：浏览页的 WKWebView 保持挂载，返回时不用重新加载。
                //
                // 外面这层 GeometryReader 是必需的：剧集页里 ScrollView 的 ideal 高度 = 内容高度，
                // 直接挂到窗口上会把窗口撑到内容高度（实测 1349 > 屏幕高 949），顶部被顶出可视区，
                // 表现为「打开剧集页只看到简介和选集」。GeometryReader 只吃容器给的尺寸，
                // 不把内容 ideal 传上去，剧集页再按它量到的尺寸显式 frame。
                GeometryReader { geo in
                    content(for: sidebarSelection)
                        .onAppear {
                            print("MAC_DBG [UI] content GR size=\(geo.size)")
                        }
                        .overlay(alignment: .topLeading) {
                        if let box = dramaTarget {
                            DramaDetailView(target: box.target,
                                            downloads: downloads,
                                            onClose: {
                                                if let previous = dramaHistory.popLast() {
                                                    print("MAC_DBG [Drama] 返回上一部 id=\(previous.target.dramaID) 栈剩=\(dramaHistory.count)")
                                                    dramaTarget = previous
                                                } else {
                                                    dramaTarget = nil
                                                }
                                                dataRevision += 1
                                            },
                                            onOpenDrama: { next in
                                                // 猜你喜欢：同站点切到另一部剧（换 box → 换 id → 换 ViewModel）
                                                print("MAC_DBG [Drama] open related id=\(next.dramaID) 栈深=\(dramaHistory.count + 1)")
                                                dramaHistory.append(DramaTargetBox(target: box.target))
                                                dramaTarget = DramaTargetBox(target: next)
                                            })
                                .frame(width: geo.size.width, height: geo.size.height)
                                // 换剧必须换身份：否则 StateObject 复用旧 ViewModel，页面停在上一部剧
                                .id(box.id)
                                .transition(.move(edge: .trailing))
                        }
                    }
                }
            }
            .frame(minWidth: 900, minHeight: 520)
            .animation(.easeOut(duration: 0.18), value: dramaTarget?.id)
            // 切侧边栏 = 离开剧集页
            // 回到前台：磁盘可能刚插上/拔掉，清掉 2 秒缓存重新探
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") { return }
                #endif
                favoriteSync.sync(.foreground)
                if !ProcessInfo.processInfo.arguments.contains("-dramaPreview") {
                    SDDramaUpdateChecker.shared.checkIfNeeded()
                }
                DispatchQueue.global(qos: .utility).async {
                    SDDownloadEngine.invalidateDownloadsDirCache()
                    let status = SDDownloadEngine.downloadsDirStatus()
                    print("MAC_DBG [DownloadDir] 回到前台 重新探测 fallback=\(status.isFallback) effective=\(status.effective.path)")
                }
            }
            .onChange(of: sidebarSelection) { _ in
                if dramaTarget != nil {
                    print("MAC_DBG [Drama] 侧边栏切页 → 关闭剧集页")
                    dramaTarget = nil
                    dramaHistory.removeAll()
                }
            }
            .onAppear {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") { return }
                #endif
                // 启动探一次下载根目录（外接盘没接上时设置页/下载页要立刻显示真实状态）
                let status = SDDownloadEngine.downloadsDirStatus()
                print("MAC_DBG [DownloadDir] 启动 configured=\(status.configured?.path ?? "默认") "
                      + "effective=\(status.effective.path) fallback=\(status.isFallback) reason=\(status.reason ?? "-")")
                SDDramaDatabase.ensureMigrated(dbURL: SDDramaDatabase.dbURL())
                // 存量下载目录补封面：已下过视频、文件夹里还没有 cover.jpg 的补上
                MacDownloadCovers.backfillMissingCovers()
                favoriteSync.sync(.launch)
                if !ProcessInfo.processInfo.arguments.contains("-dramaPreview") {
                    SDDramaUpdateChecker.shared.checkIfNeeded()
                }
                DownloadPreferences.cleanOnLaunch()
                MacAppearanceStore().apply()   // init 里 NSApp 可能还没建好，首帧再兜一次
                applyDebugLaunchArguments()
            }
            .environmentObject(favoriteSync)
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
                onShowDownloads: { sidebarSelection = .downloads },
                onOpenDrama: { target in dramaTarget = DramaTargetBox(target: target) },
                onRouteDrama: { target in dramaTarget = DramaTargetBox(target: target) }
            )
        case .downloads:
            MacDownloadsView(service: downloads, onOpenDrama: { target in
                dramaHistory.removeAll()
                dramaTarget = DramaTargetBox(target: target)
            }, dataRevision: dataRevision)
        case .profile:
            MacProfileView(onOpenSettings: { sidebarSelection = .settings },
                           onOpenDrama: { target in
                               print("MAC_DBG [Profile] open drama id=\(target.dramaID)")
                               dramaHistory.removeAll()   // 从列表页进剧集页，返回栈从零开始
                               dramaTarget = DramaTargetBox(target: target)
                           },
                           dataRevision: dataRevision)
        case .settings:
            MacSettingsView()
        }
    }

    /// 调试启动参数（Release 不编译）：`-dramaPreview <剧集页 URL>` 直接打开原生剧集页，
    /// 免去模拟不了点击时只能靠人手点进页面（与 iOS 那套定帧参数同用途）。
    private func applyDebugLaunchArguments() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // -downloadDir <路径|default>：设置/恢复下载根目录（设置页那一行靠面板选，无人值守点不到）
        if let index = args.firstIndex(of: "-downloadDir"), index + 1 < args.count {
            let raw = args[index + 1]
            let url = raw == "default" ? nil : URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            if let error = SDDownloadEngine.setCustomDownloadsDir(url) {
                print("MAC_DBG [Debug] -downloadDir 失败 reason=\(error)")
            } else {
                print("MAC_DBG [Debug] -downloadDir 生效 \(SDDownloadEngine.downloadsDir().path)")
            }
        }
        // -clearCacheNow：启动即执行一次「清空缓存」（设置页那个按钮无人值守时点不到，
        // 用它验证清理链路：封面文件数应归零、日志有 [Cache] 两条）
        if args.contains("-clearCacheNow") {
            MacCacheCleaner.clear { report in
                print("MAC_DBG [Debug] -clearCacheNow 完成 covers=\(report.coverCount) bytes=\(report.coverBytes)")
            }
        }
        // -browse <URL>：让浏览页直接打开某地址（验证「点剧集链接 → 推原生剧集页」这条真实入口）
        if let browseIndex = args.firstIndex(of: "-browse"), browseIndex + 1 < args.count {
            let url = args[browseIndex + 1]
            print("MAC_DBG [Preview] -browse \(url)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                address = url
                command = BrowserCommand(kind: .go(url))
            }
        }
        guard let index = args.firstIndex(of: "-dramaPreview"), index + 1 < args.count,
              let target = SDDramaTarget.parse(args[index + 1]) else { return }
        print("MAC_DBG [Preview] -dramaPreview \(args[index + 1]) site=\(target.site) id=\(target.dramaID)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            dramaTarget = DramaTargetBox(target: target)
        }
        #endif
    }
}

/// 纸本浮层（替代 macOS sheet）：sheet 模态没有关闭按钮、点外部区域也不响应；/// 自绘遮罩层点空白区即关，浮层头部另有关闭叉（PaperCloseShape）+ Esc。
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
