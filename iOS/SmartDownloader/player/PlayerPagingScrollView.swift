import SwiftUI
import UIKit
import AVFoundation
import Combine

/// UIKit 原生纵向分页容器（ZFPlayer / 开源抖音实践）。
/// `UIScrollView.isPagingEnabled` 由 UIKit 独占 pan。
///
/// 卡片是 `PortraitPlayerCardView`（UIKit，2026-11-21 由 SwiftUI 迁入）：页面 frame 由本
/// 容器摆放，卡片内部全部 Auto Layout。卡片自己订阅共享 ViewModel，但**快照字段**
/// （当前页 / 是否可播 / toast）只在 `refreshCards` 时下发，任一变化都必须刷新——
/// 否则挂着 `opacity(isActive && isReady ? 1 : 0)` 的加载渐变不会退（播放器在播但画面
/// 不显示），toast 也不会收回（老 bug 根因）。
struct PlayerPagingScrollView: UIViewRepresentable {
    let slots: [PlayableEpisode]
    @Binding var currentSort: Int?
    let playback: DramaPlayerViewModel
    let vmCurrentSort: Int?
    /// 播放是否就绪：变化时需要刷新卡片 rootView
    let isReady: Bool
    /// 当前页 toast 文案：变化时同样需要刷新卡片（toast 按值下发）
    let activeToast: String?
    /// 未下载集的下载态指纹（sort:phase+百分比）：变化时刷新卡片，占位页的下载入口才跟手
    let downloadKey: String
    /// 左缘右滑返回（fullScreenCover 没有系统边缘返回，自己补）
    var onEdgeBack: () -> Void = {}
    /// 末页再往下滑一格（想看下一集但已无资源、翻不出去）——边界提示的触发点
    ///（用户拍板 2026-11-14：停稳末页不提示，滑出未果才提示）
    /// 左缘返回跟手位移（已退役 2026-11-16）：用户实评「播放器是从底部弹出来的，
    /// 不是从右向左的」——横向跟手与呈现轴错位，且工程量不值。恢复简单版：
    /// 拖过阈值立即触发 onEdgeBack（dismiss 走系统自带的下滑消失动画，方向正确）
    var onPullBeyondEnd: () -> Void = {}
    /// 造卡（每集一张，slots 变化时重建）
    let makeCard: (PlayableEpisode) -> PortraitPlayerCardView
    /// 造卡片的快照数据（当前页 / 可播 / toast），刷新时逐卡下发
    let cardModel: (PlayableEpisode) -> PortraitCardModel

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PagingScrollView {
        let scroll = PagingScrollView()
        scroll.isPagingEnabled = true
        scroll.showsVerticalScrollIndicator = false
        // 背景墨色（与加载渐变底 videoBottom/background 同色）：2026-11-16 起 surface
        // 只铺到选集区顶部（画面与选集区上下排布，见 updateSurfaceContainer），底部带
        // 靠这里垫墨，全屏宽、翻页连续；曾经 .clear 是因为 surface 铺满整页看不到它
        scroll.backgroundColor = UIColor(DWColor.background)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = context.coordinator
        scroll.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.layoutPages(in: scroll)
        }
        print("PLAYER_DBG [UIScroll] makeUIView paging=\(scroll.isPagingEnabled) interaction=\(scroll.isUserInteractionEnabled)")

        // 只挂「连续」手势：水平 seek 与左缘返回必须与系统分页 pan 共存，所以留在 UIKit 层。
        // 点按暂停 / 长按倍速是离散手势，挂在卡片自己身上（PortraitPlayerCardView）：
        // 卡片的 gestureRecognizer(_:shouldReceive:) 遇到 UIControl 直接拒绝，
        // 保证点按钮不连带暂停，不需要控件区判定表。
        let seekPan = UIPanGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.didSeekPan(_:)))
        seekPan.cancelsTouchesInView = false
        seekPan.delegate = context.coordinator
        scroll.addGestureRecognizer(seekPan)
        context.coordinator.seekPan = seekPan

        // 左缘右滑返回：fullScreenCover 不带系统边缘返回手势，自己补一个
        let edgePan = UIScreenEdgePanGestureRecognizer(target: context.coordinator,
                                                       action: #selector(Coordinator.didEdgePan(_:)))
        edgePan.edges = .left
        edgePan.cancelsTouchesInView = false
        edgePan.delegate = context.coordinator
        scroll.addGestureRecognizer(edgePan)
        context.coordinator.edgePan = edgePan
        print("PLAYER_DBG [CHECK] gestures installed count=\(scroll.gestureRecognizers?.count ?? 0)")

        // 视频承载容器（单例）：唯一视频子层宿主，z 序在全部卡片之下（卡片视频区透明），
        // frame 对位活跃卡（内容坐标）——滚动/翻页时视频随内容移动，卡片不再各自持有 surface。
        let surface = PlayerSurfaceUIView()
        surface.player = playback.player
        surface.videoGravity = Self.videoGravity(for: playback)
        surface.backgroundColor = .clear
        surface.isUserInteractionEnabled = false
        scroll.insertSubview(surface, at: 0)
        context.coordinator.surfaceView = surface
        // 首显机制：进页/切集时条带先藏（渐变盖着，用户不可见），ready 后延迟 150ms 淡入
        //（与卡片渐变淡出错开，消「渐变退了底下还是黑的、条带啪地出现」）
        surface.concealForReveal()
        // gravity 即时跟随片源方向：不等下一次 SwiftUI update——ready 翻转后首帧可能
        // 先于 update 提交渲染，fill→fit 跳变即「刚进竖屏画面抖一下」。
        // @Published 在赋值调用栈内同步发出，直接 sink 当场落 gravity，早于任何渲染提交
        //（注意用 sink 参数而不是读属性：@Published 发出时属性还是旧值）
        context.coordinator.gravityCancellable = playback.$videoIsLandscape
            .sink { [weak surface] landscape in
                surface?.videoGravity = landscape ? .resizeAspect : .resizeAspectFill
            }
        // 画面适配按钮（画布 19:37）：用户手动切了 自动/完整/铺满 时立即重落 gravity，
        // 与片源方向同一即时通道（不等 SwiftUI update，避免按钮点了画面不动）
        context.coordinator.fitModeCancellable = playback.$videoFitMode
            .sink { [weak surface, weak playback] _ in
                guard let playback else { return }
                surface?.videoGravity = playback.effectiveVideoGravity
            }
        // isReady 订阅：翻转 false（新一集开始）藏住条带；翻转 true（item ready）延迟 150ms
        // 淡入——与卡片渐变淡出错开，交叉过渡无黑屏空档（渐变退完前条带已在淡入）
        context.coordinator.readyCancellable = playback.$isReady
            .removeDuplicates()
            .sink { [weak surface, weak playback] ready in
                if ready {
                    surface?.scheduleVideoReveal()
                } else {
                    // 全屏时把切集冻帧一并递过去（无图走原路径）：全屏没有卡片渐变兜底
                    surface?.concealForReveal(freezeFrame: playback?.freezeFrameImage)
                }
            }
        // 冻帧兜底释放：加载失败/无资源时 VM 把 freezeFrameImage 置 nil（不会有 ready），
        // 冻帧不能继续盖着旧画面。非 nil 变化不在这里处理 —— 挂载由 isReady=false 那条链走
        context.coordinator.freezeCancellable = playback.$freezeFrameImage
            .removeDuplicates()
            .dropFirst()
            .sink { [weak surface] image in
                guard image == nil else { return }
                surface?.releaseFreezeFrame(reason: "cleared")
            }
        // 自动连播：单集播完 → FeedVM 置 autoAdvanceSort → 这里动画滚到下一页并把信号
        // 置回 nil。翻页后的 currentSort 回写靠 scrollViewDidEndScrollingAnimation → report
        // → scrollID → schedulePageSettle → pageSettled（预热池/autoplay 全复用既有管线）。
        // 用户触摸打断动画则走 didEndDragging 既有管线接管，本 sink 不再干预
        context.coordinator.autoAdvanceCancellable = playback.$autoAdvanceSort
            .removeDuplicates()
            .sink { [weak coordinator = context.coordinator, weak scroll] sort in
                guard let coordinator, let scroll, let sort else { return }
                print("PLAYER_DBG [CHECK] autoAdvance consume sort=\(sort)")
                coordinator.scrollToSort(sort, in: scroll, animated: true, reason: "autoAdvance")
                coordinator.parent.playback.autoAdvanceSort = nil
            }
        // 全屏控制器：订阅 isFullscreen，容器 transform 自转（锁竖屏下的全屏实现）
        context.coordinator.fullscreenController = PlayerFullscreenController(playback: playback, surface: surface)
        print("PLAYER_DBG [UIScroll] fullscreen controller installed surface=\(surface.bounds)")
        #if DEBUG
        // 冻帧样张（`-playerFreezePreview`）：全屏后手动挂一次冻帧，看它铺得对不对。
        // 模拟器无法点选集切集，只能定点验证这一层；6s 看门狗会自己放掉
        if PlayerPreviewFlags.enabled, PlayerPreviewFlags.freezePreview {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak surface, weak playback] in
                guard let surface, let playback else { return }
                let image = playback.debugFreezeSnapshot()
                print("PLAYER_DBG [Preview] freezePreview hold size=\(image?.size ?? .zero) fullscreen=\(playback.isFullscreen)")
                surface.holdFreezeFrame(image)
            }
        }
        #endif
        return scroll
    }

    func updateUIView(_ scroll: PagingScrollView, context: Context) {
        context.coordinator.parent = self
        print("PLAYER_DBG [CHECK] update binding=\(currentSort.map(String.init) ?? "nil") vm=\(vmCurrentSort.map(String.init) ?? "nil") isReady=\(isReady) slots=\(slots.count)")
        context.coordinator.rebuildIfNeeded(in: scroll)
        context.coordinator.refreshCardsIfNeeded()
        context.coordinator.applyStartOffsetIfNeeded(in: scroll)
        context.coordinator.updateSurfaceContainer(in: scroll)
    }

    static func dismantleUIView(_ uiView: PagingScrollView, coordinator: Coordinator) {
        // 播放页销毁：全屏容器挂在 keyWindow 上，必须显式还原，否则泄漏在 window 上
        print("PERF_DBG exit t=\(PERF.ms()) phase=pagingDismantle begin")
        // 兜底恢复系统 pan：手势若走异常路径（如视图被中途移除收不到结束回调）
        // 漏了 unlock，也不能把「系统 pan 被禁」带出本页面
        coordinator.unlockSystemPan(uiView, reason: "dismantle")
        coordinator.fullscreenController?.teardown()
        coordinator.gravityCancellable = nil
        coordinator.readyCancellable = nil
        coordinator.autoAdvanceCancellable = nil
        coordinator.freezeCancellable = nil
        coordinator.surfaceView?.stopRevealProbe(reason: "dismantle")
        print("PERF_DBG exit t=\(PERF.ms()) phase=pagingDismantle done")
    }

    /// 渲染 gravity：横屏片源完整显示（fit）、竖屏片源拉满（fill）。App 已锁竖屏，
    /// 不再随持屏方向切换（旧 fit↔fill 二值跳变即「中间条突变全屏」的根因）。
    /// presentationSize 未知（0×0）时 videoIsLandscape=false，按竖屏 fill 处理。
    /// 画面适配按钮（画布 19:37）的覆盖口径统一由 VM.effectiveVideoGravity 给。
    static func videoGravity(for playback: DramaPlayerViewModel) -> AVLayerVideoGravity {
        playback.effectiveVideoGravity
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: PlayerPagingScrollView
        var seekPan: UIPanGestureRecognizer?
        var edgePan: UIScreenEdgePanGestureRecognizer?
        private var builtSorts: [Int] = []
        private var cards: [Int: PortraitPlayerCardView] = [:]
        private var startApplied = false
        private var lastRefreshedSort: Int?
        private var lastRefreshedReady: Bool?
        private var lastRefreshedToast: String?
        /// 槽位可用性指纹（sort:isAvailable 列表）：播放中下载完成会把占位页变成可播卡，
        /// 但 currentSort/isReady/toast 都可能不变 —— 不跟踪这个维度，卡片永远不重绘（真机实证）
        private var lastRefreshedSlotsKey = ""
        private var lastRefreshedDownloadKey = ""
        private var lastLoggedY: CGFloat = -999
        /// 上次实际布局过的几何 key：几何没变时 layoutPages 幂等跳过（防布局回环）
        private var lastLaidSizeKey = ""
        /// 视频承载容器（唯一视频子层宿主），makeUIView 创建、z 序在卡片之下
        var surfaceView: PlayerSurfaceUIView?
        /// 全屏控制器（容器 transform 自转 + isFullscreen 订阅），随滚动层销毁时 teardown
        var fullscreenController: PlayerFullscreenController?
        /// 片源方向 → surface gravity 的即时订阅（不等 SwiftUI update，防 fill→fit 首帧跳变）
        var gravityCancellable: AnyCancellable?
        /// isReady → 视频条带延迟首显（与卡片渐变淡出错开，防黑屏空档/突现）
        var readyCancellable: AnyCancellable?
        /// 画面适配（自动/完整/铺满）→ 立即重落 videoGravity
        var fitModeCancellable: AnyCancellable?
        /// 自动连播：playback.autoAdvanceSort → 动画滚动到下一页（信号消费后置回 nil）
        var autoAdvanceCancellable: AnyCancellable?
        /// 切集冻帧被丢弃（加载失败/无资源）→ 立刻放掉冻帧层
        var freezeCancellable: AnyCancellable?
        private var lastPendingReason = ""
        private var lastLoggedSeek: Double = -1
        /// 本次拖拽的 scrub 基准进度（.began 时捕获当前播放进度；左缘起手为 nil = 不 seek）
        private var scrubBaseFraction: Double?
        /// 本次触摸是否真正进入过横向分支（.changed 的「水平主导 + dx>6」置位）：
        /// 抬手时用它判断这次触摸有没有成为过横向拖动，没有就走翻页兜底
        private var horizontalQualified = false
        /// 本次触摸是否已被「认领」为横滑（锁分页 pan + 置 seek 闸门）。
        /// 轴锁定后才认领：竖滑全程留给分页，页面跟手（Migu 同型：先接住、首位移锁轴）
        private var seekClaimed = false
        private var edgeBackFired = false
        /// 横向手势独占期间系统分页 pan 的锁定标志：幂等开关，防重复禁用/漏恢复
        ///（seekPan 与 edgePan 都会 lock，两者结束顺序不定，unlock 幂等保护）
        private var systemPanLocked = false

        init(_ parent: PlayerPagingScrollView) {
            self.parent = parent
        }

        // MARK: 离散手势

        // 点按暂停 / 长按倍速挂在卡片自己身上（PortraitPlayerCardView.installGestures），
        // 这里不再挂 UITapGestureRecognizer / UILongPressGestureRecognizer。

        // MARK: 系统 pan 独占（横滑上下晃动修复 2026-11-14）

        /// 横向手势（seekPan / edgePan）起手时独占本次触摸：禁用系统分页 pan。
        /// 根因：横滑时人手必有纵向分量，系统 pan 对纵向可滚方向启动阈值极低（几 pt），
        /// 一旦 begin 即锁纵向驱动 contentOffset —— 横滑全程页面跟着手的 y 分量上下晃
        ///（用户实报「每次左右滑动都会上下晃动」）；y 累计 >28% 屏高或松手 velocity.y>0.6
        /// 才会被 scrollViewWillEndDragging 判成翻页（2026-11-21 提高门槛）。纵向滑动不受影响：seekPan 被
        /// 方向过滤拒绝（shouldBegin），系统 pan 独占切集。「先起者独占本次触摸」
        /// 从 2x↔seek 延伸到 seek↔scroll（同一仲裁哲学）。恢复时机：横向手势
        /// 全部结束分支 + dismantle 兜底。
        private func lockSystemPan(in scroll: UIScrollView, reason: String) {
            guard !systemPanLocked else {
                print("PLAYER_DBG [CHECK] panLock SKIP reason=alreadyLocked by=\(reason)")
                return
            }
            systemPanLocked = true
            scroll.panGestureRecognizer.isEnabled = false
            // 系统 pan 启动阈值更低，常在 seekPan .began（~10pt）之前抢先 begin 并拖走
            // 纵向位移——禁用即 cancel 它，随后立即归位当前页，消掉起手瞬间的弹跳。
            // 归位目标用 currentSort 对应页而非 round(y/h)：滚动 delegate 已被禁，
            // round 出的页可能与实际活跃页不一致
            realignToCurrentPage(in: scroll)
            print("PLAYER_DBG [CHECK] panLock ON by=\(reason) y=\(Int(scroll.contentOffset.y))")
        }

        func unlockSystemPan(_ scroll: UIScrollView, reason: String) {
            guard systemPanLocked else { return }
            systemPanLocked = false
            scroll.panGestureRecognizer.isEnabled = true
            print("PLAYER_DBG [CHECK] panLock OFF by=\(reason) y=\(Int(scroll.contentOffset.y))")
        }

        /// 左缘右滑返回：拖过 50pt 即触发（不必等抬手），每次手势只触发一次。
        /// 2026-11-16 回退到简单版：跟手平移被否（呈现轴是纵向、退出动画本就是
        /// 系统下滑消失），阈值触发即退最直接
        @objc func didEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
            guard let view = pan.view else { return }
            switch pan.state {
            case .began:
                edgeBackFired = false
                // 左缘起手同样独占本次触摸：横滑返回期间系统 pan 的纵向响应同样会让页面上下晃
                if let scroll = view as? UIScrollView { lockSystemPan(in: scroll, reason: "edgePan") }
                print("PLAYER_DBG [CHECK] edgePan began")
            case .changed:
                guard !edgeBackFired else { return }
                let dx = pan.translation(in: view).x
                if dx > 50 {
                    edgeBackFired = true
                    print("PLAYER_DBG [CHECK] edgePan dx=\(Int(dx)) > 50 → back")
                    parent.onEdgeBack()
                }
            case .ended, .cancelled, .failed:
                // 结束分支必须恢复系统 pan：漏恢复 = 播放页永久无法滑动（泄漏 lock）
                if let scroll = view as? UIScrollView { unlockSystemPan(scroll, reason: "edgePan") }
            default: break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // seekPan / edgePan 都要能与系统滚动 pan 共存
            gestureRecognizer === seekPan || other === seekPan
                || gestureRecognizer === edgePan || other === edgePan
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // **一律放行**。Migu 同型做法：先接住每一次触摸，轴在第一个有效位移时锁，
            // 锁成横轴才接管 seek、锁成纵轴就整下留给分页。
            // 不能在这里按 translation 判方向——真机日志实证 `shouldBegin` 被调用时
            // translation 可能是 (0,0)，一旦拒绝，整次拖动被判死，抬手还会被当成单击
            //（`seekPan REJECT tx=0 ty=0` 紧接 `TAP → togglePlayback` → 误暂停，2026-11-21）。
            true
        }

        @objc func didSeekPan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view as? UIScrollView else { return }
            switch pan.state {
            case .began:
                // 只记录，不锁分页 pan、不置 seek 闸门：等第一个有效位移锁轴后再认领
                //（竖滑整下留给分页，页面才跟手；横滑锁轴后接管，页面不会再上下晃）
                horizontalQualified = false
                seekClaimed = false
                lastLoggedSeek = -1   // 每次手势独立节流，否则上个手势的尾值会吞掉本次 dx 日志
                // 左缘守卫必须用**触摸起点**：.began 上报的 location 已经右移了约 10pt，
                // 起点落在返回区（<30）的手势会漏判 → 先挂出 seek 预览、再被 edgePan 取消
                let here = pan.location(in: view)
                let t = pan.translation(in: view)
                let start = CGPoint(x: here.x - t.x, y: here.y - t.y)
                if start.x < PlayerTouchTuning.edgeGuard {
                    scrubBaseFraction = nil
                    print("PLAYER_DBG [CHECK] seekPan began start=(\(Int(start.x)),\(Int(start.y))) reason=leftEdgeGuard → no scrub")
                    return
                }
                // 基准固定在起手时刻的进度：延迟认领时映射仍从按下那刻算
                scrubBaseFraction = parent.playback.progress
                print("PLAYER_DBG [CHECK] seekPan began start=(\(Int(start.x)),\(Int(start.y))) tx=\(Int(t.x)) ty=\(Int(t.y)) scrubBase=\(String(format: "%.2f", scrubBaseFraction ?? 0))")
                // 手势闸门在 .began 就置位（Migu 的「pan require longPress to fail」等价物）：
                // 这次触摸只要移动过就不许再变成单击。认领（锁分页 pan）仍等锁轴——
                // 竖滑不锁分页，页面才跟手。闸门由 .ended 统一做收尾（commit/cancel 都会清）。
                parent.playback.beginSeekGesture()
                // 位移已经攒出来且横向主导（Migu 45°）→ 立即认领，手感与原来一致
                if abs(t.x) > 0, abs(t.x) > abs(t.y) {
                    claimSeek(in: view, tx: t.x, ty: t.y)
                } else if abs(t.y) > 6 {
                    print("PLAYER_DBG [CHECK] seekPan DEFER reason=vertical tx=\(Int(t.x)) ty=\(Int(t.y)) → pager keeps touch")
                }
            case .changed:
                let t = pan.translation(in: view)
                if !seekClaimed {
                    // 锁轴：按 Migu 的 45° 判角（|dx| > |dy|），够 6pt 就锁；否则整下留给分页。
                    // 锁轴之后不再改判：横滑中途带点纵向漂移也继续 seek，不会来回切轴。
                    guard scrubBaseFraction != nil,
                          abs(t.x) > PlayerTouchTuning.axisLockDistance,
                          abs(t.x) > abs(t.y) else { return }
                    claimSeek(in: view, tx: t.x, ty: t.y)
                }
                guard abs(t.x) > abs(t.y), abs(t.x) > PlayerTouchTuning.axisLockDistance else { return }
                horizontalQualified = true
                guard let base = scrubBaseFraction else { return }
                let fraction = min(max(base + PlayerGesturePolicy.scrubDelta(translationX: t.x, screenWidth: view.bounds.width), 0), 1)
                if abs(fraction - lastLoggedSeek) > 0.05 {
                    lastLoggedSeek = fraction
                    print("PLAYER_DBG [CHECK] seekPan dx=\(Int(t.x)) dy=\(Int(t.y)) fraction=\(String(format: "%.2f", fraction)) base=\(String(format: "%.2f", base))")
                }
                // 2026-11-16 手势 A 档：拖动中不实时 seek（行业全如此），只挂目标预览；
                // 松手才真正 seek（commitScrubThenEndGesture），拖动中目标时间由
                // HUD 上的气泡跟随（PortraitPlayerCardView 的进度 HUD）
                parent.playback.scrubPreview(fraction: fraction)
            case .ended, .cancelled, .failed:
                // 结束分支分两路（2026-11-16 手势 A 档）：.ended 提交暂存目标（seek 落稳
                // 后 flush 进度）；.cancelled/.failed 只丢弃不 seek（切集/来电打断）。
                // 旧注释「抬手不补 seek」对应的实时 seek 路线已退役——现在抬手恰恰
                // 是唯一一次 seek，且不再有「2x 抬手清 isFastForwarding → .ended 的
                // seek 穿过闸门」的竞态：2x 独占期间预览根本不置位（scrubPreview guard）。
                // 左缘返回的触摸（scrubBaseFraction=nil）由 edgePan 自己收尾，不补翻页。
                let claimed = seekClaimed
                let edgeOwned = scrubBaseFraction == nil
                let qualified = horizontalQualified
                let dy = pan.translation(in: view).y
                let vy = pan.velocity(in: view).y
                seekClaimed = false
                scrubBaseFraction = nil
                horizontalQualified = false
                // 收尾统一走 VM：.ended 提交（未认领就是 noPreview 跳过），
                // 两条路径都会清手势闸门并开 250ms 吞单击窗 —— 拖动抬手不会变成暂停。
                if pan.state == .ended {
                    parent.playback.commitScrubThenEndGesture()
                } else {
                    parent.playback.cancelScrubThenEndGesture()
                }
                if claimed { unlockSystemPan(view, reason: "seekPan") }
                // 翻页兜底（2026-11-21 真机日志）：seekPan 认领了这次触摸、随后全程没进入
                // 横向分支（.changed 方向过滤丢弃），而系统分页 pan 在 .began 已被禁用 →
                // 整次触摸既不 seek 也不翻页（日志：seekPan began → scrubCommit SKIP
                // reason=noPreview + willEndDragging vY=0.00 delta=0）。按竖向位移/速度补一次。
                if pan.state == .ended, claimed, !edgeOwned, !qualified {
                    turnPageByFallbackIfNeeded(dy: dy, vy: vy, in: view)
                }
            default: break
            }
        }

        /// 锁轴为横滑：此刻才独占本次触摸（禁分页 pan + 置 seek 闸门）。
        /// 放在锁轴之后而不是 `.began`，竖滑就永远不会被抢走（Migu 同型）。
        private func claimSeek(in view: UIScrollView, tx: CGFloat, ty: CGFloat) {
            guard !seekClaimed, scrubBaseFraction != nil else { return }
            seekClaimed = true
            lockSystemPan(in: view, reason: "seekPan")
            parent.playback.beginSeekGesture()
            print("PLAYER_DBG [CHECK] seekPan CLAIM tx=\(Int(tx)) ty=\(Int(ty))")
        }

        /// seekPan 认领但没成为横向拖动时的翻页兜底（2026-11-21 真机日志「偶尔滑不动」）。
        /// 阈值与 `scrollViewWillEndDragging` 同口径：位移 >28% 页高、速度 >600pt/s
        ///（delegate 的 velocity 单位是 pt/ms，0.6 ≈ 600pt/s）。方向按手指位移符号：
        /// UIKit pan 的 y 向下为正，手指上移（dy<0）= 翻下一页。
        private func turnPageByFallbackIfNeeded(dy: CGFloat, vy: CGFloat, in scroll: UIScrollView) {
            let height = scroll.bounds.height
            guard height > 0 else { return }
            guard abs(dy) > height * PlayerTouchTuning.pageTurnFraction
                    || abs(vy) > PlayerTouchTuning.pageTurnVelocity else {
                // 只记「确实拖了但没到门槛」的：太短的拖拽本来就该回弹，不打日志
                if abs(dy) > 40 || abs(vy) > 200 {
                    print("PLAYER_DBG [CHECK] pageTurnFallback SKIP reason=belowThreshold dy=\(Int(dy)) vy=\(Int(vy)) need=\(Int(height * 0.28))")
                }
                return
            }
            guard let current = parent.currentSort,
                  let index = parent.slots.firstIndex(where: { $0.sort == current }) else {
                print("PLAYER_DBG [CHECK] pageTurnFallback SKIP reason=noCurrent dy=\(Int(dy)) vy=\(Int(vy))")
                return
            }
            let forward = abs(dy) > 1 ? dy < 0 : vy < 0
            let next = index + (forward ? 1 : -1)
            guard next >= 0, next < parent.slots.count else {
                print("PLAYER_DBG [CHECK] pageTurnFallback BEYOND dy=\(Int(dy)) vy=\(Int(vy)) idx=\(index) slots=\(parent.slots.count) forward=\(forward)")
                if forward { parent.onPullBeyondEnd() }
                return
            }
            let sort = parent.slots[next].sort
            print("PLAYER_DBG [CHECK] pageTurnFallback dy=\(Int(dy)) vy=\(Int(vy)) idx=\(index)→\(next) sort=\(sort)")
            scrollToSort(sort, in: scroll, animated: true, reason: "seekPanFallback")
        }

        // MARK: 页面管理

        func refreshCardsIfNeeded() {
            let slotsKey = parent.slots.map { "\($0.sort):\($0.isAvailable ? 1 : 0)" }.joined(separator: ",")
            let changed = lastRefreshedSort != parent.currentSort
                || lastRefreshedReady != parent.isReady
                || lastRefreshedToast != parent.activeToast
                || lastRefreshedSlotsKey != slotsKey
                || lastRefreshedDownloadKey != parent.downloadKey
            guard !cards.isEmpty, changed else { return }
            lastRefreshedSort = parent.currentSort
            lastRefreshedReady = parent.isReady
            lastRefreshedToast = parent.activeToast
            lastRefreshedSlotsKey = slotsKey
            lastRefreshedDownloadKey = parent.downloadKey
            let current = parent.currentSort
            // 逐卡下发快照：UIKit 卡片是「复用」的，不再重建 hosting rootView
            for slot in parent.slots {
                cards[slot.sort]?.update(model: parent.cardModel(slot))
            }
            print("PLAYER_DBG [CHECK] refreshCards current=\(current.map(String.init) ?? "nil") isReady=\(parent.isReady) toast=\(parent.activeToast ?? "nil") activeCard=\(current.flatMap { cards[$0] } != nil)")
        }

        func rebuildIfNeeded(in scroll: PagingScrollView) {
            let sorts = parent.slots.map(\.sort)
            guard sorts != builtSorts else { return }
            builtSorts = sorts
            startApplied = false
            lastRefreshedSort = nil
            lastRefreshedReady = nil
            lastRefreshedToast = nil
            lastRefreshedSlotsKey = ""
            lastRefreshedDownloadKey = ""
            lastPendingReason = ""
            lastLaidSizeKey = ""   // 强制下方的 layoutPages 真正落 frame（新 host 还没排过）
            print("PLAYER_DBG [CHECK] rebuild sorts=\(sorts) count=\(sorts.count)")

            cards.values.forEach { $0.removeFromSuperview() }
            cards.removeAll()
            for slot in parent.slots {
                let card = parent.makeCard(slot)
                card.backgroundColor = .clear
                card.update(model: parent.cardModel(slot))
                scroll.addSubview(card)
                cards[slot.sort] = card
            }
            layoutPages(in: scroll)
        }

        func layoutPages(in scroll: PagingScrollView) {
            let width = scroll.bounds.width
            let height = scroll.bounds.height
            let sizeKey = "\(Int(width))x\(Int(height))x\(parent.slots.count)"
            let geometryChanged = sizeKey != lastLaidSizeKey
            guard width > 0, height > 0 else {
                if geometryChanged {
                    lastLaidSizeKey = sizeKey
                    print("PLAYER_DBG [CHECK] layout SKIPPED zero bounds=\(width)x\(height)")
                }
                return
            }
            // 几何没变就不重写：layoutSubviews 每个布局 pass 都进来，旧实现无条件重写全部
            // 页面 frame + contentSize——布局过程中改自身可滚动属性会再触发一轮布局，
            // 旋转后与 SwiftUI 桥接的布局回合互相踢（真机实证 bounds 在 402x874 ↔ 874x402
            // 每 ~2s 振荡）。幂等化斩断这条反馈腿。
            guard geometryChanged else { return }
            lastLaidSizeKey = sizeKey
            for (index, slot) in parent.slots.enumerated() {
                cards[slot.sort]?.frame =
                    CGRect(x: 0, y: CGFloat(index) * height, width: width, height: height)
            }
            scroll.contentSize = CGSize(width: width,
                                        height: height * CGFloat(parent.slots.count))
            let first = cards[parent.slots.first?.sort ?? -1]?.frame ?? .zero
            let last = cards[parent.slots.last?.sort ?? -1]?.frame ?? .zero
            print("PLAYER_DBG [CHECK] layout bounds=\(width)x\(height) contentSize=\(scroll.contentSize) firstFrame=\(first) lastFrame=\(last)")
            // 几何变化（App 已锁竖屏，正常只剩首次布局）后把当前页顶对齐视口兜底；
            // 一次性首屏定位仍走 applyStartOffsetIfNeeded。
            realignToCurrentPage(in: scroll)
            updateSurfaceContainer(in: scroll)
        }

        /// 视频容器对位活跃卡 + gravity 跟随片源方向（updateUIView 与几何变化后都会调）。
        /// 2026-11-16 布局改版：画面只铺到**选集胶囊顶部**（画布 y=770），底部带（70 画布
        /// 单位）独立墨色 —— 画面与选集区上下排布，不再铺到屏幕底（用户实报「画面底部拉到
        /// 屏幕底部」）。胶囊 y 在竖屏卡片画布里（`PortraitPlayerCardView.M`），胶囊挪位这里要跟。
        /// 画布纵向居中（scaleEffect 默认 center）：带顶屏幕 y = (页高−840×scale)/2 + 770×scale。
        /// 全屏不受影响：videoLayer 搬运的「视频显示带」基于 surface bounds，自动适配。
        func updateSurfaceContainer(in scroll: PagingScrollView) {
            guard let surface = surfaceView else { return }
            surface.videoGravity = PlayerPagingScrollView.videoGravity(for: parent.playback)
            let width = scroll.bounds.width
            let height = scroll.bounds.height
            guard width > 0, height > 0, let current = parent.currentSort,
                  let index = parent.slots.firstIndex(where: { $0.sort == current }) else { return }
            let frame = CGRect(x: 0, y: CGFloat(index) * height, width: width, height: Self.surfaceHeight(in: scroll))
            if surface.frame != frame {
                print("PLAYER_DBG [CHECK] surface frame → \(frame)")
                surface.frame = frame
            }
        }

    /// 画面区高度（页内）：选集胶囊顶部（画布 y=770）以上 + 画布纵向居中偏移。
    static func surfaceHeight(in scroll: UIScrollView) -> CGFloat {
        surfaceHeight(width: scroll.bounds.width, height: scroll.bounds.height)
    }

    /// 画面区高度（页内）：选集胶囊顶部（画布 y=770）以上 + 画布纵向居中偏移。
    /// 纯函数版供竖屏卡片的全屏入口定位共用（同口径，勿复制公式）
    static func surfaceHeight(width: CGFloat, height: CGFloat) -> CGFloat {
        guard width > 0, height > 0 else { return height }
        let scale = min(width / DWLayout.designWidth, height / DWLayout.designHeight)
        let canvasTop = (height - DWLayout.designHeight * scale) / 2
        return canvasTop + 770 * scale
    }

        /// 几何变化后把 currentSort 那一页同步顶对齐视口。
        /// 参数放宽为 UIScrollView：panLock 归位也从这里走（didSeekPan 手里只有 UIScrollView 类型）
        private func realignToCurrentPage(in scroll: UIScrollView) {
            guard let start = parent.currentSort,
                  let index = parent.slots.firstIndex(where: { $0.sort == start }) else {
                print("PLAYER_DBG [CHECK] realignOffset SKIP reason=noCurrentSort")
                return
            }
            let offset = CGFloat(index) * scroll.bounds.height
            let oldY = scroll.contentOffset.y
            guard abs(oldY - offset) > 1 else { return }
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            print("PLAYER_DBG [CHECK] realignOffset sort=\(start) y=\(Int(oldY))→\(Int(offset))")
        }

        /// 连播翻页：动画滚到目标 sort 对应页（页面 frame 已随 slots 布好，不等 SwiftUI update）。
        /// 结束回写由 scrollViewDidEndScrollingAnimation 接管——realign 的 animated=false
        /// 不触发那条 delegate，无串扰。
        func scrollToSort(_ sort: Int, in scroll: UIScrollView, animated: Bool, reason: String) {
            guard let index = parent.slots.firstIndex(where: { $0.sort == sort }) else {
                print("PLAYER_DBG [CHECK] scrollTo SKIP reason=noSlot sort=\(sort) by=\(reason)")
                return
            }
            let height = scroll.bounds.height
            guard height > 0 else {
                print("PLAYER_DBG [CHECK] scrollTo SKIP reason=zeroBounds sort=\(sort) by=\(reason)")
                return
            }
            let target = CGPoint(x: 0, y: CGFloat(index) * height)
            print("PLAYER_DBG [CHECK] scrollTo sort=\(sort) index=\(index) y=\(Int(target.y)) animated=\(animated) by=\(reason)")
            scroll.setContentOffset(target, animated: animated)
        }

        func applyStartOffsetIfNeeded(in scroll: PagingScrollView) {
            guard !startApplied else { return }
            var reason = ""
            if parent.currentSort == nil { reason = "currentSort=nil" }
            else if scroll.bounds.height <= 0 { reason = "boundsH=0" }
            else if scroll.contentSize.height < scroll.bounds.height { reason = "contentSize not ready" }
            guard reason.isEmpty else {
                if reason != lastPendingReason {
                    lastPendingReason = reason
                    print("PLAYER_DBG [CHECK] startOffset PENDING reason=\(reason)")
                }
                return
            }
            guard let start = parent.currentSort,
                  let index = parent.slots.firstIndex(where: { $0.sort == start }) else { return }
            startApplied = true
            let offset = CGFloat(index) * scroll.bounds.height
            print("PLAYER_DBG [CHECK] startOffset APPLY start=\(start) index=\(index) expectedY=\(Int(offset))")
            DispatchQueue.main.async {
                scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                let actual = scroll.contentOffset.y
                print("PLAYER_DBG [CHECK] startOffset APPLIED actualY=\(Int(actual)) expectedY=\(Int(offset)) → \(abs(actual - offset) < 2 ? "OK" : "FAIL")")
            }
        }

        // MARK: 滚动

        func scrollViewWillEndDragging(_ scrollView: UIScrollView,
                                       withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let height = scrollView.bounds.height
            guard height > 0 else { return }
            let currentIndex = Int(round(scrollView.contentOffset.y / height))
            let proposed = targetContentOffset.pointee.y
            let delta = proposed - CGFloat(currentIndex) * height
            var nextIndex = currentIndex
            // 2026-11-21 用户反馈「稍微向下就翻页」：提高起翻门槛（15% → 28%，
            // 速度 0.3 → 0.6），轻拖/手抖回弹，不轻易换集。
            // delegate 的 velocity 单位是 pt/ms（0.6 ≈ 600pt/s）
            let triggered = abs(delta) > height * PlayerTouchTuning.pageTurnFraction
                || abs(velocity.y) > PlayerTouchTuning.pageTurnVelocity / 1000
            if triggered {
                nextIndex = currentIndex + ((delta > 0 || velocity.y > 0) ? 1 : -1)
            }
            // 末页边界提示触发点（用户拍板 2026-11-14）：在末页滑动方向朝向下一集、
            // 且翻页判定成立（有位移/有速度），但目标页超出最后页——「想看下一集
            // 但已无资源，滑出未果」。此时才弹「已经到底了」，停稳末页本身不提示。
            // 轻拖不触发（triggered=false），回弹误触被 clamp 判定天然排除。
            if triggered, nextIndex > parent.slots.count - 1 {
                print("PLAYER_DBG [CHECK] pullBeyondEnd idx=\(currentIndex) delta=\(Int(delta)) vY=\(String(format: "%.2f", velocity.y)) slots=\(parent.slots.count)")
                parent.onPullBeyondEnd()
            }
            nextIndex = max(0, min(parent.slots.count - 1, nextIndex))
            let targetY = CGFloat(nextIndex) * height
            let overridden = abs(targetY - proposed) > 1
            print("PLAYER_DBG [CHECK] willEndDragging y=\(Int(scrollView.contentOffset.y)) proposed=\(Int(proposed)) vY=\(String(format: "%.2f", velocity.y)) delta=\(Int(delta)) currentIdx=\(currentIndex) nextIdx=\(nextIndex) triggered=\(triggered) override=\(overridden) targetY=\(Int(targetY))")
            if overridden { targetContentOffset.pointee.y = targetY }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let y = scrollView.contentOffset.y
            guard abs(y - lastLoggedY) > 100 else { return }
            lastLoggedY = y
            print("PLAYER_DBG [UIScroll] didScroll y=\(Int(y)) dragging=\(scrollView.isDragging) decel=\(scrollView.isDecelerating)")
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            let height = scrollView.bounds.height
            let y = scrollView.contentOffset.y
            let index = height > 0 ? Int(round(y / height)) : -1
            let aligned = height > 0 && abs(y - CGFloat(index) * height) < 2
            print("PLAYER_DBG [CHECK] endDecel y=\(Int(y)) index=\(index) aligned=\(aligned)")
            report(scrollView)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            print("PLAYER_DBG [CHECK] endDrag y=\(Int(scrollView.contentOffset.y)) willDecel=\(decelerate)")
            if !decelerate { report(scrollView) }
        }

        /// 程序化 setContentOffset(animated:) 的结束回调（animated=false 不触发，realign 无串扰）。
        /// 目前唯一来源是连播动画——用户拖拽走 endDragging/endDecelerating。
        /// 连播滚完必须回写 currentSort：否则 scrollID 不变、schedulePageSettle 不触发、
        /// 下一集永远不加载（连播管线复用的关键接点）
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            print("PLAYER_DBG [CHECK] endScrollingAnimation y=\(Int(scrollView.contentOffset.y))")
            report(scrollView)
        }

        private func report(_ scroll: UIScrollView) {
            guard scroll.bounds.height > 0 else {
                print("PLAYER_DBG [CHECK] report SKIPPED boundsH=0")
                return
            }
            let index = Int(round(scroll.contentOffset.y / scroll.bounds.height))
            guard index >= 0, index < parent.slots.count else {
                print("PLAYER_DBG [CHECK] report OUT_OF_RANGE index=\(index) slots=\(parent.slots.count)")
                return
            }
            let sort = parent.slots[index].sort
            print("PLAYER_DBG [CHECK] report index=\(index) → sort=\(sort) bindingBefore=\(parent.currentSort.map(String.init) ?? "nil") vm=\(parent.vmCurrentSort.map(String.init) ?? "nil")")
            parent.currentSort = sort
        }
    }
}

/// bounds 变化后重新排布每一页，避免 SwiftUI 首帧给不出尺寸
final class PagingScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
