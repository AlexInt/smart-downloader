import SwiftUI
import AVFoundation

/// DramaWave · 分页播放列表里的单张卡片（中文版 / 墨本）
///
/// 由设计稿「播放页」逐节点映射，坐标基准 390×840（画布 2:11 完整态 / 2:74 清屏态）。
/// - 视频 / 加载渐变 / 压暗遮罩 / 手势层：铺满整屏，不参与设计稿缩放。
/// - 文字 / 按钮 / 图标：留在 390×840 内等比 contain 缩放，控件不会被裁。
/// - 纵向翻页交给系统 ScrollView；本视图的离散手势（点按暂停 / 长按倍速）
///   放卡片自身，Button 天然优先；水平 seek 与左缘返回在 UIKit 层
///   （判定逻辑在 PlayerGesturePolicy）。
/// - 清屏模式（isCleanScreen，本地记住）：「界面信息组」整体淡出，
///   常驻控件保留。清屏入口在右下角（2026-11-15 用户拍板：砍掉「画面适配」，
///   清屏占它的画布位 350 并沿用它的图标；静音紧随其左，在 318）。
///
/// 2026-11-15 按画布 2:11 重做（此前形制漂移，逐项归位）：
/// - 标题：47×22 文字 @(44,71)，15px Noto Serif SC Medium —— 2026-11-15 起内容与
///   全屏一致「剧集名 + 第n集」
/// - 返回：带黑底 44 命中区 → 无底 22×22 @(16,70)，命中区仍是 44（不影响观感）
/// - 新增：倍速 54×26 @(272,68)、更多 20×20 @(344,72)、播放大按钮 56×56 @(167,392)、
///   右下角 24×24 两枚（静音 318 / 清屏 350，清屏沿用原画面适配的图标）、
///   选集胶囊 @(16,784) 宽度按 `episodePillWidth` 推导（现 290）；
///   下移 14pt 是为了与 764…766 的进度条拉开 18pt，避免点选集误触进度
/// - 进度条：350 宽 3pt @(20,744) → 满宽 390×2 @(0,751) + 朱砂 8×8 圆点
/// - 右侧互动列：44 图标 + 中文标签 → 26 图标 + 数值文字（23.7万 / 1万）
/// - 左下信息：account/剧名/简介三段 → 起始提示 11px / 剧名 19px 衬线 / 热评 11px
struct DramaPlayerView: View {
    let episode: DramaEpisode
    @ObservedObject var playback: DramaPlayerViewModel
    let isActive: Bool
    var hasNextEpisode = false
    var isEpisodeAvailable = true
    var nextEpisodeAvailable = true
    var toastText: String? = nil
    /// 打开选集面板（画布 19:62 是完整的上墨下纸面板，本轮先给简单版）
    var onRequestEpisodePanel: () -> Void = {}
    /// 长按松手后 250ms 内到达的单击 = 同一次抬手的误触，吞掉。
    /// 真机日志实证：短按 2x 快速松手会被同时认成长按结束和单击
    /// （LONGPRESS ended → TAP → togglePlayback → 误暂停）
    @State private var suppressTapUntil = Date.distantPast

    // MARK: - 布局常量（右下角两枚按钮与选集胶囊的宽度联动）

    /// 静音钮画布位（2026-11-15：从 286 右移到 318，向清屏靠近、间距 32）
    static let muteSlotX: CGFloat = 318
    /// 清屏钮画布位（沿用原「画面适配」的 350，右缘 374 不变）
    static let cleanSlotX: CGFloat = 350
    /// 选集胶囊宽度：一路延伸到静音钮左缘前 12（16…306 → 290）。
    /// 用户要求「选集自动变长」——不再写死数字，按钮位一改这里自动跟着变
    static var episodePillWidth: CGFloat { muteSlotX - 12 - 16 }


    /// 抬手时吞松手误触；未起 2x 的触摸（快速滑动/普通点按）抬手不动作
    @State private var longPressOwnedTouch = false
    /// 简介展开态（剧名下方；默认 2 行，点「展开」看更多）
    @State private var introExpanded = false
    /// 拖动预览缩略图（2026-11-21 用户要求，对齐咪咕「时间 + 缩略图」浮层）
    @State private var scrubThumbnail: UIImage?
    @State private var scrubThumbWork: DispatchWorkItem?
    /// 相邻卡片（isActive=false）一律回落到静态稿面值：播放进度是当前集的共享状态，
    /// 邻卡若直接读会显示成「别人集的时间/进度」（待办 #3 状态显示隔离）
    private var timeText: String {
        (isActive && playback.isReady) ? playback.currentTimeText : (episode.previewCurrentTime ?? "00:00")
    }
    private var durationText: String {
        guard isActive && playback.isReady else { return episode.previewDuration ?? "00:00" }
        return playback.showRemainingTime ? playback.remainingTimeText : playback.durationText
    }
    private var progressValue: CGFloat {
        // 拖动中渲染预览目标（2026-11-16 手势 A 档：松手才 seek，拖动里 HUD
        // 先行走到目标位；nil = 无拖动，照常渲染真实进度）
        if isActive, playback.isReady, let preview = playback.scrubPreviewFraction {
            return CGFloat(preview)
        }
        return CGFloat((isActive && playback.isReady) ? playback.progress : episode.previewProgress)
    }
    /// 播放/暂停图标：邻卡一律显示播放三角（不读共享的播放态）
    private var showPauseGlyph: Bool {
        isActive && playback.isPlaying
    }
    /// 播放器视图（视频画面区）底边 = 画布 y 770。**进度条贴播放器底部，不跟画面走**：
    /// 横屏片源在竖屏里 fit 时画面上下有 letterbox，若把进度条贴到 letterbox 底边，
    /// 它会悬在屏幕中部（用户 2026-11-21 修正：应贴播放器视图，竖屏片源同理）。
    private var playerSurfaceBottomY: CGFloat { 770 }

    /// 进度条轨道底边：比画面区底边高 4pt（轨道 764…766）——**贴播放器底部不变**；
    /// 与选集胶囊的防误触间距由胶囊下移提供（2026-11-21 用户拍板：动胶囊，不动进度条）。
    /// 4pt 内缩是为了让 8pt 当前点（点心 765，点底 769）完整落在画面区内。
    private var progressTrackBottomY: CGFloat { playerSurfaceBottomY - 4 }

    /// 完整进度 HUD 可见性：非清屏常驻；清屏改用底部 2pt 细线（无时间 label）。
    /// isActive 参与判定：邻卡不跟着闪 HUD
    private var isProgressVisible: Bool {
        isActive && !playback.isCleanScreen
    }
    /// 瓣色：点亮点亮态用朱砂（点赞）/ 金色（收藏），与旧版一致
    private var likedTint: Color {
        isActive && playback.liked ? DWColor.overlayCinnabar : DWColor.overlayInk
    }
    private var savedTint: Color {
        isActive && playback.saved ? DWColor.gold : DWColor.overlayInk
    }

    var body: some View {
        GeometryReader { geo in
            // UI 层用 contain：宁可留一点相对空隙，也不把返回按钮 / 底部提示裁出屏幕
            let scale = min(geo.size.width / DWLayout.designWidth,
                            geo.size.height / DWLayout.designHeight)
            // App 已锁竖屏：全屏由播放器容器 transform 自转（PlayerFullscreenController），
            // 卡片不再有横屏分支——勿再加「卡片随系统旋转」类实现（曾致布局振荡/跳变）

            ZStack(alignment: .topLeading) {
                // ── ① 视频：由分页滚动层的单例容器承载（PlayerPagingScrollView.Coordinator），
                //    本卡在视频区透明——容器在卡片之下，加载渐变（②）淡出后露出视频 ──
                // ── ② 加载态渐变：相邻页与加载中都显示 ─────────
                ZStack(alignment: .center) {
                    LinearGradient(stops: [
                        .init(color: DWColor.videoTop, location: 0),
                        .init(color: DWColor.videoMid, location: 0.5),
                        .init(color: DWColor.videoBottom, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    RadialGradient(stops: [
                        .init(color: DWColor.glowCenter.opacity(0.22), location: 0),
                        .init(color: DWColor.glowEdge.opacity(0), location: 1)
                    ], center: .center, startRadius: 0, endRadius: 175 * scale)
                    .frame(width: geo.size.width, height: geo.size.height * 0.45)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .opacity(isActive && playback.isReady ? 0 : 1)
                .animation(.easeOut(duration: 0.15), value: playback.isReady)
                .allowsHitTesting(false)

                // ── ③ 上下压暗（画布 2:75 h210 a0.78→0 / 2:76 y470 h286 a0→0.86；
                //    清屏态 2:77 h170 a0.58→0 / 2:78 y660 h96 a0→0.62）。
                //    按屏幕比例铺满，边缘不留亮框；清屏时压暗变浅变窄，只留纯画面感 ──
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(playback.isCleanScreen ? 0.58 : 0.78), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * (playback.isCleanScreen ? 170.0 / 844 : 210.0 / 844))
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(playback.isCleanScreen ? 0.62 : 0.86)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * (playback.isCleanScreen ? 96.0 / 844 : 286.0 / 844))
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(false)

                // ── ④ 手势（离散）：点按暂停 / 长按倍速放卡片自身（body 末尾的
                //    onTapGesture / onLongPressGesture）。SwiftUI 手势深度优先解析：
                //    Button（返回/静音/清屏/点赞/收藏）天然优先于卡片手势，点控件
                //    不连带暂停，无需控件区几何判定。连续手势（水平 seek / 左缘返回）
                //    仍在 UIKit 层与系统分页共存 —— 卡片内禁止的只是连续手势。 ─

                // ── ⑤ 控件层：设计稿画布（390×840 contain）。全屏态由全屏容器自带的
                //    PlayerFullscreenControlsView 覆盖（挂 keyWindow，随容器自转） ──
                designOverlay
                    .frame(width: DWLayout.designWidth, height: DWLayout.designHeight)
                    .scaleEffect(scale)
                    .frame(width: geo.size.width, height: geo.size.height)

                // ── ⑥ 全屏入口（2026-11-16 用户拍板）：横屏片源时画面正下方居中、
                //    距画面底边 5pt；icon + 「点击全屏」文字引导；点击走 enterFullscreen
                //    现有链路（与转手机触发同路）。清屏态保留（用户明确：全屏入口不该
                //    被清掉）；画面显示矩形 = surface（0…画面区高）内 fit 居中，surfaceH
                //    公式与 PlayerPagingScrollView.surfaceHeight 同口径（纯函数版共享）
                if playback.videoIsLandscape, playback.isReady,
                   playback.videoPixelSize.width > 0,
                   !playback.isFullscreen {   // 全屏中卡片被容器盖住，但进全屏动画的 0.3s 内
                    // 卡片短暂可见——排除，防按钮闪现在渐变上
                    let canvasTop = (geo.size.height - DWLayout.designHeight * scale) / 2
                    let surfaceH = canvasTop + 770 * scale
                    let aspect = playback.videoPixelSize.width / max(playback.videoPixelSize.height, 1)
                    let containerAspect = geo.size.width / surfaceH
                    let dispH = aspect > containerAspect
                        ? geo.size.width / aspect          // 横向顶满，纵向居中留空
                        : surfaceH                          // 纵向顶满
                    let videoBottom = (surfaceH + dispH) / 2
                    Button {
                        print("PLAYER_DBG [CHECK] fullscreenButton tap → enterFullscreen")
                        playback.enterFullscreen(rotationAngle: .pi / 2)
                    } label: {
                        HStack(spacing: 5) {
                            OverlayFullscreenGlyph(size: 18)
                            Text("点击全屏")
                                .font(DWFont.cn(11, .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        // 可辨识的按钮块面：墨底 + 浅色描边（Toast 同族胶囊语言）
                        .background(Capsule().fill(Color.black.opacity(0.30)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    // 2026-11-16 用户拍板：下移 10pt（间隙 ≈7pt）+ 高度收紧（块高 ~28）
                    .position(x: geo.size.width / 2, y: videoBottom + 21)
                    .animation(.easeOut(duration: 0.2), value: playback.isReady)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        // 背景透明：视频由滚动层下的单例容器渲染（z 序在卡片之下），卡片只画渐变/压暗/控件
        // 离散手势放卡片内：SwiftUI 深度优先解析，Button 天然优先于卡片手势，
        // 点控件不会再连带触发暂停（无需任何控件区判定）。
        // 长按 2x 与水平 seek 的冲突仲裁 = 「先起者独占本次触摸」（真机日志实证）：
        //   ① 拖动先起 → seek 独占：seekPan 一旦起手（约 10pt 位移）VM 即置
        //      isSeekGestureActive（PlayerPagingScrollView .began → beginSeekGesture），
        //      perform 起手前查它——判定点勿放首个有效 .changed：清屏下进度带不可见，
        //      横滑起点常落在带外（识别器曾按带内过滤 begin，收不到事件），斜起手
        //      转水平的快滑同理，0.15s 的 perform 会插进空窗误起 2x（2026-11-11 又修）
        //   ② 长按先起 → 2x 独占：2x 期间 seek 全跳过（VM.seek guard isFastForwarding）；
        //      maximumDistance 历史两段：原 40pt（按住 2x 手一漂就掉回 1x）→ 放开 10_000
        //      保漂移 → 2026-11-16 收紧回 44pt：真机实证放开时「连续横滑松手 commit →
        //      再按住」之间 >0.15s 的自然停顿必起 2x（旧闸门已关、新 pan 未达 10pt 阈值，
        //      无拦截）。44pt 下起步快（0.15s 内滑出 >44pt）长按 fail，而漂移超限掉回 1x
        //      后 pan .changed 不再被 2x 独占挡，自然转为拖动 seek 预览，旧痛点闭环
        //   ③ 短按 2x 快速松手 → 同一次抬手还会被认成单击，误暂停（250ms 抑制窗吞掉）
        //   ④ 2x 只能在 perform（按满 minimumDuration）里起，勿放 pressing(true)：pressing 在
        //      触摸落下瞬间即回调（先于任何位移判定），放那里每次快速滑动都误触 2x（2026-11-11 修）
        //   ⑤ 判定时长 0.15s → 0.30s（2026-11-21 真机日志）：seekPan 要 10pt 才起手，用户
        //      起手前顿一下（>0.15s）的横滑必然先起 2x、再被 44pt 打断——日志里就是
        //      LONGPRESS began → ended → seekPan began 紧邻，听感是「滑一下先闪 2x」。
        //      0.30s 后停顿起手不再误起；真横滑 <0.3s 内早已滑出 44pt，长按 fail 不受影响。
        .contentShape(Rectangle())
        .onTapGesture {
            if Date() < suppressTapUntil {
                print("PLAYER_DBG [CHECK] TAP SKIP reason=justEndedLongPress")
                return
            }
            // seek 独占的触摸（横滑）抬手：吞掉紧随的单击，否则每次横滑结束大概率误暂停
            //（调查结论：seekPan cancelsTouchesInView=false，纯横滑时触摸不被取消，tap 全程存活）
            if Date() < playback.tapSuppressionDeadline {
                print("PLAYER_DBG [CHECK] TAP SKIP reason=justEndedSeek")
                return
            }
            if playback.isSeekGestureActive {
                print("PLAYER_DBG [CHECK] TAP SKIP reason=seekGestureActive")
                return
            }
            print("PLAYER_DBG [CHECK] TAP → togglePlayback")
            playback.togglePlayback()
        }
        .onLongPressGesture(minimumDuration: 0.30, maximumDistance: 44, pressing: { pressing in
            // pressing 只做收尾；起 2x 在 perform（按满 0.30s 才回调）。
            // pressing(true) 在触摸落下瞬间即回调，曾把起 2x 放在这里，
            // 导致所有快速滑动（含纵向翻页）都被误判成长按 → 闪 2x。
            guard !pressing else { return }
            defer { longPressOwnedTouch = false }
            // 未起过 2x 的触摸（快速滑动/点按被取消）抬手不动作、不打日志
            guard longPressOwnedTouch else { return }
            print("PLAYER_DBG [CHECK] LONGPRESS ended → \(playback.playbackRate)×")
            playback.endFastForward()
            suppressTapUntil = Date().addingTimeInterval(0.25)
        }, perform: {
            // 起手：按满 0.30s 才走到这里 —— 快速滑动（抬手早于 0.30s、或被
            // 纵向分页 pan 提前取消 touchesCancelled）根本进不来
            guard !playback.isSeekGestureActive else {
                print("PLAYER_DBG [CHECK] LONGPRESS SKIP reason=seeking")
                return
            }
            longPressOwnedTouch = true
            print("PLAYER_DBG [CHECK] LONGPRESS began → 2x")
            playback.beginFastForward()
        })
        // 拖动预览缩略图：跟手节流 60ms，取目标时间附近 1s 桶的缓存图；
        // 拖动结束（fraction 变 nil）立刻清空并取消未完成的生成
        .onChange(of: playback.scrubPreviewFraction) { _, fraction in
            scrubThumbWork?.cancel()
            guard isActive, let fraction,
                  let source = playback.scrubThumbnailSource else {
                scrubThumbnail = nil
                ScrubThumbnailService.shared.cancelPending()
                return
            }
            let work = DispatchWorkItem {
                ScrubThumbnailService.shared.request(identity: source.identity,
                                                     url: source.url,
                                                     time: source.duration * fraction) { image in
                    if let image { scrubThumbnail = image }
                }
            }
            scrubThumbWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
        }
    }

    /// 设计稿节点，坐标一律来自设计文件（画布 2:11 完整态 / 2:74 清屏态），勿凭目测调整。
    /// 分两组：清屏模式下「界面信息组」整体淡出；常驻控件（返回/集数/倍速/更多 +
    /// 右下角清屏/静音）与瞬态反馈（倍速/加载/错误/toast）保留。
    @ViewBuilder
    private var designOverlay: some View {
        ZStack(alignment: .topLeading) {
            // ── 界面信息组：清屏模式下整体淡出，只留纯画面 ────────────
            if !playback.isCleanScreen {
                Group {
                    // 剧集字幕（本地 HLS 无字幕轨时整块隐藏）
                    if let lines = episode.subtitleLines {
                        RoundedRectangle(cornerRadius: DWRadius.subtitle)
                            .fill(.black.opacity(0.32))
                            .designFrame(45, 396, 270, 52)
                            .allowsHitTesting(false)

                        Text(lines.0)
                            .font(DWFont.cn(15, .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .designFrame(127, 404, 130, 22)
                            .allowsHitTesting(false)

                        Text(lines.1)
                            .font(DWFont.cn(15, .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .designFrame(112, 426, 155, 22)
                            .allowsHitTesting(false)
                    }

                    // 右侧互动衬底（画布 2:207 90×190 @(300,520)，横向渐变 a0→0.52）
                    LinearGradient(
                        stops: [
                            .init(color: Color(hex: "#0F1212").opacity(0), location: 0),
                            .init(color: Color(hex: "#0F1212").opacity(0.52), location: 1)
                        ],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .designFrame(300, 520, 90, 190)
                    .allowsHitTesting(false)

                    // 右侧互动列（画布 2:106 44×150 @(328,545)，竖向 VERTICAL gap 32）
                    // 收藏在上、点赞在下；图标 26 + 5 间距 + 数值 10px
                    rightActionColumn
                        .designFrame(328, 545, 44, 150)

                    // 左下信息（画布 2:123 290×110 @(20,618)，竖向 VERTICAL gap 9）
                    bottomInfoBlock
                        .designFrame(20, 618, 290, 110, alignment: .topLeading)
                }
                .transition(.opacity)
            }

            // ── 进度 HUD：非清屏常驻；清屏换成底部细线（复用横屏 miniProgressTrack 的口径） ──
            if isEpisodeAvailable {
                if playback.isCleanScreen {
                    cleanScreenProgressLine
                } else {
                    progressHud
                }
            }

            // ── 顶部控件（返回/标题/倍速/更多）已抽离为 PlayerFeedView 的页面级悬浮
            //    条（2026-11-16 用户拍板：顶栏固定不随卡片滚，停稳换数据）——卡片不再
            //    渲染顶部行；清屏常驻语义由悬浮条继承

            // 播放/暂停大按钮（画布 19:57 56×56 @(167,392)）
            // 只在暂停时出现：播放中盖一个大三角会挡住画面（设计稿是静帧，故画了实心三角）
            if isEpisodeAvailable, isActive, !showPauseGlyph, playback.isReady {
                playButton
                    .designFrame(167, 392, 56, 56)
            }

            // ── 右下角：静音 / 清屏（2026-11-15 用户拍板：去掉「画面适配」，清屏占它原来的
            //    画布位、并沿用它的图标；静音向右靠近清屏，间距与原来三枚时的节奏一致）──
            // 清屏（画布 19:37 位 350，图标 = 原「画面适配」那个描边方 + 两枚角标）
            cleanScreenButton
                .designFrame(Self.cleanSlotX, 790, 24, 24)

            // 静音（放清屏左侧，间距 32）
            muteButton
                .designFrame(Self.muteSlotX, 790, 24, 24)

            // 选集胶囊（画布 2:130 326×38 r8，原 @(16,770)；2026-11-21 下移到 784
            // 与进度条拉开 18pt，按钮行同步下移 14 保持同一中线）
            // 清屏态画布 2:74 保留它（2:161）——清屏仍要知道「在看全多少集」
            //
            // 宽度不再写死（2026-11-15 用户要求「选集自动变长」）：右下角砍掉一枚按钮、
            // 静音右移到 318 后，胶囊一路延伸到静音钮左缘前 12 → 290（原 258）。
            // 按钮位改了这里会自动跟着变，别再填魔法数字。
            episodePill
                .designFrame(16, 784, Self.episodePillWidth, 38)

            // 长按倍速状态提示（瞬态反馈，清屏时保留）
            fastForwardCapsule
                .designFrame(95, 300, 200, 34)

            // 加载 / 错误态覆盖（仅当前页需要；瞬态功能反馈，清屏时保留）
            if isActive, let error = playback.loadError {
                loadErrorHint(error)
                    .designFrame(60, 370, 270, 90)
            } else if isActive, !playback.isReady {
                if isEpisodeAvailable {
                    // 800ms 内就绪的加载不显示转圈：预热命中的秒开路径应当无感（阈值依真机实测定）
                    if playback.isLoadingSlow {
                        loadingSpinner
                            .designFrame(180, 405, 30, 30)
                    }
                } else {
                    // 真实存在但未下载的集：不转圈、不假装能播
                    notDownloadedHint
                        .designFrame(60, 355, 270, 100)
                }
            }

            // 边界 toast：全局组件，本页只决定它落在设计稿的哪个位置
            ToastView(message: toastText)
                .designFrame(95, 350, 200, 36)
                .zIndex(20)
        }
    }

    /// 右侧互动列（画布 2:106）：收藏（星形）在上、点赞（心形）在下。
    /// 每组只有 26×26 描边图标（数值已按用户要求移除，只记本地状态不报数），整列 44 宽、两组间 32。
    private var rightActionColumn: some View {
        VStack(spacing: 32) {
            // 收藏
            Button {
                guard isActive else { return }
                playback.saved.toggle()
            } label: {
                OverlayStarGlyph(size: 26, color: savedTint)
                    .frame(width: 44, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.saved ? "取消收藏" : "收藏")

            // 点赞
            Button {
                guard isActive else { return }
                playback.liked.toggle()
            } label: {
                OverlayHeartGlyph(size: 26, color: likedTint)
                    .frame(width: 44, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.liked ? "取消点赞" : "点赞")
        }
        .frame(width: 44, height: 150, alignment: .top)
    }

    /// 左下信息（画布 2:123）：剧名 19px 衬线 → 可折叠简介 11px，gap 6。
    /// 2026-11-21 用户要求：删掉样张文案「从第1集开始看」/「热评」，换成真实简介，
    /// 默认两行，超出可展开（最多四行，仍落在 110pt 信息块内）。
    private var bottomInfoBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(episode.title)
                .font(DWFont.serif(19, .medium))
                .foregroundStyle(DWColor.overlayInk)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let intro = episode.caption ?? episode.tags, !intro.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(intro)
                        .font(DWFont.cn(11, .regular))
                        .foregroundStyle(DWColor.overlayInkSub)
                        .lineSpacing(3)
                        .lineLimit(introExpanded ? 4 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if intro.count > 32 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                introExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Text(introExpanded ? "收起" : "展开")
                                OverlayChevronGlyph(size: 8,
                                                    color: DWColor.overlayInkSub,
                                                    pointsUp: introExpanded)
                            }
                            .font(DWFont.cn(10, .medium))
                            .foregroundStyle(DWColor.overlayInkSub)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(introExpanded ? "收起简介" : "展开简介")
                    }
                }
            }
        }
        .frame(width: 290, alignment: .leading)
    }

    /// 清屏态细进度线：与横屏 `miniProgressTrack` 同口径（2pt、轨道 0.30、无圆点/时间 label），
    /// 底边贴播放器视图底边 `progressTrackBottomY`，seek 预览时跟随 `progressValue`。
    private var cleanScreenProgressLine: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(DWColor.overlayTrack.opacity(0.30))
            RoundedRectangle(cornerRadius: 1)
                .fill(DWColor.overlayTrack)
                .frame(width: 390 * progressValue, height: 2, alignment: .leading)
        }
        .frame(width: 390, height: 2, alignment: .leading)
        .designFrame(0, progressTrackBottomY - 2, 390, 2)
        .opacity(isActive && playback.isCleanScreen ? 1 : 0)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var progressHud: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(DWColor.overlayTrack.opacity(0.30))
                .designFrame(0, progressTrackBottomY - 2, 390, 2)
                .allowsHitTesting(false)

            RoundedRectangle(cornerRadius: 1)
                .fill(DWColor.overlayTrack)
                .designFrame(0, progressTrackBottomY - 2, 390 * progressValue, 2)
                .allowsHitTesting(false)

            // 朱砂当前点 8×8 r4：跟着已播段末端走（画布是 116 处，即 118/390 的进度位置）
            Circle()
                .fill(DWColor.overlayCinnabar)
                .frame(width: 8, height: 8)
                .position(x: 390 * progressValue, y: progressTrackBottomY - 1)
                .allowsHitTesting(false)

            // 时间行（2026-11-15 用户要求「播放时长与剧集长度移到进度条上部」）：
            // 画布 2:11 只有轨道与圆点，没有时间文字，这里按用户要求补在轨道上方——
            // 当前时间靠左缘 20、总时长靠右缘 370，与轨道两端对齐（原来贴在轨道下方，
            // 会被选集胶囊挤在 756…768 的窄缝里）
            Text(timeText)
                .font(DWFont.en(11, .medium))
                .foregroundStyle(DWColor.overlayInkSub)
                .designFrame(20, progressTrackBottomY - 20, 60, 14, alignment: .leading)
                .allowsHitTesting(false)

            Text(durationText)
                .font(DWFont.en(11, .medium))
                .foregroundStyle(DWColor.overlayInkSub)
                .designFrame(310, progressTrackBottomY - 20, 60, 14, alignment: .trailing)
                .allowsHitTesting(false)

            // 拖动预览气泡（2026-11-16 手势 A 档）：松手才 seek（行业全如此），
            // 拖动中把「这次会 seek 到哪」用目标时间气泡跟着进度位置走，
            // 落位与 iOS 系统播放器同型（气泡悬在进度目标点上方）。钳在 45…345
            // 防止贴边出屏；y 在时间行（731）上方留 4pt 空隙
            if isActive, playback.isReady, playback.scrubPreviewFraction != nil {
                Text(playback.scrubPreviewText)
                    .font(DWFont.en(11, .medium))
                    .foregroundStyle(DWColor.overlayInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .position(x: min(max(390 * progressValue, 45), 345), y: progressTrackBottomY - 39)
                    .allowsHitTesting(false)

                // 缩略图压在上方：120×68（16:9），底缘距气泡 4pt；还没生成出来就只显示气泡
                if let thumb = scrubThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 120, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.white.opacity(0.22), lineWidth: 0.5))
                        .position(x: min(max(390 * progressValue, 60), 330),
                                  y: progressTrackBottomY - 89)
                        .allowsHitTesting(false)
                }
            }
        }
        .opacity(isProgressVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.2), value: isProgressVisible)
    }

    // MARK: - 控件




    /// 播放/暂停大按钮（画布 19:57：56×56 实心白三角 27.7×26.4 @(13,14.8)）
    private var playButton: some View {
        Button {
            guard isActive else { return }
            playback.togglePlayback()
        } label: {
            ZStack {
                OverlayPlayGlyph(size: 27.7, color: .white)
                    .offset(x: 13 - (56 - 27.7) / 2)
            }
            .frame(width: 56, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
    }

    /// 清屏（用户要求放右下角）：2026-11-21 改为「箭头方向」表达状态——
    /// 未清屏两枚箭头相对（向内，进入清屏），清屏中箭头朝外（还原界面）；不再只靠变金。
    private var cleanScreenButton: some View {
        Button {
            guard isActive else { return }
            playback.isCleanScreen.toggle()
        } label: {
            OverlayCleanScreenGlyph(size: 24,
                                    color: .white,
                                    isCleanScreen: playback.isCleanScreen)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playback.isCleanScreen ? "退出清屏" : "清屏")
    }

    /// 静音（用户要求放清屏旁）：图标与全屏音量钮同一套几何（`OverlayVolumeGlyph`，无钮底），
    /// 静音态多一道白斜线——不再用素材 `ic_sound` + 金色斜线（2026-11-15 用户要求两处一致）
    private var muteButton: some View {
        Button {
            guard isActive else { return }
            playback.isMuted.toggle()
        } label: {
            OverlayVolumeGlyph(size: 44, muted: playback.isMuted, color: .white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playback.isMuted ? "取消静音" : "静音")
    }

    /// 选集胶囊（画布 2:130：326×38 r8 #22262A，SPACE_BETWEEN，pl/pr 16）
    /// 左：「选集 · 全 N 集 · 免费观看」12px Noto Serif SC；右：14×14 朝上 V 形
    private var episodePill: some View {
        Button {
            guard isActive else { return }
            print("PLAYER_DBG [CHECK] episode pill tap → open episode panel")
            onRequestEpisodePanel()
        } label: {
            HStack(spacing: 0) {
                Text("选集 · 全 \(episode.episodeTotal) 集 · 免费观看")
                    .font(DWFont.serif(12, .regular))
                    .foregroundStyle(DWColor.overlayInk)
                    .lineLimit(1)
                Spacer(minLength: 0)
                OverlayChevronGlyph(size: 14, color: DWColor.overlayInk, pointsUp: true)
            }
            .padding(.horizontal, 16)
            // 宽度与调用方的 designFrame 同源（`episodePillWidth`）：只有一处写死就会
            // 出现「外层给 290、内层还是 258，胶囊缩在框里」的错位（2026-11-15 实测踩到）
            .frame(width: Self.episodePillWidth, height: 38)
            .background(DWColor.overlayChip,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选集，共 \(episode.episodeTotal) 集")
    }

    /// 长按倍速提示（瞬态反馈，清屏时保留；位置由调用方决定）
    private var fastForwardCapsule: some View {
        HStack(spacing: 6) {
            Image(systemName: "forward.fill")
                .font(.system(size: 13, weight: .bold))
            Text("2× 倍速播放")
                .font(DWFont.cn(13, .semibold))
        }
        .foregroundStyle(DWColor.gold)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.black.opacity(0.55), in: Capsule())
        // isActive：isFastForwarding 是当前集的共享状态，邻卡不跟着显示 2x 胶囊
        .opacity(isActive && playback.isFastForwarding ? 1 : 0)
        .animation(.easeIn(duration: 0.1), value: playback.isFastForwarding)
        .allowsHitTesting(false)
    }

    /// 加载失败提示（瞬态反馈，清屏时保留）
    private func loadErrorHint(_ error: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(DWColor.gold)
            Text(error)
                .font(DWFont.cn(12))
                .foregroundStyle(DWColor.textBody)
                .multilineTextAlignment(.center)
        }
        .allowsHitTesting(false)
    }

    /// 加载转圈：800ms 内就绪的加载不显示（预热命中的秒开路径应当无感）
    private var loadingSpinner: some View {
        ProgressView()
            .tint(.white)
            .allowsHitTesting(false)
    }

    /// 未下载占位（真实存在但尚未下载的集：不转圈、不假装能播）
    private var notDownloadedHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.title2)
                .foregroundStyle(DWColor.textHint)
            Text("该集尚未下载")
                .font(DWFont.cn(13, .medium))
                .foregroundStyle(DWColor.textBody)
            Text("上下滑动浏览其他集")
                .font(DWFont.cn(11))
                .foregroundStyle(DWColor.textHint)
        }
        .allowsHitTesting(false)
    }
}

// Xcode 15+ / iOS 17+；旧版请改用 PreviewProvider。
// `DramaEpisode.designPreview` 只在 Debug 编译（#if DEBUG），预览块必须一起门控，
// 否则 Release 构建会因「no member designPreview」直接失败
#if DEBUG
#Preview("墨本 · 完整态（静态稿面）") {
    DramaPlayerView(
        episode: .designPreview,
        playback: DramaPlayerViewModel(playerService: PlaybackPlayerService()),
        isActive: false
    )
}
#endif
