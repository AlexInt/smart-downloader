import SwiftUI

/// 播放页容器：纵向翻页交给 UIKit 原生 `UIScrollView.isPagingEnabled`
/// （见 PlayerPagingScrollView），SwiftUI 侧只负责数据、当前页与停稳后切换播放源。
///
/// 半屏面板（倍速 / 选集）由本层承载而不是卡片内部：
/// 面板是整页级的浮层（清屏态的遮罩要盖住所有卡片），放卡片里会随分页滚走；
/// 卡片只发「请求打开」的意图，具体呈现与自己的状态归这里管。
struct PlayerFeedView: View {
    @ObservedObject var vm: PlayerFeedViewModel
    var onClose: () -> Void
    /// 当前页只由分页容器回写，避免与 VM 的 @Published 形成反馈环
    @State private var scrollID: Int?
    /// 竖屏半屏面板：倍速（与选集共用系统 sheet 语言）
    @State private var showRatePanel = false
    /// 竖屏浮层：选集面板（先做简单版，画布完整版 19:62 留待后续）
    @State private var showEpisodePanel = false
    /// 竖屏「更多」自定义 popup（2026-11-21）
    @State private var showMoreMenu = false

    var body: some View {
        Group {
            if vm.slots.isEmpty {
                emptyState
            } else {
                ZStack {
                    PlayerPagingScrollView(
                        slots: vm.slots,
                        currentSort: $scrollID,
                        playback: vm.playback,
                        vmCurrentSort: vm.currentSort,
                        isReady: vm.playbackReady,
                        activeToast: vm.toastText,
                        downloadKey: vm.downloadStateKey,
                        onEdgeBack: onClose,
                        onPullBeyondEnd: { vm.pulledBeyondEnd() },
                        makeCard: { slot in makeCard(for: slot) },
                        cardModel: { slot in cardModel(for: slot) }
                    )
                    .ignoresSafeArea()

                    // ── 顶部悬浮条（2026-11-16 用户拍板：顶栏固定不随卡片滚动，
                    //    停稳后数据换当前集；返回/标题/倍速/更多四件从卡片抽离，
                    //    画布坐标与卡片 designOverlay 同源 390×840 contain） ──
                    //    ignoresSafeArea 必须挂：geo 拿到全屏尺寸（874）才与卡片同
                    //    缩放系数（1.031）；漏挂时 geo 是安全区内区域（781），画布
                    //    被压进安全区内——左右多出边距、整体下移、字变小（已踩）
                    GeometryReader { geo in
                        topBar
                            .frame(width: DWLayout.designWidth, height: DWLayout.designHeight)
                            .scaleEffect(min(geo.size.width / DWLayout.designWidth,
                                             geo.size.height / DWLayout.designHeight))
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .ignoresSafeArea()

                }
                // 停稳防抖收在 VM（schedulePageSettle）：快滑时旧 WorkItem 取消，
                // 只在最后一页切换播放源
                .onAppear { vm.schedulePageSettle(sort: scrollID) }
                .onChange(of: scrollID) { _, new in vm.schedulePageSettle(sort: new) }
                // slots 就绪后把 UIKit 分页定位到用户点的那一集（只做一次）
                .onChange(of: vm.slots.count, initial: true) { _, count in
                    print("PLAYER_DBG [FeedView] slotsCount=\(count) scrollID=\(scrollID.map(String.init) ?? "nil") vmCurrent=\(vm.currentSort.map(String.init) ?? "nil")")
                    guard count > 0, scrollID == nil else { return }
                    scrollID = vm.currentSort
                    print("PLAYER_DBG [FeedView] initial scrollID set=\(scrollID.map(String.init) ?? "nil")")
                }
                .onAppear {
                    print("PLAYER_DBG [FeedView] appear slots=\(vm.slots.count)")
                }
            }
        }
        .background(DWColor.background.ignoresSafeArea())
        // 竖屏选集：统一半屏组件（Components/HalfSheet），与管理选集同标题/关闭位置与动画。
        .halfSheet(isPresented: $showEpisodePanel,
                   detents: [.medium, .large],
                   theme: .episode) {
            EpisodePanel(
                items: vm.episodeItems,
                current: currentEpisodeIndex,
                hint: vm.episodeHint,
                onSelect: { sort in
                    let switched = vm.selectEpisode(sort: sort)
                    print("PLAYER_DBG [FeedView] panel select sort=\(sort) switched=\(switched) → \(switched ? "close" : "keepOpen")")
                    if switched { showEpisodePanel = false }
                },
                onClose: { showEpisodePanel = false }
            )
        }
        // 竖屏倍速：同一套半屏组件，高度按内容收（档位 5 行）。
        .halfSheet(isPresented: $showRatePanel,
                   detents: [.height(340)],
                   theme: .rate) {
            PlaybackRateSheet(
                currentRate: vm.playback.playbackRate,
                onSelect: { rate in
                    vm.playback.setPlaybackRate(rate)
                    showRatePanel = false
                    print("PLAYER_DBG [FeedView] rate sheet select \(rate)× → close")
                },
                onClose: { showRatePanel = false }
            )
        }
        .onReceive(vm.playback.$isFullscreen.removeDuplicates()) { full in
            guard full else { return }
            // 进全屏时收起竖屏所有浮层，避免返回竖屏后菜单还挂着
            showMoreMenu = false
            showRatePanel = false
            showEpisodePanel = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // 进后台是落库的关键时机之一（用户可能直接划掉 App，内存值不落盘就丢），
            // 同时记下播放意图：无 background audio 权限，进程挂起后播放器连接必断
            vm.playback.applicationDidEnterBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // 回前台恢复：本地回环服务可能已被系统回收、item 可能已 failed——
            // VM 判断需要时重启服务并重建 item（连接仍健康则只恢复播放，不打断画面）
            vm.playback.applicationWillEnterForeground()
        }
        #if DEBUG
        // 样张：竖屏两态（完整 / 清屏）与两个浮层的定帧入口，见 PlayerPreviewEntry.swift
        .onAppear {
            guard PlayerPreviewFlags.enabled else { return }
            print("PLAYER_DBG [Preview] vertical apply clean=\(PlayerPreviewFlags.cleanScreen) panel=\(PlayerPreviewFlags.verticalPanel ?? "nil")")
            // 显式双向赋值：清屏是持久化偏好，上一次样张（或用户）开过就会带进来，
            // 只写 true 不写 false 会让「完整态」样张永远截到清屏画面
            if vm.playback.isCleanScreen != PlayerPreviewFlags.cleanScreen {
                vm.playback.isCleanScreen = PlayerPreviewFlags.cleanScreen
            }
            // 浮层等一帧：slots/currentSort 先落定，面板里的「当前集」才对
            if let panel = PlayerPreviewFlags.verticalPanel {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if panel == "rate" { showRatePanel = true } else { showEpisodePanel = true }
                }
            }
            if PlayerPreviewFlags.moreMenu, !PlayerPreviewFlags.fullscreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    showMoreMenu = true
                }
            }
            if PlayerPreviewFlags.fastForward, !PlayerPreviewFlags.fullscreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    vm.playback.beginFastForward()
                }
            }
            if let rate = PlayerPreviewFlags.rate {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    print("PLAYER_DBG [Preview] rate override → \(rate)×")
                    vm.playback.setPlaybackRate(rate)
                }
            }
            // 竖屏暂停定帧（`-playerPaused` 原本只作用于全屏；模拟器点不了播放按钮，
            // 补这一条才能截到「暂停 → 中央播放三角」那一态）
            if PlayerPreviewFlags.paused, !PlayerPreviewFlags.fullscreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    guard vm.playback.isPlaying else { return }
                    print("PLAYER_DBG [Preview] portrait pause override")
                    vm.playback.togglePlayback()
                }
            }
            if let fraction = PlayerPreviewFlags.scrubPreview {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    vm.playback.debugPinScrubPreview(fraction: fraction)
                }
            }
        }
        // 全屏必须等 isReady：enterFullscreen 内部会拦「未就绪 + 竖屏片源」
        .onReceive(vm.playback.$isReady.removeDuplicates()) { ready in
            guard PlayerPreviewFlags.enabled, PlayerPreviewFlags.fullscreen, ready else { return }
            guard !Self.previewFullscreenFired else { return }
            Self.previewFullscreenFired = true
            print("PLAYER_DBG [Preview] ready → auto enterFullscreen")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                vm.playback.enterFullscreen(rotationAngle: .pi / 2)
            }
        }
        #endif
    }

    #if DEBUG
    /// 样张只进一次全屏（isReady 每次切集都会翻转，重复进会打架）
    private static var previewFullscreenFired = false
    #endif

    /// 当前集号：选集网格的「当前集」高亮要用真实集号（槽位的 sort 就是集号）
    private var currentEpisodeIndex: Int {
        scrollID ?? vm.currentSort ?? vm.episodeItems.first?.sort ?? 1
    }

    // MARK: - 顶部悬浮条（2026-11-16 从卡片抽离：顶栏固定不随卡片滚，
    //    停稳后数据换当前集；清屏态常驻语义与原卡片一致。画布坐标同源，勿另造一套）

    private var topBar: some View {
        ZStack(alignment: .topLeading) {
            backButton
                .designFrame(16, 70, 22, 22)
            Text(topTitle)
                .font(DWFont.serif(15, .medium))
                .foregroundStyle(DWColor.overlayInk)
                .lineLimit(1)
                .designFrame(44, 71, 220, 22, alignment: .leading)
                .allowsHitTesting(false)
            rateButton
                .designFrame(272, 68, 54, 26)
            moreButton
                .designFrame(344, 72, 20, 20)

            if showMoreMenu {
                moreMenuLayer
                    .zIndex(20)
            }
        }
    }

    /// 竖屏「更多」：自定义锚定 popup（替代系统 Menu）。
    private var moreMenuLayer: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.14)
                .contentShape(Rectangle())
                .onTapGesture { showMoreMenu = false }
                .frame(width: DWLayout.designWidth, height: DWLayout.designHeight)

            // 箭头尖点对准「更多」按钮（画布 x 344…364，中心 354；卡片左缘 184 → 尖点 170）。
            // 卡片顶仍从 100 起：frame 顶 = 100 - 箭头高，箭头尖端正好落在按钮下沿 93 附近
            AnchoredMenu(items: moreMenuItems, theme: .playerInk,
                         arrow: AnchoredMenuArrow(tipX: 170),
                         // 清屏行图标与右下角清屏按钮同源（2026-11-21 用户要求：
                         // 弹层里的「退出清屏」不能再用 rectangle.dashed 另一套图标）
                         icons: ["clean": AnyView(OverlayCleanScreenGlyph(
                             size: 20,
                             color: DWColor.overlayInkSub,
                             isCleanScreen: vm.playback.isCleanScreen))]) { item in
                showMoreMenu = false
                item.action()
            }
            .designFrame(184, 100 - AnchoredMenuMetrics.arrowHeight,
                         AnchoredMenuMetrics.playerWidth,
                         AnchoredMenuMetrics.height(rows: moreMenuItems.count,
                                                    rowHeight: AnchoredMenuMetrics.playerRowHeight,
                                                    cardPadding: AnchoredMenuMetrics.cardPadding)
                            + AnchoredMenuMetrics.arrowHeight,
                         alignment: .topLeading)
        }
        .frame(width: DWLayout.designWidth, height: DWLayout.designHeight, alignment: .topLeading)
    }

    private var moreMenuItems: [AnchoredMenuItem] {
        [
            AnchoredMenuItem(id: "replay", title: "从头播放", icon: "arrow.counterclockwise") {
                vm.playback.seek(fraction: 0)
                print("PLAYER_DBG [CHECK] more menu → replay from start")
            },
            AnchoredMenuItem(id: "clean",
                               title: vm.playback.isCleanScreen ? "退出清屏" : "清屏模式",
                               icon: "rectangle.dashed") {
                vm.playback.isCleanScreen.toggle()
                print("PLAYER_DBG [CHECK] more menu → cleanScreen=\(vm.playback.isCleanScreen)")
            },
            AnchoredMenuItem(id: "mute",
                               title: vm.playback.isMuted ? "取消静音" : "静音",
                               icon: vm.playback.isMuted ? "speaker.slash" : "speaker") {
                vm.playback.isMuted.toggle()
                print("PLAYER_DBG [CHECK] more menu → muted=\(vm.playback.isMuted)")
            },
        ]
    }

    /// 顶部标题：剧集名 + 第n集（格式与全屏控制层 updateTitle 逐字一致，勿两处分叉）
    private var topTitle: String {
        let name = vm.seriesName.isEmpty ? "" : "\(vm.seriesName)  "
        return "\(name)第\(currentEpisodeIndex)集"
    }

    private var backButton: some View {
        Button { onClose() } label: {
            Image("ic_back")
                .renderingMode(.template)
                .resizable().scaledToFit()
                .foregroundStyle(DWColor.overlayInk)
                // 2026-11-21 用户反馈竖屏返回 icon 偏小：13 → 18（命中区仍 44）
                .frame(width: 18, height: 18)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("返回")
    }

    /// 倍速（画布 2:94：54×26，表盘 + 「倍速」12px 纸白）。点按打开倍速面板；
    /// 悬浮条本身就是当前页，不再需要卡片的 isActive 守卫
    private var rateButton: some View {
        Button {
            print("PLAYER_DBG [CHECK] rate button tap → open rate panel rate=\(vm.playback.playbackRate)×")
            showEpisodePanel = false
            showRatePanel = true
        } label: {
            HStack(spacing: 5) {
                OverlayRateGlyph(size: 16, color: DWColor.overlayInk)
                // 倍速文案单独观察 playback：本页只观察 vm（feed 状态），
                // 倍速存在 vm.playback（另一个 ObservableObject）上——直接读属性
                // 不会随倍速刷新（2026-11-21 用户实报「选完倍速界面没更新」）
                TopBarRateTitle(playback: vm.playback)
            }
            .frame(width: 54, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("倍速，当前 \(vm.playback.playbackRateText) 倍速")
    }

    /// 更多（画布 2:99：20×20 三点）。清屏入口已在右下角常驻，这里收容「从头播放」
    /// 等补充操作；静音项与右下角静音钮同一状态源（vm.playback.isMuted）
    private var moreButton: some View {
        Button {
            print("PLAYER_DBG [CHECK] more button tap → custom more menu")
            showRatePanel = false
            showEpisodePanel = false
            showMoreMenu.toggle()
        } label: {
            OverlayMoreGlyph(size: CGSize(width: 20, height: 20), color: DWColor.overlayInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
    }

    /// 造一张竖屏卡片（UIKit）。卡片自己订阅共享 ViewModel，这里只给「这集是谁 + 是不是当前页」。
    private func makeCard(for slot: PlayableEpisode) -> PortraitPlayerCardView {
        let card = PortraitPlayerCardView(playback: vm.playback)
        card.onRequestEpisodePanel = {
            print("PLAYER_DBG [FeedView] open episode panel current=\(currentEpisodeIndex)")
            showRatePanel = false
            showEpisodePanel = true
        }
        card.onRequestDownload = {
            print("PLAYER_DBG [FeedView] placeholder download sort=\(slot.sort)")
            vm.requestDownload(sort: slot.sort, source: "card")
        }
        return card
    }

    /// 卡片快照：当前页 / 是否可播 / 边界 toast（邻卡一律 nil，避免共享状态串页）
    private func cardModel(for slot: PlayableEpisode) -> PortraitCardModel {
        var download = vm.portraitDownloadState(for: slot.sort)
        #if DEBUG
        if let forced = PlayerPreviewFlags.downloadState { download = forced }
        #endif
        return PortraitCardModel(
            episode: .local(seriesName: vm.seriesName,
                            intro: vm.intro,
                            tags: vm.tags,
                            index: slot.sort,
                            total: vm.totalEpisodes),
            isActive: vm.currentSort == slot.sort,
            isEpisodeAvailable: slot.isAvailable,
            toastText: vm.currentSort == slot.sort ? vm.toastText : nil,
            download: download
        )
    }

    private var emptyState: some View {
        ZStack {
            DWColor.background.ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(DWColor.textHint)
                Text("没有可播放的剧集")
                    .font(DWFont.cn(13))
                    .foregroundStyle(DWColor.textBody)
                Button("返回") { onClose() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// 顶栏倍速文案（默认档「倍速」，选过档位「1.5×」）。
/// 单独观察 `DramaPlayerViewModel`：`PlayerFeedView` 只订阅 feed 状态，
/// 不单独订阅时面板/全屏抽屉改倍速、回到竖屏后文案仍是旧档位。
private struct TopBarRateTitle: View {
    @ObservedObject var playback: DramaPlayerViewModel

    var body: some View {
        Text(playback.playbackRate == 1.0 ? "倍速" : playback.rateShortText)
            .font(DWFont.cn(12, .regular))
            .foregroundStyle(DWColor.overlayInk)
            .lineLimit(1)
    }
}
