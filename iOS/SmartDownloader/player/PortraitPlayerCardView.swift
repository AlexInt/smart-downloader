import PlayerCore
import UIKit
import AVFoundation
import Combine

/// 卡片数据快照（由分页容器在每次刷新时下发）。
///
/// `refreshKey` 是容器判断「要不要下发新快照」的唯一依据：模型含 `DramaEpisode`
/// （带元组，无法自动 Equatable），所以用紧凑指纹代替手写多个缓存键——漏键型 bug
/// （在播但画面不显示 / toast 收不回）就是旧实现 5 个键各写一遍的产物。
/// 播放态（进度 / 就绪 / 清屏 / 点赞…）不在这里，直接订阅共享的 `DramaPlayerViewModel`，
/// 与 SwiftUI 版 `@ObservedObject` 同源——`isActive` 只决定「这张卡读不读那套共享状态」。
struct PortraitCardModel {
    let episode: DramaEpisode
    let isActive: Bool
    let isEpisodeAvailable: Bool
    /// 边界 toast 文案：只有当前页有值（邻卡一律 nil）
    let toastText: String?
    /// 未下载集的下载入口状态（站点未开放时 `.unavailable`，不给入口）
    let download: PortraitDownloadState

    /// 变化指纹：只含会让卡片重绘的字段
    var refreshKey: String {
        let downloadKey: String
        switch download {
        case .unavailable: downloadKey = "u"
        case .available: downloadKey = "a"
        case .retry: downloadKey = "r"
        case .downloading(let progress): downloadKey = "d\(Int((progress * 100).rounded()))"
        }
        return "\(episode.episodeIndex)|\(episode.title)|\(isActive ? 1 : 0)|"
            + "\(isEpisodeAvailable ? 1 : 0)|\(toastText ?? "-")|\(downloadKey)"
    }
}

/// 竖屏播放卡片（UIKit 版，2026-11-21 由 `DramaPlayerView`(SwiftUI) 迁移）。
///
/// ## 布局纪律：Auto Layout + 整块画布 transform
/// - 所有节点都在 **390×840 设计画布** 内用 `NSLayoutConstraint` 定位（`pin(_:x:y:w:h:)`
///   把设计稿坐标翻译成 leading/top/width/height 约束），不再逐个 `.position()` 算中心点。
/// - 画布整体等比 contain：`layoutSubviews` 里算 `scale = min(w/390, h/840)`，
///   给画布挂 `CGAffineTransform`，画布自身仍由「宽 390 / 高 840 / 居中」三条约束定住。
///   Auto Layout 不认 transform，所以内部约束不受缩放影响。
/// - 唯一按屏高变的东西（上下压暗梯度高度、暖光直径、全屏入口纵向位置）改的是
///   **约束常量**，不是 frame；卡片自身 frame 由分页容器（UIScrollView）摆放。
///
/// ## 手势
/// 离散手势（点按暂停 / 长按 2x）在这张卡上；连续手势（横滑 seek / 左缘返回）仍在
/// `PlayerPagingScrollView` 的 UIKit 层。按钮优先：`gestureRecognizer(_:shouldReceive:)`
/// 遇到 `UIControl` 直接拒绝，保证点控件不连带暂停（SwiftUI 版靠深度优先解析）。
final class PortraitPlayerCardView: UIView, UIGestureRecognizerDelegate {

    // MARK: - 设计画布常量（画布 2:11 / 2:74）

    enum M {
        static let width: CGFloat = 390
        static let height: CGFloat = 840
        /// 播放器视图（视频画面区）底边 = 画布 y 770
        static let surfaceBottom: CGFloat = 770
        /// 进度轨道底边：比画面区底边高 4pt（轨道 764…766，贴播放器底部）
        static let trackBottom: CGFloat = 766
        /// 选集胶囊（2026-11-21 用户拍板「选集下移、进度条不变」：770 → 784）
        static let pillTop: CGFloat = 784
        static let pillHeight: CGFloat = 38
        static let pillInset: CGFloat = 16
        /// 右下角两枚按钮的画布位（左下角为图标原点，命中区 44 居中）
        static let muteSlotX: CGFloat = 318
        static let cleanSlotX: CGFloat = 350
        /// 选集胶囊宽度：一路延伸到静音钮左缘前 12（16…306 → 290）
        static var pillWidth: CGFloat { muteSlotX - 12 - pillInset }
    }

    // MARK: - 依赖

    private let playback: DramaPlayerViewModel
    private var model: PortraitCardModel?
    private var cancellables = Set<AnyCancellable>()
    private var refreshScheduled = false
    private var lastScrubFraction: Double?

    // MARK: - 视图层级

    /// 加载态渐变（未就绪时盖住视频区）
    private let loadingLayer = UIView()
    private let loadingGradient = GradientView()
    private let glowView = GradientView()
    /// 上下压暗（画布 2:75 / 2:76；清屏 2:77 / 2:78 变浅变窄）
    private let topScrim = GradientView()
    private let bottomScrim = GradientView()
    /// 390×840 设计画布（整块 transform 缩放）
    private let canvas = UIView()
    /// 「界面信息组」：清屏时整体淡出（字幕 / 互动衬底 / 互动列 / 左下信息）
    private let infoGroup = UIView()
    /// 进度 HUD（清屏态只保留轨道与已播段）
    private let hud = UIView()

    private let subtitlePlate = UIView()
    private let subtitleTop = UILabel()
    private let subtitleBottom = UILabel()
    private let actionScrim = GradientView()
    private let saveGlyph = PortraitActionGlyphs.star()
    private let likeGlyph = PortraitActionGlyphs.heart()
    private let saveButton = UIButton(type: .custom)
    private let likeButton = UIButton(type: .custom)
    private let infoTitle = UILabel()
    private let introLabel = UILabel()
    private let introToggle = PortraitIntroToggleControl()

    private let trackBg = UIView()
    private let trackFill = UIView()
    private let dot = UIView()
    private let timeLabel = UILabel()
    private let durationLabel = UILabel()
    private let previewBubble = UIView()
    private let previewBubbleLabel = UILabel()
    private let previewThumb = UIImageView()

    private let playButton = UIButton(type: .custom)
    private let playGlyph = PortraitPlayGlyphView()
    private let cleanButton = UIButton(type: .custom)
    private let cleanGlyph = PortraitCleanScreenGlyphView()
    private let muteButton = UIButton(type: .custom)
    private let muteGlyph = PortraitVolumeGlyphView()
    private let pillButton = UIButton(type: .custom)
    private let pillLabel = UILabel()
    private let pillChevron = PortraitChevronGlyphView()

    private let ffSlot = UIView()
    private let ffCapsule = UIView()
    private let ffLabel = UILabel()

    private let errorStack = UIStackView()
    private let errorLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let notDownloadedStack = UIStackView()
    private let notDownloadedHint = UILabel()
    /// 占位页「下载本集 / 重新下载」（2026-11-21 用户要求：能拉到资源就给出可点的下载入口）
    private let downloadButton = UIButton(type: .system)
    private let downloadProgressLabel = UILabel()

    private let toastSlot = UIView()
    private let toastCapsule = UIView()
    private let toastLabel = UILabel()

    /// 全屏入口（横屏片源时画面正下方，屏幕坐标——画布之外）
    private let fullscreenEntry = UIButton(type: .custom)

    // MARK: - 动态约束（改常量，不改 frame）

    private var fillWidth: NSLayoutConstraint!
    private var dotCenterX: NSLayoutConstraint!
    private var bubbleCenterX: NSLayoutConstraint!
    private var thumbCenterX: NSLayoutConstraint!
    private var topScrimHeight: NSLayoutConstraint!
    private var bottomScrimHeight: NSLayoutConstraint!
    private var glowSide: NSLayoutConstraint!
    private var fullscreenTop: NSLayoutConstraint!

    // MARK: - 状态

    private var canvasScale: CGFloat = 1
    private var lastLaidSize = CGSize.zero
    private var longPressOwnedTouch = false
    private var introExpanded = false
    private var scrubThumbnail: UIImage?
    private var scrubThumbWork: DispatchWorkItem?

    /// 打开选集面板（意图上报给页面层，卡片不自己承载面板）
    var onRequestEpisodePanel: () -> Void = {}
    /// 占位页点「下载本集」：入队/失败提示由 ViewModel 负责（卡片不碰下载管线）
    var onRequestDownload: () -> Void = {}

    // MARK: - 初始化

    init(playback: DramaPlayerViewModel) {
        self.playback = playback
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = true
        buildHierarchy()
        installGestures()
        observePlayback()
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    // MARK: - 数据注入

    func update(model: PortraitCardModel) {
        self.model = model
        let episode = model.episode
        applyEpisodeTexts(episode)
        refreshUI()
    }

    // MARK: - 层级与约束

    private func buildHierarchy() {
        // ① 加载态（渐变 + 暖光）
        loadingLayer.isUserInteractionEnabled = false
        addSubview(loadingLayer)
        loadingLayer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            loadingLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            loadingLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            loadingLayer.topAnchor.constraint(equalTo: topAnchor),
            loadingLayer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        loadingGradient.gradientLayer.colors = [DWUIColor.videoTop.cgColor,
                                                DWUIColor.videoMid.cgColor,
                                                DWUIColor.videoBottom.cgColor]
        loadingGradient.gradientLayer.locations = [0, 0.5, 1]
        loadingGradient.gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        loadingGradient.gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        loadingLayer.addSubview(loadingGradient)
        loadingGradient.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            loadingGradient.leadingAnchor.constraint(equalTo: loadingLayer.leadingAnchor),
            loadingGradient.trailingAnchor.constraint(equalTo: loadingLayer.trailingAnchor),
            loadingGradient.topAnchor.constraint(equalTo: loadingLayer.topAnchor),
            loadingGradient.bottomAnchor.constraint(equalTo: loadingLayer.bottomAnchor),
        ])
        // 暖光：径向渐变方块，边长 350×scale（layoutSubviews 里更新常量），屏幕居中
        glowView.gradientLayer.type = .radial
        glowView.gradientLayer.colors = [DWUIColor.glowCenter.withAlphaComponent(0.22).cgColor,
                                          DWUIColor.glowEdge.withAlphaComponent(0).cgColor]
        // 径向渐变的 start/end 两个点决定椭圆两轴半径：必须各差 0.5（0.5,0.5 → 1,1），
        // 只用 x 方向差（1,0.5）会让 y 轴半径退化为 0 —— 实测渲染成一块实色褐斑而不是柔和光圈
        glowView.gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowView.gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        glowView.isUserInteractionEnabled = false
        loadingLayer.addSubview(glowView)
        glowView.translatesAutoresizingMaskIntoConstraints = false
        glowSide = glowView.widthAnchor.constraint(equalToConstant: 350)
        NSLayoutConstraint.activate([
            glowSide,
            glowView.heightAnchor.constraint(equalTo: glowView.widthAnchor),
            glowView.centerXAnchor.constraint(equalTo: loadingLayer.centerXAnchor),
        ])
        // 暖光圆心 = 屏幕正中（SwiftUI 版 RadialGradient 放在「高 45% 屏高、居中」的
        // frame 里，frame 自身是居中的 → 圆心在 50% 屏高，不是 22.5%）。
        // 2026-11-22 修正：曾误用 centerY multiplier 0.45，把暖光挪到屏幕上方，
        // 加载态顶部出现一块棕色（用户实报）
        glowView.centerYAnchor.constraint(equalTo: loadingLayer.centerYAnchor).isActive = true

        // ② 上下压暗
        topScrim.gradientLayer.colors = [UIColor.black.withAlphaComponent(0.78).cgColor,
                                          UIColor.clear.cgColor]
        topScrim.gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        topScrim.gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        topScrim.isUserInteractionEnabled = false
        bottomScrim.gradientLayer.colors = [UIColor.clear.cgColor,
                                             UIColor.black.withAlphaComponent(0.86).cgColor]
        bottomScrim.gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        bottomScrim.gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        bottomScrim.isUserInteractionEnabled = false
        for scrim in [topScrim, bottomScrim] {
            addSubview(scrim)
            scrim.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                scrim.leadingAnchor.constraint(equalTo: leadingAnchor),
                scrim.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        topScrimHeight = topScrim.heightAnchor.constraint(equalToConstant: 1)
        bottomScrimHeight = bottomScrim.heightAnchor.constraint(equalToConstant: 1)
        NSLayoutConstraint.activate([
            topScrim.topAnchor.constraint(equalTo: topAnchor),
            topScrimHeight,
            bottomScrim.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomScrimHeight,
        ])

        // ③ 设计画布（390×840 居中，内部全部 Auto Layout）
        addSubview(canvas)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            canvas.widthAnchor.constraint(equalToConstant: M.width),
            canvas.heightAnchor.constraint(equalToConstant: M.height),
            canvas.centerXAnchor.constraint(equalTo: centerXAnchor),
            canvas.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        buildInfoGroup()
        buildProgressHUD()
        buildControls()
        buildTransientFeedback()
        buildFullscreenEntry()
    }

    /// 设计稿坐标 → 约束（唯一的「坐标翻译」入口；Auto Layout 常量仍是画布值）
    @discardableResult
    private func pin(_ view: UIView,
                     x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                     in host: UIView? = nil) -> [NSLayoutConstraint] {
        let host = host ?? canvas
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let constraints = [
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: x),
            view.topAnchor.constraint(equalTo: host.topAnchor, constant: y),
            view.widthAnchor.constraint(equalToConstant: w),
            view.heightAnchor.constraint(equalToConstant: h),
        ]
        NSLayoutConstraint.activate(constraints)
        return constraints
    }

    // MARK: 界面信息组

    private func buildInfoGroup() {
        canvas.addSubview(infoGroup)
        infoGroup.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            infoGroup.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            infoGroup.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            infoGroup.topAnchor.constraint(equalTo: canvas.topAnchor),
            infoGroup.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])

        // 剧集字幕（本地 HLS 无字幕轨时整块隐藏）
        subtitlePlate.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        subtitlePlate.layer.cornerRadius = DWRadius.subtitle
        subtitlePlate.isUserInteractionEnabled = false
        pin(subtitlePlate, x: 45, y: 396, w: 270, h: 52, in: infoGroup)

        for (label, frame) in [(subtitleTop, CGRect(x: 127, y: 404, width: 130, height: 22)),
                               (subtitleBottom, CGRect(x: 112, y: 426, width: 155, height: 22))] {
            label.font = DWFont.uiCN(15, .semibold)
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 1
            pin(label, x: frame.minX, y: frame.minY, w: frame.width, h: frame.height, in: infoGroup)
        }

        // 右侧互动衬底（画布 2:207 90×190 @(300,520)，横向 a0 → a0.52）
        actionScrim.gradientLayer.colors = [DWUIColor.overlayActionScrim.withAlphaComponent(0).cgColor,
                                            DWUIColor.overlayActionScrim.withAlphaComponent(0.52).cgColor]
        actionScrim.gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        actionScrim.gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        actionScrim.isUserInteractionEnabled = false
        pin(actionScrim, x: 300, y: 520, w: 90, h: 190, in: infoGroup)

        // 右侧互动列（画布 2:106：44×150 @(328,545)，两组 44×26，间距 32）
        saveButton.isUserInteractionEnabled = true
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        saveButton.addSubview(saveGlyph)
        saveGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            saveGlyph.centerXAnchor.constraint(equalTo: saveButton.centerXAnchor),
            saveGlyph.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            saveGlyph.widthAnchor.constraint(equalToConstant: 26),
            saveGlyph.heightAnchor.constraint(equalToConstant: 26),
        ])
        pin(saveButton, x: 328, y: 545, w: 44, h: 26, in: infoGroup)

        likeButton.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        likeButton.addSubview(likeGlyph)
        likeGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            likeGlyph.centerXAnchor.constraint(equalTo: likeButton.centerXAnchor),
            likeGlyph.centerYAnchor.constraint(equalTo: likeButton.centerYAnchor),
            likeGlyph.widthAnchor.constraint(equalToConstant: 26),
            likeGlyph.heightAnchor.constraint(equalToConstant: 26),
        ])
        pin(likeButton, x: 328, y: 545 + 26 + 32, w: 44, h: 26, in: infoGroup)

        // 左下信息（画布 2:123 @(20,618) 宽 290）：剧名 19 衬线 → 简介 11（默认两行，可展开）
        infoTitle.font = DWFont.uiSerif(19, .medium)
        infoTitle.textColor = DWUIColor.overlayInk
        infoTitle.numberOfLines = 1
        // 高度交给 intrinsic（= 行高）：写死 26 会让 UILabel 垂直居中，正文比设计稿低 2pt，
        // 展开按钮也跟着整体下移（2026-11-21 与 SwiftUI 版逐像素比对实测）
        infoGroup.addSubview(infoTitle)
        infoTitle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            infoTitle.leadingAnchor.constraint(equalTo: infoGroup.leadingAnchor, constant: 20),
            infoTitle.topAnchor.constraint(equalTo: infoGroup.topAnchor, constant: 618),
            infoTitle.widthAnchor.constraint(equalToConstant: 290),
        ])

        // 简介不写死高度：intrinsic 由 numberOfLines + 行距决定，展开/收起自然撑开
        introLabel.font = DWFont.uiCN(11, .regular)
        introLabel.textColor = DWUIColor.overlayInkSub
        introLabel.numberOfLines = 2
        infoGroup.addSubview(introLabel)
        introLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            introLabel.leadingAnchor.constraint(equalTo: infoGroup.leadingAnchor, constant: 20),
            introLabel.topAnchor.constraint(equalTo: infoTitle.bottomAnchor, constant: 6),
            introLabel.widthAnchor.constraint(equalToConstant: 290),
        ])

        introToggle.addTarget(self, action: #selector(introToggleTapped), for: .touchUpInside)
        infoGroup.addSubview(introToggle)
        introToggle.translatesAutoresizingMaskIntoConstraints = false
        // 宽度由「文案 + 2 + 箭头」自己撑开（写死 60 会让箭头飘到右边，与 SwiftUI 版 HStack(spacing:2) 不符）
        NSLayoutConstraint.activate([
            introToggle.leadingAnchor.constraint(equalTo: infoGroup.leadingAnchor, constant: 20),
            introToggle.topAnchor.constraint(equalTo: introLabel.bottomAnchor, constant: 4),
            introToggle.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    // MARK: 进度 HUD

    private func buildProgressHUD() {
        canvas.addSubview(hud)
        hud.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hud.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            hud.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            hud.topAnchor.constraint(equalTo: canvas.topAnchor),
            hud.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])
        hud.isUserInteractionEnabled = false

        trackBg.backgroundColor = DWUIColor.overlayTrack.withAlphaComponent(0.30)
        trackBg.layer.cornerRadius = 1
        pin(trackBg, x: 0, y: M.trackBottom - 2, w: M.width, h: 2, in: hud)

        trackFill.backgroundColor = DWUIColor.overlayTrack
        trackFill.layer.cornerRadius = 1
        hud.addSubview(trackFill)
        trackFill.translatesAutoresizingMaskIntoConstraints = false
        fillWidth = trackFill.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            trackFill.leadingAnchor.constraint(equalTo: hud.leadingAnchor),
            trackFill.topAnchor.constraint(equalTo: hud.topAnchor, constant: M.trackBottom - 2),
            trackFill.heightAnchor.constraint(equalToConstant: 2),
            fillWidth,
        ])

        dot.backgroundColor = DWUIColor.overlayCinnabar
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        hud.addSubview(dot)
        dotCenterX = dot.centerXAnchor.constraint(equalTo: hud.leadingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            dotCenterX,
            dot.centerYAnchor.constraint(equalTo: hud.topAnchor, constant: M.trackBottom - 1),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])

        // 时间行：当前时间靠左缘 20、总时长靠右缘 370（轨道上方 20）
        for (label, x, align) in [(timeLabel, CGFloat(20), NSTextAlignment.left),
                                  (durationLabel, CGFloat(310), NSTextAlignment.right)] {
            label.font = DWFont.uiEN(11, .medium)
            label.textColor = DWUIColor.overlayInkSub
            label.textAlignment = align
            pin(label, x: x, y: M.trackBottom - 20, w: 60, h: 14, in: hud)
        }

        // 拖动预览气泡（悬在目标点上方，钳在 45…345 防出屏）
        previewBubble.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        previewBubble.layer.cornerRadius = 11
        previewBubble.isHidden = true
        previewBubble.translatesAutoresizingMaskIntoConstraints = false
        hud.addSubview(previewBubble)
        previewBubbleLabel.font = DWFont.uiEN(11, .medium)
        previewBubbleLabel.textColor = DWUIColor.overlayInk
        previewBubble.addSubview(previewBubbleLabel)
        previewBubbleLabel.translatesAutoresizingMaskIntoConstraints = false
        bubbleCenterX = previewBubble.centerXAnchor.constraint(equalTo: hud.leadingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            bubbleCenterX,
            previewBubble.centerYAnchor.constraint(equalTo: hud.topAnchor, constant: M.trackBottom - 39),
            previewBubbleLabel.leadingAnchor.constraint(equalTo: previewBubble.leadingAnchor, constant: 10),
            previewBubbleLabel.trailingAnchor.constraint(equalTo: previewBubble.trailingAnchor, constant: -10),
            previewBubbleLabel.topAnchor.constraint(equalTo: previewBubble.topAnchor, constant: 5),
            previewBubbleLabel.bottomAnchor.constraint(equalTo: previewBubble.bottomAnchor, constant: -5),
        ])

        // 拖动预览缩略图（120×68，底缘距气泡 4pt）
        previewThumb.contentMode = .scaleAspectFill
        previewThumb.clipsToBounds = true
        previewThumb.layer.cornerRadius = 4
        previewThumb.layer.borderWidth = 0.5
        previewThumb.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        previewThumb.isHidden = true
        previewThumb.translatesAutoresizingMaskIntoConstraints = false
        hud.addSubview(previewThumb)
        thumbCenterX = previewThumb.centerXAnchor.constraint(equalTo: hud.leadingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            thumbCenterX,
            previewThumb.centerYAnchor.constraint(equalTo: hud.topAnchor, constant: M.trackBottom - 89),
            previewThumb.widthAnchor.constraint(equalToConstant: 120),
            previewThumb.heightAnchor.constraint(equalToConstant: 68),
        ])
    }

    // MARK: 常驻控件

    private func buildControls() {
        // 播放/暂停大按钮（画布 19:57：56×56 容器，三角 27.7×26.36 @(13,14.82)）
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        playButton.isHidden = true
        pin(playButton, x: 167, y: 392, w: 56, h: 56)
        playButton.addSubview(playGlyph)
        playGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            playGlyph.leadingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: 13),
            playGlyph.topAnchor.constraint(equalTo: playButton.topAnchor, constant: 14.82),
            playGlyph.widthAnchor.constraint(equalToConstant: 27.7),
            playGlyph.heightAnchor.constraint(equalToConstant: 26.3636),
        ])

        // 清屏（画布 19:37 位 350；命中区 44 居中于图标）
        cleanButton.addTarget(self, action: #selector(cleanTapped), for: .touchUpInside)
        pin(cleanButton, x: M.cleanSlotX - 10, y: 790 - 10, w: 44, h: 44)
        cleanButton.addSubview(cleanGlyph)
        cleanGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cleanGlyph.centerXAnchor.constraint(equalTo: cleanButton.centerXAnchor),
            cleanGlyph.centerYAnchor.constraint(equalTo: cleanButton.centerYAnchor),
            cleanGlyph.widthAnchor.constraint(equalToConstant: 24),
            cleanGlyph.heightAnchor.constraint(equalToConstant: 24),
        ])

        // 静音（放清屏左侧，间距 32；无钮底）
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
        pin(muteButton, x: M.muteSlotX - 10, y: 790 - 10, w: 44, h: 44)
        muteButton.addSubview(muteGlyph)
        muteGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            muteGlyph.centerXAnchor.constraint(equalTo: muteButton.centerXAnchor),
            muteGlyph.centerYAnchor.constraint(equalTo: muteButton.centerYAnchor),
            muteGlyph.widthAnchor.constraint(equalToConstant: 44),
            muteGlyph.heightAnchor.constraint(equalToConstant: 44),
        ])

        // 选集胶囊（画布 2:130：326×38 r8 #22262A，pl/pr 16）
        pillButton.addTarget(self, action: #selector(pillTapped), for: .touchUpInside)
        pin(pillButton, x: 16, y: M.pillTop, w: M.pillWidth, h: M.pillHeight)
        pillButton.layer.cornerRadius = 8
        pillButton.backgroundColor = DWUIColor.overlayChip
        pillButton.contentHorizontalAlignment = .fill
        pillLabel.font = DWFont.uiSerif(12, .regular)
        pillLabel.textColor = DWUIColor.overlayInk
        pillLabel.numberOfLines = 1
        pillButton.addSubview(pillLabel)
        pillLabel.isUserInteractionEnabled = false
        pillLabel.translatesAutoresizingMaskIntoConstraints = false
        pillChevron.tintColor = DWUIColor.overlayInk
        pillChevron.pointsUp = true
        pillChevron.isUserInteractionEnabled = false
        pillButton.addSubview(pillChevron)
        pillChevron.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pillLabel.leadingAnchor.constraint(equalTo: pillButton.leadingAnchor, constant: 16),
            pillLabel.centerYAnchor.constraint(equalTo: pillButton.centerYAnchor),
            pillChevron.trailingAnchor.constraint(equalTo: pillButton.trailingAnchor, constant: -16),
            pillChevron.centerYAnchor.constraint(equalTo: pillButton.centerYAnchor),
            pillChevron.widthAnchor.constraint(equalToConstant: 14),
            pillChevron.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    // MARK: 瞬态反馈（清屏时保留）

    private func buildTransientFeedback() {
        // 长按 2x 提示（画布 @95,300 槽 200×34，胶囊包内容）
        pin(ffSlot, x: 95, y: 300, w: 200, h: 34)
        ffSlot.isUserInteractionEnabled = false
        ffCapsule.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        ffCapsule.layer.cornerRadius = 17
        ffSlot.addSubview(ffCapsule)
        ffCapsule.translatesAutoresizingMaskIntoConstraints = false
        let ffIcon = UIImageView(image: UIImage(systemName: "forward.fill"))
        ffIcon.tintColor = DWUIColor.overlayGold
        ffIcon.contentMode = .scaleAspectFit
        ffIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        ffIcon.translatesAutoresizingMaskIntoConstraints = false
        ffCapsule.addSubview(ffIcon)
        ffLabel.text = "2× 倍速播放"
        ffLabel.font = DWFont.uiCN(13, .semibold)
        ffLabel.textColor = DWUIColor.overlayGold
        ffLabel.translatesAutoresizingMaskIntoConstraints = false
        ffCapsule.addSubview(ffLabel)
        NSLayoutConstraint.activate([
            ffCapsule.centerXAnchor.constraint(equalTo: ffSlot.centerXAnchor),
            ffCapsule.centerYAnchor.constraint(equalTo: ffSlot.centerYAnchor),
            ffIcon.leadingAnchor.constraint(equalTo: ffCapsule.leadingAnchor, constant: 14),
            ffIcon.centerYAnchor.constraint(equalTo: ffCapsule.centerYAnchor),
            ffIcon.widthAnchor.constraint(equalToConstant: 13),
            ffIcon.heightAnchor.constraint(equalToConstant: 13),
            ffLabel.leadingAnchor.constraint(equalTo: ffIcon.trailingAnchor, constant: 6),
            ffLabel.trailingAnchor.constraint(equalTo: ffCapsule.trailingAnchor, constant: -14),
            ffLabel.topAnchor.constraint(equalTo: ffCapsule.topAnchor, constant: 8),
            ffLabel.bottomAnchor.constraint(equalTo: ffCapsule.bottomAnchor, constant: -8),
        ])
        ffSlot.alpha = 0

        // 加载失败
        errorLabel.font = DWFont.uiCN(12)
        errorLabel.textColor = DWUIColor.textBody
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        let triIcon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
        triIcon.tintColor = DWUIColor.overlayGold
        triIcon.contentMode = .scaleAspectFit
        triIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        errorStack.axis = .vertical
        errorStack.alignment = .center
        errorStack.spacing = 10
        errorStack.addArrangedSubview(triIcon)
        errorStack.addArrangedSubview(errorLabel)
        errorStack.isUserInteractionEnabled = false
        errorStack.isHidden = true
        pin(errorStack, x: 60, y: 370, w: 270, h: 90)

        // 慢加载转圈（800ms 内就绪不显示）
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.isHidden = true
        pin(spinner, x: 180, y: 405, w: 30, h: 30)

        // 未下载占位
        let downIcon = UIImageView(image: UIImage(systemName: "arrow.down.circle"))
        downIcon.tintColor = DWUIColor.textHint
        downIcon.contentMode = .scaleAspectFit
        downIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        let notDownloadedTitle = UILabel()
        notDownloadedTitle.text = "该集尚未下载"
        notDownloadedTitle.font = DWFont.uiCN(13, .medium)
        notDownloadedTitle.textColor = DWUIColor.textBody
        notDownloadedTitle.textAlignment = .center
        notDownloadedHint.text = "上下滑动浏览其他集"
        notDownloadedHint.font = DWFont.uiCN(11)
        notDownloadedHint.textColor = DWUIColor.textHint
        notDownloadedHint.textAlignment = .center
        notDownloadedStack.axis = .vertical
        notDownloadedStack.alignment = .center
        notDownloadedStack.spacing = 10
        // 下载入口：胶囊描边按钮（墨本语言，与 toast/全屏入口同族）
        var downloadConfig = UIButton.Configuration.plain()
        downloadConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)
        downloadConfig.baseForegroundColor = .white
        downloadButton.configuration = downloadConfig
        setDownloadTitle("下载本集")
        downloadButton.layer.borderWidth = 1
        downloadButton.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        downloadButton.layer.cornerRadius = 17
        downloadButton.addTarget(self, action: #selector(downloadTapped), for: .touchUpInside)
        downloadButton.translatesAutoresizingMaskIntoConstraints = false
        downloadButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        downloadButton.isHidden = true

        downloadProgressLabel.font = DWFont.uiCN(11)
        downloadProgressLabel.textColor = DWUIColor.overlayInkSub
        downloadProgressLabel.textAlignment = .center
        downloadProgressLabel.isHidden = true

        notDownloadedStack.addArrangedSubview(downIcon)
        notDownloadedStack.addArrangedSubview(notDownloadedTitle)
        notDownloadedStack.addArrangedSubview(notDownloadedHint)
        notDownloadedStack.addArrangedSubview(downloadProgressLabel)
        notDownloadedStack.addArrangedSubview(downloadButton)
        notDownloadedStack.isUserInteractionEnabled = true
        notDownloadedStack.isHidden = true
        canvas.addSubview(notDownloadedStack)
        notDownloadedStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            notDownloadedStack.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 60),
            notDownloadedStack.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 355),
            notDownloadedStack.widthAnchor.constraint(equalToConstant: 270),
        ])

        // 边界 toast（全局组件在本页的落位；清屏保留）
        pin(toastSlot, x: 95, y: 350, w: 200, h: 36)
        toastSlot.isUserInteractionEnabled = false
        toastCapsule.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        toastCapsule.isHidden = true
        toastSlot.addSubview(toastCapsule)
        toastCapsule.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastCapsule.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastCapsule.centerXAnchor.constraint(equalTo: toastSlot.centerXAnchor),
            toastCapsule.centerYAnchor.constraint(equalTo: toastSlot.centerYAnchor),
            toastLabel.leadingAnchor.constraint(equalTo: toastCapsule.leadingAnchor, constant: 16),
            toastLabel.trailingAnchor.constraint(equalTo: toastCapsule.trailingAnchor, constant: -16),
            toastLabel.topAnchor.constraint(equalTo: toastCapsule.topAnchor, constant: 9),
            toastLabel.bottomAnchor.constraint(equalTo: toastCapsule.bottomAnchor, constant: -9),
        ])
        toastSlot.alpha = 0

        listViewsWithCapsuleRadius([toastCapsule])
    }

    // MARK: 全屏入口（画布之外，屏幕坐标）

    private func buildFullscreenEntry() {
        fullscreenEntry.isHidden = true
        fullscreenEntry.addTarget(self, action: #selector(fullscreenTapped), for: .touchUpInside)
        addSubview(fullscreenEntry)
        fullscreenEntry.translatesAutoresizingMaskIntoConstraints = false

        // 视觉块面 = 墨底胶囊（黑 0.30 + 白 0.45 描边，与 toast 同族语言）；
        // 命中区至少 44×44 —— 胶囊居中，按钮比胶囊高出的部分只是透明命中区
        let capsule = UIView()
        capsule.backgroundColor = UIColor.black.withAlphaComponent(0.30)
        capsule.layer.cornerRadius = 14
        capsule.layer.borderWidth = 1
        capsule.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        capsule.isUserInteractionEnabled = false
        fullscreenEntry.addSubview(capsule)
        capsule.translatesAutoresizingMaskIntoConstraints = false

        let glyph = PortraitFullscreenGlyph.make()
        let label = UILabel()
        label.text = "点击全屏"
        label.font = DWFont.uiCN(11, .medium)
        label.textColor = .white
        let hStack = UIStackView(arrangedSubviews: [glyph, label])
        hStack.axis = .horizontal
        hStack.spacing = 5
        hStack.alignment = .center
        hStack.isUserInteractionEnabled = false
        capsule.addSubview(hStack)
        hStack.translatesAutoresizingMaskIntoConstraints = false
        glyph.translatesAutoresizingMaskIntoConstraints = false

        fullscreenTop = fullscreenEntry.topAnchor.constraint(equalTo: topAnchor, constant: 0)
        NSLayoutConstraint.activate([
            fullscreenTop,
            fullscreenEntry.centerXAnchor.constraint(equalTo: centerXAnchor),
            fullscreenEntry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            fullscreenEntry.widthAnchor.constraint(equalTo: capsule.widthAnchor),
            fullscreenEntry.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            capsule.centerXAnchor.constraint(equalTo: fullscreenEntry.centerXAnchor),
            capsule.centerYAnchor.constraint(equalTo: fullscreenEntry.centerYAnchor),
            capsule.topAnchor.constraint(greaterThanOrEqualTo: fullscreenEntry.topAnchor),
            capsule.bottomAnchor.constraint(lessThanOrEqualTo: fullscreenEntry.bottomAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 18),
            glyph.heightAnchor.constraint(equalToConstant: 18),
            hStack.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: 10),
            hStack.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -10),
            hStack.topAnchor.constraint(equalTo: capsule.topAnchor, constant: 5),
            hStack.bottomAnchor.constraint(equalTo: capsule.bottomAnchor, constant: -5),
        ])
    }

    /// 胶囊/圆角靠 bounds 的视图：交给 layoutSubviews 现算
    private var capsuleRadiusViews: [UIView] = []
    private func listViewsWithCapsuleRadius(_ views: [UIView]) {
        capsuleRadiusViews = views
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        // 画布 contain + 缩放（Auto Layout 不认 transform，内部约束不受影响）
        let scale = min(bounds.width / M.width, bounds.height / M.height)
        if abs(scale - canvasScale) > 0.0005, scale > 0 {
            canvasScale = scale
            canvas.transform = CGAffineTransform(scaleX: scale, y: scale)
            glowSide.constant = 350 * scale
            print("PLAYER_DBG [PortraitCard] scale=\(String(format: "%.4f", scale)) bounds=\(Int(bounds.width))x\(Int(bounds.height))")
        }

        // 上下压暗按屏高比例（清屏变浅变窄）——改约束常量，不改 frame
        if abs(bounds.height - lastLaidSize.height) > 0.5 || abs(bounds.width - lastLaidSize.width) > 0.5 {
            lastLaidSize = bounds.size
            updateScrimHeights()
            updateFullscreenEntryPosition()
        }

        for view in capsuleRadiusViews {
            view.layer.cornerRadius = view.bounds.height / 2
        }
    }

    private func updateScrimHeights() {
        let clean = playback.isCleanScreen
        topScrimHeight.constant = bounds.height * ((clean ? 170.0 : 210.0) / 844)
        bottomScrimHeight.constant = bounds.height * ((clean ? 96.0 : 286.0) / 844)
        topScrim.gradientLayer.colors = [UIColor.black.withAlphaComponent(clean ? 0.58 : 0.78).cgColor,
                                          UIColor.clear.cgColor]
        bottomScrim.gradientLayer.colors = [UIColor.clear.cgColor,
                                             UIColor.black.withAlphaComponent(clean ? 0.62 : 0.86).cgColor]
    }

    /// 全屏入口纵向位置：横屏片源在竖屏里 fit 后的画面底边 + 21（与 SwiftUI 版同口径）。
    /// 这是唯一必须按几何现算的落位，仍通过约束常量表达。
    private func updateFullscreenEntryPosition() {
        guard model?.isActive == true,
              playback.videoIsLandscape,
              playback.videoPixelSize.width > 0,
              bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(bounds.width / M.width, bounds.height / M.height)
        let canvasTop = (bounds.height - M.height * scale) / 2
        let surfaceH = canvasTop + M.surfaceBottom * scale
        let aspect = playback.videoPixelSize.width / max(playback.videoPixelSize.height, 1)
        let containerAspect = bounds.width / surfaceH
        let dispH = aspect > containerAspect ? bounds.width / aspect : surfaceH
        let videoBottom = (surfaceH + dispH) / 2
        let target = videoBottom + 21 - 22
        guard abs(fullscreenTop.constant - target) > 0.5 else { return }
        fullscreenTop.constant = target
    }

    // MARK: - 手势

    private func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        tap.delegate = self
        addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(didLongPress(_:)))
        longPress.minimumPressDuration = PlayerTouchTuning.longPressDuration
        longPress.allowableMovement = PlayerTouchTuning.longPressMaxDistance
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        addGestureRecognizer(longPress)
    }

    /// 点控件不连带暂停：触摸落在任何 UIControl（按钮）上时，卡片手势直接不收
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    @objc private func didTap() {
        guard model?.isActive == true else { return }
        // 长按松手 / 横滑抬手后的抑制窗只由 VM 持有（卡片不再自己记一份）
        if playback.shouldSuppressTap() {
            print("PLAYER_DBG [CHECK] TAP SKIP reason=suppressedAfterGesture")
            return
        }
        if playback.isSeekGestureActive {
            print("PLAYER_DBG [CHECK] TAP SKIP reason=seekGestureActive")
            return
        }
        print("PLAYER_DBG [CHECK] TAP → togglePlayback")
        playback.togglePlayback()
    }

    /// 长按 2x：起手在 `.began`（按满 0.30s 才回调），收尾在 `.ended/.cancelled`。
    /// 与 SwiftUI 版同一套仲裁：seek 已起手不插队；未起过 2x 的触摸抬手不动作
    @objc private func didLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard model?.isActive == true else { return }
        switch gesture.state {
        case .began:
            guard playback.canBeginFastForward() else {
                print("PLAYER_DBG [CHECK] LONGPRESS SKIP reason=seeking")
                return
            }
            longPressOwnedTouch = true
            print("PLAYER_DBG [CHECK] LONGPRESS began → 2x")
            playback.beginFastForward()
        case .ended, .cancelled, .failed:
            defer { longPressOwnedTouch = false }
            guard longPressOwnedTouch else { return }
            print("PLAYER_DBG [CHECK] LONGPRESS ended → \(playback.playbackRate)×")
            playback.endFastForward()
            playback.suppressTapAfterLongPress()
        default:
            break
        }
    }

    // MARK: - 动作

    @objc private func playTapped() {
        guard model?.isActive == true else { return }
        print("PLAYER_DBG [CHECK] play button tap → togglePlayback")
        playback.togglePlayback()
    }

    @objc private func saveTapped() {
        guard model?.isActive == true else { return }
        playback.saved.toggle()
    }

    @objc private func likeTapped() {
        guard model?.isActive == true else { return }
        playback.liked.toggle()
    }

    @objc private func cleanTapped() {
        guard model?.isActive == true else { return }
        print("PLAYER_DBG [CHECK] clean button tap → \(!playback.isCleanScreen)")
        playback.isCleanScreen.toggle()
    }

    @objc private func muteTapped() {
        guard model?.isActive == true else { return }
        print("PLAYER_DBG [CHECK] mute button tap → \(!playback.isMuted)")
        playback.isMuted.toggle()
    }

    @objc private func pillTapped() {
        guard model?.isActive == true else { return }
        print("PLAYER_DBG [CHECK] episode pill tap → open episode panel")
        onRequestEpisodePanel()
    }

    /// 按钮文案走 configuration（`titleLabel.font` 与 configuration 会打架，统一在这里改）
    private func setDownloadTitle(_ text: String) {
        guard var config = downloadButton.configuration else { return }
        config.attributedTitle = AttributedString(
            text,
            attributes: AttributeContainer([.font: DWFont.uiCN(12, .medium)]))
        downloadButton.configuration = config
    }

    @objc private func downloadTapped() {
        guard model?.isActive == true else { return }
        print("PLAYER_DBG [CHECK] placeholder download tap → requestDownload")
        onRequestDownload()
    }

    @objc private func introToggleTapped() {
        introExpanded.toggle()
        introToggle.isExpanded = introExpanded
        introLabel.numberOfLines = introExpanded ? 4 : 2
        layoutIfNeeded()
    }

    @objc private func fullscreenTapped() {
        print("PLAYER_DBG [CHECK] fullscreenButton tap → enterFullscreen")
        playback.enterFullscreen(rotationAngle: .pi / 2)
    }

    // MARK: - 订阅与刷新

    private func observePlayback() {
        // 统一走 objectWillChange + 下一拍读值：@Published 的 willSet 语义容易读到旧值，
        // 合并到一次 refresh 也避免进度 tick 触发多轮无意义布局
        playback.objectWillChange
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &cancellables)

        // 拖动预览：60ms 节流取「片源 + 1s 桶」的缩略图（与 SwiftUI 版同一策略）
        playback.$scrubPreviewFraction
            .sink { [weak self] fraction in self?.handleScrubPreview(fraction) }
            .store(in: &cancellables)
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refreshUI()
        }
    }

    /// 设计稿静态文案（换集时才会变）
    private func applyEpisodeTexts(_ episode: DramaEpisode) {
        if let lines = episode.subtitleLines {
            subtitlePlate.isHidden = false
            subtitleTop.isHidden = false
            subtitleBottom.isHidden = false
            subtitleTop.text = lines.0
            subtitleBottom.text = lines.1
        } else {
            subtitlePlate.isHidden = true
            subtitleTop.isHidden = true
            subtitleBottom.isHidden = true
        }

        infoTitle.text = episode.title
        let intro = episode.caption ?? episode.tags
        let hasIntro = !(intro?.isEmpty ?? true)
        if let intro, hasIntro {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            introLabel.attributedText = NSAttributedString(
                string: intro,
                attributes: [.font: DWFont.uiCN(11, .regular),
                             .foregroundColor: DWUIColor.overlayInkSub,
                             .paragraphStyle: paragraph])
        } else {
            introLabel.attributedText = nil
        }
        introLabel.isHidden = !hasIntro
        let canExpand = (intro?.count ?? 0) > 32
        introToggle.isHidden = !canExpand
        introToggle.isExpanded = introExpanded
        introLabel.numberOfLines = introExpanded ? 4 : 2

        pillLabel.text = "选集 · 全 \(episode.episodeTotal) 集 · 免费观看"
    }

    /// 全量刷新：读共享播放态 + 卡片快照，落到视图上（幂等，可随时重复调用）
    private func refreshUI() {
        guard let model else {
            isHidden = true
            return
        }
        isHidden = false
        let active = model.isActive
        let ready = active && playback.isReady
        let clean = playback.isCleanScreen

        // ① 加载渐变：当前血且就绪后淡出
        fade(loadingLayer, to: (active && playback.isReady) ? 0 : 1, duration: 0.15)

        // ② 压暗：清屏变浅变窄
        updateScrimHeightsIfNeeded(clean: clean)

        // ③ 信息组：清屏整体淡出
        let infoAlpha: CGFloat = clean ? 0 : 1
        fade(infoGroup, to: infoAlpha, duration: 0.2)
        infoGroup.isUserInteractionEnabled = !clean
        saveGlyph.tintColor = (active && playback.saved) ? DWUIColor.overlayGold : DWUIColor.overlayInk
        likeGlyph.tintColor = (active && playback.liked) ? DWUIColor.overlayCinnabar : DWUIColor.overlayInk

        // ④ 进度 HUD
        let available = model.isEpisodeAvailable
        hud.isHidden = !(active && available)
        let progress = progressValue(model: model, active: active, ready: ready)
        fillWidth.constant = M.width * progress
        dotCenterX.constant = M.width * progress
        dot.isHidden = clean
        timeLabel.isHidden = clean
        durationLabel.isHidden = clean
        timeLabel.text = (active && playback.isReady) ? playback.currentTimeText
                                                     : (model.episode.previewCurrentTime ?? "00:00")
        durationLabel.text = {
            guard active && playback.isReady else { return model.episode.previewDuration ?? "00:00" }
            return playback.showRemainingTime ? playback.remainingTimeText : playback.durationText
        }()

        let scrubbing = active && playback.isReady && playback.scrubPreviewFraction != nil && !clean
        previewBubble.isHidden = !scrubbing
        previewBubbleLabel.text = playback.scrubPreviewText
        if scrubbing {
            bubbleCenterX.constant = min(max(M.width * progress, 45), 345)
        }
        previewThumb.isHidden = !(scrubbing && scrubThumbnail != nil)
        previewThumb.image = scrubThumbnail
        if scrubbing {
            thumbCenterX.constant = min(max(M.width * progress, 60), 330)
        }

        // ⑤ 控件状态
        playButton.isHidden = !(available && active && playback.isReady && !playback.isPlaying)
        cleanGlyph.isCleanScreen = clean
        muteGlyph.muted = playback.isMuted
        fade(ffSlot, to: (active && playback.isFastForwarding) ? 1 : 0, duration: 0.1)

        // ⑥ 加载 / 错误 / 未下载
        if active, let error = playback.loadError {
            errorLabel.text = error
            errorStack.isHidden = false
            spinner.stopAnimating()
            spinner.isHidden = true
            notDownloadedStack.isHidden = true
        } else if active, !playback.isReady {
            errorStack.isHidden = true
            if available {
                let slow = playback.isLoadingSlow
                spinner.isHidden = !slow
                if slow { spinner.startAnimating() } else { spinner.stopAnimating() }
                notDownloadedStack.isHidden = true
            } else {
                spinner.stopAnimating()
                spinner.isHidden = true
                notDownloadedStack.isHidden = false
                switch model.download {
                case .unavailable:
                    notDownloadedHint.text = "上下滑动浏览其他集"
                    downloadButton.isHidden = true
                    downloadProgressLabel.isHidden = true
                case .available:
                    notDownloadedHint.text = "下载后即可在本页播放"
                    downloadButton.isHidden = false
                    setDownloadTitle("下载本集")
                    downloadProgressLabel.isHidden = true
                case .retry:
                    notDownloadedHint.text = "上次下载失败，可重试"
                    downloadButton.isHidden = false
                    setDownloadTitle("重新下载")
                    downloadProgressLabel.isHidden = true
                case .downloading(let progress):
                    notDownloadedHint.text = "完成后自动开始播放"
                    downloadButton.isHidden = true
                    downloadProgressLabel.isHidden = false
                    downloadProgressLabel.text = "正在下载 \(Int((progress * 100).rounded()))%"
                }
            }
        } else {
            errorStack.isHidden = true
            spinner.stopAnimating()
            spinner.isHidden = true
            notDownloadedStack.isHidden = true
        }

        // ⑦ toast（清屏保留）
        let toast = model.toastText
        toastLabel.text = toast
        toastCapsule.isHidden = (toast == nil)
        fade(toastSlot, to: toast == nil ? 0 : 1, duration: 0.2)

        // ⑧ 全屏入口（横屏片源时画面下方；全屏中不显示）
        let showFullscreen = playback.videoIsLandscape && playback.isReady
            && playback.videoPixelSize.width > 0 && !playback.isFullscreen && active
        fullscreenEntry.isHidden = !showFullscreen
        if showFullscreen {
            updateFullscreenEntryPosition()
            layoutIfNeeded()
        }
    }

    private func progressValue(model: PortraitCardModel, active: Bool, ready: Bool) -> CGFloat {
        // 拖动中渲染预览目标（松手才 seek，HUD 先行走到目标位）
        if active, let preview = playback.scrubPreviewFraction {
            return CGFloat(preview)
        }
        return CGFloat(ready ? playback.progress : model.episode.previewProgress)
    }

    /// 压暗高度/浓度只在「清屏开关或尺寸变化」时重写，避免每拍重设渐变
    private var lastScrimClean: Bool?
    private func updateScrimHeightsIfNeeded(clean: Bool) {
        guard lastScrimClean != clean else { return }
        lastScrimClean = clean
        updateScrimHeights()
    }

    private func fade(_ view: UIView, to alpha: CGFloat, duration: Double) {
        guard abs(view.alpha - alpha) > 0.001 else { return }
        if duration > 0 {
            UIView.animate(withDuration: duration) { view.alpha = alpha }
        } else {
            view.alpha = alpha
        }
    }

    // MARK: - 拖动缩略图

    private func handleScrubPreview(_ fraction: Double?) {
        scrubThumbWork?.cancel()
        guard model?.isActive == true,
              let fraction,
              let source = playback.scrubThumbnailSource else {
            scrubThumbnail = nil
            previewThumb.image = nil
            ScrubThumbnailService.shared.cancelPending()
            return
        }
        print("PLAYER_DBG [Thumb] card request fraction=\(String(format: "%.2f", fraction))")
        let work = DispatchWorkItem { [weak self] in
            ScrubThumbnailService.shared.request(identity: source.identity,
                                                 url: source.url,
                                                 time: source.duration * fraction) { image in
                guard let self, let image else { return }
                self.scrubThumbnail = image
                // 只更新缩略图本身：整轮 refresh 会改实时进度，拖动中不做
                self.previewThumb.image = image
                self.previewThumb.isHidden = !(self.playback.scrubPreviewFraction != nil
                                               && !self.playback.isCleanScreen)
            }
        }
        scrubThumbWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }
}

// MARK: - 渐变视图

/// 以 CAGradientLayer 为 backing layer：圆角/位置全交给 Auto Layout，画渐变不用 frame。
final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    var gradientLayer: CAGradientLayer { layer as! CAGradientLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("不支持") }
}

// MARK: - 简介展开/收起

/// 「展开 / 收起 + V 形箭头」控件（画布 2:123 内 10px 文案 + 8px 箭头，间距 2）
final class PortraitIntroToggleControl: UIControl {
    private let label = UILabel()
    private let chevron = PortraitChevronGlyphView()

    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            label.text = isExpanded ? "收起" : "展开"
            chevron.pointsUp = isExpanded
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = "展开"
        label.font = DWFont.uiCN(10, .medium)
        label.textColor = DWUIColor.overlayInkSub
        label.isUserInteractionEnabled = false
        chevron.tintColor = DWUIColor.overlayInkSub
        chevron.pointsUp = true
        chevron.isUserInteractionEnabled = false

        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevron)
        chevron.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 2),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 8),
            chevron.heightAnchor.constraint(equalToConstant: 8),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("不支持") }
}
