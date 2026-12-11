import UIKit
import Combine
import AVFoundation

// MARK: - 全屏控制层（UIKit，横屏坐标空间，挂在全屏容器内随容器自转）
//
// 按画布 22:1「观影控件层」（844×390）1:1 重做。三栏布局：
//   顶栏：返回 18×20（左缘钉 edge）｜剧名与集数 16px serif｜更多 16×20（右缘钉 edgeRight）
//   中部：亮度 26×26（左缘钉 edge）｜暂停双竖条 48×48 @(398,174)｜锁 / 音量 44×44（右缘钉 edgeRight）
//   底栏第一行：播放/暂停 20×20（左缘钉 edge，原画布此位是「下一集」，2026-11-15 用户改）
//        ｜当前时间贴轨道左端｜轨道 166…(edgeRight - 时长宽 - gap)｜总时长（墨迹右缘钉 edgeRight）
//   底栏第二行：点赞（左缘钉 edge）｜收藏 @176｜倍速 @596｜1080P @658｜选集（右缘钉 edgeRight）
//   字幕：23px Noto Sans SC Bold 居中 @(326,330)
//
// **左右边距只有一个常量 `M.edge`**（2026-11-15 用户拍板）：返回 / 亮度 / 点赞 / 底栏播放键的
// 左缘、更多 / 锁定音量 / 选集的右缘、以及进度行整行两端，全部钉在 X(edge) 与 X(844-edge) 两条竖线上。
// 不合适只改 `M.edge` 一个数，别再往各自位置写死坐标。
//
// 配色与竖屏卡片同源（DramaPlayerView.progressHud）：叠层文字纸白 #E8E6DF、进度已播段 #E8E6DF、
// 未播轨道 #E8E6DF @0.30、当前点朱砂 #A05243。旧版横屏用的纯白 0.45/0.95 + 白点色温不一致
// （2026-11-15 用户实报「全屏进度条颜色与竖屏不一致」）。
//
// 可见性 = 手动呼出（点按/进入全屏，5s 自动收起）或 scrubbing（seek 中常驻）。
// insets 为容器本地坐标的安全区（由控制器按旋转方向从窗口安全区映射，避灵动岛）。

// 全屏容器本地坐标的 UIColor hex 解析器已收口到 Shared/DesignTokens.swift 的
// DWUIColor（审查 P1-⑪）：这里不再私设第二个 UIColor(hex:)，裸 hex 也一并
// 换成 DWUIColor token——色值单一来源与漂移说明见 DesignTokens 的收口注释。

final class PlayerFullscreenControlsView: UIView {
    private let playback: DramaPlayerViewModel
    private var cancellables = Set<AnyCancellable>()

    /// 「更多」浮层打开期间暂时压掉右栏（锁定/音量）。浮层卡片右缘必然压过锁定钮
    /// （卡片 trailing≈752，锁定钮 727…772.7，被切成两半，见 presentMoreMenu 的日志），
    /// 而浮层自带全屏遮罩，这两个按钮本来也点不到——干脆随浮层一起淡出，关掉再淡回。
    private var sideColumnSuppressed = false

    // MARK: 顶栏
    private let backButton = UIButton(type: .custom)
    private let backGlyph = PlayerFullscreenControlsView.makeBackGlyph()
    private let titleLabel = UILabel()
    private let moreButton = UIButton(type: .custom)
    private let moreGlyph = PlayerFullscreenControlsView.makeMoreGlyph()

    // MARK: 中部
    private let brightnessButton = UIButton(type: .custom)
    private let brightnessGlyph = PlayerFullscreenControlsView.makeBrightnessGlyph()
    private let playPauseButton = UIButton(type: .custom)
    /// 播放/暂停图标做成**一个视图按状态重绘**，不用「两个视图来回 isHidden」——
    /// 之前那种写法在真机切换时会闪一帧（2026-11-15 用户实报「点击暂停和播放时 icon 一直在刷」）
    private let playPauseGlyph = PlayPauseGlyphView(box: 48)
    private let lockButton = UIButton(type: .custom)
    private let lockGlyph = PlayerFullscreenControlsView.makeLockGlyph()
    private let volumeButton = UIButton(type: .custom)
    private let volumeGlyph = PlayerFullscreenControlsView.makeVolumeGlyph()

    // MARK: 底栏
    // 播放/暂停（原画布 22:41「下一集」的位置）：用户 2026-11-15 点名——进度条左边这个位置
    // 应该是播放/暂停，而且必须跟着播放态翻面。「下一集」移到顶栏「更多」菜单里（功能不丢）。
    private let barPlayButton = UIButton(type: .custom)
    /// 底栏播放/暂停：同样用一个视图按状态重绘（20×20 框）
    private let barPlayPauseGlyph = PlayPauseGlyphView(box: 20)
    private let currentTimeLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let progressDot = UIView()
    /// 全屏控制层收起后的常驻细进度线（咪咕 ExtraBtmProgressView 同类提示）
    private let miniProgressTrack = UIView()
    private let miniProgressFill = UIView()
    private let totalTimeLabel = UILabel()
    // 点赞 / 收藏：只留图标（用户 2026-11-15：数字移除，本地只记状态不报数）
    private let likeButton = UIButton(type: .custom)
    private let likeGlyph = PlayerFullscreenControlsView.makeHeartGlyph()
    private let saveButton = UIButton(type: .custom)
    private let saveGlyph = PlayerFullscreenControlsView.makeStarGlyph()
    private let rateButton = UIButton(type: .custom)
    private let qualityButton = UIButton(type: .custom)
    private let episodeButton = UIButton(type: .custom)

    // MARK: 字幕
    private let subtitleLabel = UILabel()

    // MARK: 拖动预览气泡 + 亮度/音量指示（2026-11-16 手势 A 档）
    /// 拖动预览的目标进度（nil = 无拖动）：布局时优先于 progress，
    /// 松手提交前 HUD 先行走到目标位
    private var previewFraction: Double?
    /// 目标时间气泡：悬在轨道目标点上方（与竖屏 DramaPlayerView 同型）
    private let previewBubble = UILabel()
    /// 拖动预览缩略图（2026-11-21）：与竖屏同一套 ScrubThumbnailService
    private let previewThumb = UIImageView()
    private var previewThumbWork: DispatchWorkItem?
    /// 竖滑调亮度/音量 + 亮度按钮的反馈浮层（墨色胶囊，独立于控件显隐——
    /// 控件收起时竖滑调节也要有反馈）
    private let adjustPill = UIView()
    private let adjustLabel = UILabel()
    private var adjustHideWork: DispatchWorkItem?
    /// 长按 2x 提示（与竖屏 fastForwardCapsule 同语义；独立于控件显隐）
    private let fastForwardPill = UIView()
    private let fastForwardIcon = UIImageView()
    private let fastForwardLabel = UILabel()

    // MARK: 压暗
    private let topScrim = CAGradientLayer()
    private let bottomScrim = CAGradientLayer()
    private let topScrimView = UIView()
    private let bottomScrimView = UIView()

    /// 压暗这两层不随控件一起淡出（画布 22:2 / 22:3 属于画面语言，不是控件）
    private var scrimLayers: [CAGradientLayer] { [topScrim, bottomScrim] }

    /// 容器本地安全区（控制器按旋转方向映射）
    var localInsets: UIEdgeInsets = .zero {
        didSet { setNeedsLayout() }
    }
    /// 手动呼出态（点按/进入全屏置位，5s 后收起；咪咕默认边区控件约 5s）
    private var userVisible = false
    private var hideWork: DispatchWorkItem?
    #if DEBUG
    /// 收起态残留监视（DEBUG）：0.4s 一次，只在结果变化时打日志
    private var hiddenWatchTimer: Timer?
    private var hiddenWatchLast = ""
    #endif
    /// 咪咕同型反馈：全屏左/右竖滑调节时，顶栏从全不透明降到 0.4。
    private var isAdjustmentGestureActive = false
    /// 当前播放进度（0…1），布局进度条与圆点用
    private var progress: CGFloat = 0
    /// 布局对账日志只打一次
    private var didLogLayout = false
    #if DEBUG
    /// `-playerDumpTree` 全量 frame 转储只做一次（布局可能被打多次）
    private var didDumpAllFrames = false
    #endif
    /// 可见性状态翻转才打日志（降噪）
    private var lastLoggedVisible: Bool?
    /// 边缘滑入/滑出只在可见性切换时打一次输入值与目标方向，避免每次 layout 刷屏
    private var lastMotionLoggedVisible: Bool?

    // MARK: 回调（由控制器接线）

    var onBack: (() -> Void)?
    /// 更多菜单（从左下角弹出：从头播放 / 清屏 / 静音）
    var onMore: ((UIView) -> Void)?
    /// 倍速（横屏用右侧抽屉，画布 22:72）
    var onRateTapped: (() -> Void)?
    /// 选集（横屏用右侧抽屉，画布 22:73）
    var onEpisodeTapped: (() -> Void)?
    /// 下一集
    // 下一集按钮已移入顶栏「更多」菜单（2026-11-15），控制层不再单独发这个回调
    /// 清晰度（本地 HLS 只有单一清晰度，点击给出说明 toast）
    var onQualityTapped: (() -> Void)?

    // 画布几何常量（844×390 基准，落到实际容器时按宽高比换算）
    private enum M {
        static let design = CGSize(width: 844, height: 390)
        /// 【左右边距 · 唯一常量】画面左右各留 edge 宽的空白。
        /// 钉在这两条竖线上的元素（2026-11-15 用户拍板）：
        ///   左缘 = 返回 / 亮度 / 点赞 / 底栏播放键 / 底栏进度行起点
        ///   右缘 = 更多 / 锁定 / 音量 / 选集 / 底栏总时长
        /// 换机型按 sx 等比换算，所以这是「画布单位」，真机上是 edge×sx 点。
        static let edge: CGFloat = 98
        /// 右缘镜像（画布 844 − edge）
        static var edgeRight: CGFloat { design.width - edge }
        /// 顶栏基线 y（画布返回 y=30 h=20 → 中心 40）
        static let topRowMidY: CGFloat = 40
        /// 底部进度条 y（画布 318）
        static let trackY: CGFloat = 318
        /// 轨道左缘（画布 206 收紧后的值，左标右缘与播放键的间隙已调过两轮）
        static let trackLeading: CGFloat = 166
        /// 时间文字与轨道端点的间隙（左右同一口径）
        static let timeGap: CGFloat = 10
        /// 互动行 y（画布 344 h=22 → 中心 355）
        static let actionMidY: CGFloat = 355
        /// 右栏工具 y（画布 347）
        static let toolMidY: CGFloat = 355
        /// 点赞 / 收藏图标相对画布的放大倍数（2026-11-15 用户要求整体放大 20%）
        static let actionIconScale: CGFloat = 1.2
        /// 收藏（星形）在点赞基础上再放大 20%（2026-11-15 用户二次反馈「全屏收藏放大 20%」）：
        /// 星形墨迹只占 18 框里的 14×13.4，同样 1.2 倍下比爱心（14×12）看起来更小，
        /// 所以收藏单独再加一档 → 18 × 1.2 × 1.2 = 25.9
        static let saveIconScale: CGFloat = actionIconScale * 1.2
        /// 更多「⋮」的墨迹补偿：三枚圆点只有 2.8 宽、居中在 16 宽的画布盒里，
        /// 盒子钉到边距线时墨迹会缩进 6.6。把盒子右移同样的量，让**墨迹**右缘与边距线齐平
        /// （锁定/音量的 44 方钮底是整盒填充，本来就被盒子代表，不补）。
        static let moreInkInset: CGFloat = 6.6
    }

    init(playback: DramaPlayerViewModel) {
        self.playback = playback
        super.init(frame: .zero)
        setupViews()
        bind()
        updateVisibility(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    // MARK: 视图装配

    private func setupViews() {
        // 压暗（画布 22:2 顶 h96 a0.66→0 / 22:3 底 y250 h140 a0→0.78）
        topScrim.colors = [UIColor.black.withAlphaComponent(0.66).cgColor, UIColor.clear.cgColor]
        topScrim.startPoint = CGPoint(x: 0.5, y: 0)
        topScrim.endPoint = CGPoint(x: 0.5, y: 1)
        topScrimView.layer.addSublayer(topScrim)
        topScrimView.isUserInteractionEnabled = false
        addSubview(topScrimView)

        bottomScrim.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.78).cgColor]
        bottomScrim.startPoint = CGPoint(x: 0.5, y: 0)
        bottomScrim.endPoint = CGPoint(x: 0.5, y: 1)
        bottomScrimView.layer.addSublayer(bottomScrim)
        bottomScrimView.isUserInteractionEnabled = false
        addSubview(bottomScrimView)

        // 顶栏
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.addSubview(backGlyph)
        addSubview(backButton)

        titleLabel.font = Self.serifFont(13, weight: .medium)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.addSubview(moreGlyph)
        addSubview(moreButton)

        // 中部
        brightnessButton.addTarget(self, action: #selector(brightnessTapped), for: .touchUpInside)
        brightnessButton.addSubview(brightnessGlyph)
        addSubview(brightnessButton)

        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        playPauseButton.addSubview(playPauseGlyph)
        addSubview(playPauseButton)

        lockButton.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
        lockButton.addSubview(lockGlyph)
        addSubview(lockButton)

        volumeButton.addTarget(self, action: #selector(volumeTapped), for: .touchUpInside)
        volumeButton.addSubview(volumeGlyph)
        addSubview(volumeButton)

        // 字幕（画布 22:40：23px Noto Sans SC Bold，居中）
        subtitleLabel.font = Self.sansFont(23, weight: .bold)
        subtitleLabel.textColor = .white
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 1
        subtitleLabel.isHidden = true
        addSubview(subtitleLabel)

        // 底栏
        barPlayButton.addTarget(self, action: #selector(barPlayTapped), for: .touchUpInside)
        barPlayButton.addSubview(barPlayPauseGlyph)
        addSubview(barPlayButton)

        currentTimeLabel.font = Self.monoFont(11)
        currentTimeLabel.textColor = .white
        currentTimeLabel.textAlignment = .right   // 贴轨道左端（layoutSubviews 里落位）
        addSubview(currentTimeLabel)

        // 进度轨道：与竖屏卡片同一套色（DramaPlayerView.progressHud）
        //   未播 #E8E6DF @0.30 / 已播 #E8E6DF / 当前点朱砂 #A05243
        progressTrack.backgroundColor = DWUIColor.overlayTrack.withAlphaComponent(0.30)
        addSubview(progressTrack)
        progressFill.backgroundColor = DWUIColor.overlayTrack
        progressTrack.addSubview(progressFill)
        // 进度圆点：竖屏（画布 2:129）与横屏（画布 22:47）都是朱砂，别再用纯白
        progressDot.backgroundColor = DWUIColor.overlayCinnabar
        progressDot.layer.cornerRadius = 4
        addSubview(progressDot)

        totalTimeLabel.font = Self.monoFont(11)
        totalTimeLabel.textColor = .white
        totalTimeLabel.textAlignment = .left    // 贴轨道右端（layoutSubviews 里落位）
        addSubview(totalTimeLabel)

        // 拖动预览气泡：目标时间悬在轨道目标点上方（样式与竖屏同一口径：
        // 墨底白字胶囊；墨底 = 黑 0.55，竖屏侧是 Color.black.opacity(0.55)）
        previewBubble.font = Self.monoFont(11)
        previewBubble.textColor = .white
        previewBubble.textAlignment = .center
        previewBubble.layer.cornerRadius = 11
        previewBubble.layer.masksToBounds = true
        previewBubble.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        previewBubble.isHidden = true
        previewBubble.isUserInteractionEnabled = false
        addSubview(previewBubble)

        previewThumb.contentMode = .scaleAspectFill
        previewThumb.clipsToBounds = true
        previewThumb.layer.cornerRadius = 4
        previewThumb.layer.borderWidth = 0.5
        previewThumb.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        previewThumb.isHidden = true
        previewThumb.isUserInteractionEnabled = false
        addSubview(previewThumb)

        // 控件收起时的常驻细进度线：独立于控制栏；锁定态仍遵守「只显示解锁钮」
        miniProgressTrack.backgroundColor = DWUIColor.overlayTrack.withAlphaComponent(0.30)
        miniProgressTrack.isUserInteractionEnabled = false
        miniProgressTrack.accessibilityElementsHidden = true
        miniProgressTrack.alpha = 0
        addSubview(miniProgressTrack)
        miniProgressFill.backgroundColor = DWUIColor.overlayInk
        miniProgressTrack.addSubview(miniProgressFill)

        // 亮度/音量指示浮层：黑 0.55 胶囊 + 白字，居中（独立 alpha 管理，
        // 不进 updateVisibility 的 controls 数组——控件收起时竖滑也要有反馈）
        adjustPill.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        adjustPill.layer.cornerRadius = 14
        adjustPill.layer.masksToBounds = true
        adjustPill.isUserInteractionEnabled = false
        adjustPill.alpha = 0
        addSubview(adjustPill)
        adjustLabel.font = Self.sansFont(12, weight: .regular)
        adjustLabel.textColor = .white
        adjustLabel.textAlignment = .center
        adjustLabel.lineBreakMode = .byClipping
        adjustPill.addSubview(adjustLabel)

        // 长按 2x 提示：黑 0.55 胶囊 + 金字，和竖屏 fastForwardCapsule 同一套语义
        fastForwardPill.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        fastForwardPill.layer.cornerRadius = 17
        fastForwardPill.layer.masksToBounds = true
        fastForwardPill.isUserInteractionEnabled = false
        fastForwardPill.alpha = 0
        fastForwardIcon.image = UIImage(systemName: "forward.fill")
        fastForwardIcon.tintColor = DWUIColor.overlayGold
        fastForwardIcon.contentMode = .scaleAspectFit
        fastForwardIcon.translatesAutoresizingMaskIntoConstraints = false
        fastForwardIcon.widthAnchor.constraint(equalToConstant: 13).isActive = true
        fastForwardIcon.heightAnchor.constraint(equalToConstant: 13).isActive = true
        fastForwardLabel.text = "2× 倍速播放"
        fastForwardLabel.font = Self.sansFont(13, weight: .semibold)
        fastForwardLabel.textColor = DWUIColor.overlayGold
        fastForwardLabel.lineBreakMode = .byClipping
        let ffStack = UIStackView(arrangedSubviews: [fastForwardIcon, fastForwardLabel])
        ffStack.axis = .horizontal
        ffStack.spacing = 6
        ffStack.alignment = .center
        ffStack.translatesAutoresizingMaskIntoConstraints = false
        fastForwardPill.addSubview(ffStack)
        NSLayoutConstraint.activate([
            ffStack.centerXAnchor.constraint(equalTo: fastForwardPill.centerXAnchor),
            ffStack.centerYAnchor.constraint(equalTo: fastForwardPill.centerYAnchor),
        ])
        addSubview(fastForwardPill)

        // 点赞（画布 22:49：心形 18；数字已按用户要求移除，只记本地状态不报数）
        likeButton.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        likeButton.addSubview(likeGlyph)
        addSubview(likeButton)

        // 收藏（画布 22:60：星形 18；同上，无数字）
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        saveButton.addSubview(saveGlyph)
        addSubview(saveButton)

        // 右栏工具（画布 22:68「倍速」12px / 22:69 清晰度 12px Inter Medium / 22:70「选集」12px）
        // 清晰度标题按片源实际分辨率更新（VM.videoQualityText），初始值只是占位
        configureTool(rateButton, title: "倍速", font: Self.sansFont(12, weight: .regular),
                      action: #selector(rateTapped))
        configureTool(qualityButton, title: playback.videoQualityText,
                      font: Self.monoFont(12, weight: .medium),
                      action: #selector(qualityTapped))
        configureTool(episodeButton, title: "选集", font: Self.sansFont(12, weight: .regular),
                      action: #selector(episodeTapped))

        // 无障碍
        backButton.accessibilityLabel = "返回"
        moreButton.accessibilityLabel = "更多"
        brightnessButton.accessibilityLabel = "亮度"
        lockButton.accessibilityLabel = "锁定"
        volumeButton.accessibilityLabel = "音量"
        playPauseButton.accessibilityLabel = "播放"
        barPlayButton.accessibilityLabel = "暂停"
        rateButton.accessibilityLabel = "倍速"
        qualityButton.accessibilityLabel = "清晰度"
        episodeButton.accessibilityLabel = "选集"
        likeButton.accessibilityLabel = "点赞"
        saveButton.accessibilityLabel = "收藏"
    }

    private func configureTool(_ button: UIButton, title: String, font: UIFont, action: Selector) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = font
        button.addTarget(self, action: action, for: .touchUpInside)
        addSubview(button)
    }

    // MARK: 状态绑定

    private func bind() {
        playback.$currentTimeText
            .sink { [weak self] in self?.currentTimeLabel.text = $0 }
            .store(in: &cancellables)
        playback.$durationText
            .sink { [weak self] in self?.totalTimeLabel.text = $0 }
            .store(in: &cancellables)
        playback.$progress
            .map { CGFloat($0) }
            .removeDuplicates { abs($0 - $1) < 0.001 }
            .sink { [weak self] in
                self?.progress = $0
                self?.setNeedsLayout()
            }
            .store(in: &cancellables)
        // 播放态：暂停时画播放三角，播放中画双竖条（画布 22:28 画的是双竖条 = 播放中）
        // 中部大按钮与底栏进度条左侧的按钮共用一个状态，两边必须同步翻面。
        // 一个视图按状态重绘：不切 isHidden、不换视图，切换时不会闪一帧
        playback.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in
                guard let self else { return }
                self.playPauseGlyph.isPlaying = playing
                self.barPlayPauseGlyph.isPlaying = playing
                let label = playing ? "暂停" : "播放"
                self.playPauseButton.accessibilityLabel = label
                self.barPlayButton.accessibilityLabel = label
                print("PLAYER_DBG [Fullscreen] isPlaying=\(playing) → bar glyph \(playing ? "pause" : "play")")
            }
            .store(in: &cancellables)
        playback.$isMuted
            .removeDuplicates()
            .sink { [weak self] muted in
                self?.volumeGlyph.isMuted = muted
            }
            .store(in: &cancellables)
        playback.$isFastForwarding
            .removeDuplicates()
            .sink { [weak self] active in
                guard let self else { return }
                UIView.animate(withDuration: 0.1) {
                    self.fastForwardPill.alpha = active ? 1 : 0
                }
                print("PLAYER_DBG [Fullscreen] fastForward pill active=\(active)")
            }
            .store(in: &cancellables)
        // 点赞 / 收藏点亮：朱砂（与竖屏同一语义色）
        playback.$liked
            .removeDuplicates()
            .sink { [weak self] liked in
                self?.likeGlyph.tintColor = liked ? DWUIColor.overlayCinnabar : .white
            }
            .store(in: &cancellables)
        playback.$saved
            .removeDuplicates()
            .sink { [weak self] saved in
                self?.saveGlyph.tintColor = saved ? DWUIColor.overlayCinnabar : .white
            }
            .store(in: &cancellables)
        // 倍速文案：默认档显示「倍速」，选过档位显示「1.5×」。
        // 数字格式化走 DramaPlayerViewModel.rateText——AGENTS 12 已定性修掉的
        // "0$" 字面量替换 bug 曾在这份拷贝里复活成「2.00×」（审查 P1-②），勿再本地实现
        playback.$playbackRate
            .sink { [weak self] rate in
                let title = abs(rate - 1.0) < 0.001 ? "倍速" : "\(DramaPlayerViewModel.rateText(rate))×"
                self?.rateButton.setTitle(title, for: .normal)
            }
            .store(in: &cancellables)
        // 清晰度：按片源实际分辨率（1920×1080 → 1080P / 1280×720 → 720P / 3840×2160 → 4K）
        playback.$videoQualityText
            .removeDuplicates()
            .sink { [weak self] text in
                self?.qualityButton.setTitle(text, for: .normal)
                self?.qualityButton.accessibilityLabel = "清晰度 \(text)"
                print("PLAYER_DBG [Fullscreen] quality label → \(text)")
            }
            .store(in: &cancellables)
        // 2026-12-02 修正：seek 拖动期间**不再**整套呼出控件。
        // 用户实报「每次滑动的时候操控界面的 UI 突然出现又消失」——实证日志：
        // seekPan began → playback.scrubPreview → showScrubHud 把 isScrubbing 置真 →
        // 本视图 updateVisibility(visible=true)，0.3s 淡入；抬手后 800ms linger 结束
        // 再 0.3s 淡出。一次短促横扫就是「闪一下」，故 isChromeVisible 不再吃 isScrubbing，
        // seek 的反馈交给拖动预览气泡（时间 + 缩略图）与清屏下的细进度线。
        playback.$isScrubbing
            .removeDuplicates()
            .sink { scrubbing in
                print("PLAYER_DBG [Fullscreen] scrub state=\(scrubbing) → chrome 保持原状")
            }
            .store(in: &cancellables)
        // 拖动预览（2026-11-16 手势 A 档）：目标进度驱动填充/圆点与气泡；
        // 松手后 fraction 复位为 nil，布局回落真实进度
        playback.$scrubPreviewFraction
            .map { $0 ?? -1 }
            .removeDuplicates()
            .sink { [weak self] value in
                guard let self else { return }
                self.previewFraction = value < 0 ? nil : value
                self.previewBubble.isHidden = value < 0
                self.previewThumbWork?.cancel()
                if value < 0 {
                    self.previewThumb.isHidden = true
                    ScrubThumbnailService.shared.cancelPending()
                    print("PLAYER_DBG [Fullscreen] scrubPreview cleared")
                } else if let source = self.playback.scrubThumbnailSource {
                    let work = DispatchWorkItem { [weak self] in
                        ScrubThumbnailService.shared.request(identity: source.identity,
                                                             url: source.url,
                                                             time: source.duration * value) { image in
                            guard let self, let image else { return }
                            self.previewThumb.image = image
                            self.previewThumb.isHidden = self.previewFraction == nil
                            self.setNeedsLayout()
                        }
                    }
                    self.previewThumbWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
                }
                self.setNeedsLayout()
            }
            .store(in: &cancellables)
        playback.$scrubPreviewText
            .sink { [weak self] in self?.previewBubble.text = $0 }
            .store(in: &cancellables)
    }

    // MARK: 亮度/音量指示浮层

    /// 竖滑调节与亮度按钮的反馈：文字更新即出现，700ms 无新更新淡出。
    /// 独立于控件显隐（updateVisibility 不碰 alpha）——控件收起时也有反馈。
    func showAdjustFeedback(_ text: String) {
        adjustLabel.text = text
        // 数字宽度会变（9% → 10% → 100%）；只改 text 不重排胶囊会先按旧宽度显示，
        // UILabel 默认尾部截断于是闪一下「…」。文字一更新就同步重算宽度，且禁用省略号。
        layoutAdjustPill(centerY: adjustPill.center.y,
                         pillH: adjustPill.bounds.height > 0 ? adjustPill.bounds.height : 28)
        adjustPill.alpha = 1
        adjustHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.25) { self.adjustPill.alpha = 0 }
        }
        adjustHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    // MARK: 可见性

    /// 点按/进入全屏呼出，5s 自动收起；seek 中强制可见。
    /// 锁定态（画布 22:31）例外：只呼出「解锁」这一枚，否则锁了以后无法解开
    func showTransient() {
        userVisible = true
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.userVisible = false
            self?.updateVisibility(animated: true)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        updateVisibility(animated: true)
    }

    /// 全屏播放区空白处单击 = 在「边缘控件全显」与「自动收起态」之间切换。
    /// 播放/暂停只由独立的播放按钮控制，避免点屏幕既想收控件又意外暂停。
    func toggleTransient() {
        if isChromeVisible {
            hideTransient()
        } else {
            showTransient()
        }
    }

    /// 外部操作（打开抽屉/选中档位）后重新计时，别让控件在手势中途消失
    func keepVisible() {
        showTransient()
    }

    /// 手势开始：控件**已显示**时把 5s 收起计时往后推，避免手指还在屏幕上控件先淡出；
    /// 收起态下什么都不做（拖动不该把控件呼出来，见 isChromeVisible 注释）。
    func holdAutoHideIfVisible() {
        guard isChromeVisible else {
            print("PLAYER_DBG [Fullscreen] holdAutoHide SKIP reason=chromeHidden")
            return
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.userVisible = false
            self?.updateVisibility(animated: true)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        print("PLAYER_DBG [Fullscreen] holdAutoHide rearm 5s (chrome 可见态拖动)")
    }

    /// 锁定态下手动收起呼出层（抽屉打开时用：抽屉自带关闭，不需要解锁钮叠在上面）
    func hideTransient() {
        userVisible = false
        hideWork?.cancel()
        hideWork = nil
        updateVisibility(animated: true)
    }

    /// 锁定态翻转后重算可见性与锁图标外观（控制器订阅 $isFullscreenLocked 调）
    func refreshLockState() {
        lockGlyph.isLocked = playback.isFullscreenLocked
        updateVisibility(animated: true)
    }

    /// 全屏竖滑亮度/音量期间让顶栏稍微透出画面，松手后恢复。
    func setAdjustmentGestureActive(_ active: Bool) {
        guard active != isAdjustmentGestureActive else { return }
        isAdjustmentGestureActive = active
        updateVisibility(animated: true)
    }

    /// 「更多」浮层打开/关闭时压掉或恢复右栏（锁定 + 音量）。
    /// 浮层卡片右缘压进锁定钮一半，遮罩又让两个按钮点不到，故开浮层即让位。
    func setSideColumnSuppressed(_ suppressed: Bool) {
        guard suppressed != sideColumnSuppressed else { return }
        sideColumnSuppressed = suppressed
        print("PLAYER_DBG [Fullscreen] sideColumn suppress=\(suppressed) "
              + "lock=(\(lockButton.frame.midX),\(lockButton.frame.midY)) "
              + "volume=(\(volumeButton.frame.midX),\(volumeButton.frame.midY))")
        updateVisibility(animated: true)
    }

    /// 锁定解锁状态（画布 22:31 锁图标：锁定后用实心锁+朱砂底提示，解开则回到半透明底）
    func updateLockAppearance(locked: Bool) {
        lockGlyph.isLocked = locked
    }

    /// 控制层此刻是否真的画在屏幕上（清屏态为 false）。
    /// 容器点按用它在「边缘控件呼出 / 收起」之间切换；播放状态由播放按钮单独控制。
    /// 与 `updateVisibility` 共用同一口径，别各写一份判断。
    var isChromeVisible: Bool {
        // 2026-12-02 修正：横屏拖动（seek / 亮度 / 音量）一律不参与呼出。
        // 原式 `userVisible || playback.isScrubbing` 让每次滑动都淡入整套控件、
        // 抬手后再淡出（用户实报的「UI 突然出现又消失」）。
        return userVisible
    }

    private func updateVisibility(animated: Bool) {
        let locked = playback.isFullscreenLocked
        // 锁定态：只显示解锁钮，其余一律不显示（含压暗——锁屏看电影不该有控件噪点）
        let visible = isChromeVisible
        if visible != lastLoggedVisible {
            lastLoggedVisible = visible
            print("PLAYER_DBG [Fullscreen] controls visible=\(visible) user=\(userVisible) scrub=\(playback.isScrubbing) locked=\(locked)")
        }
        let normalControls: [UIView] = [
            backButton, titleLabel, moreButton,
            brightnessButton, playPauseButton,
            barPlayButton, currentTimeLabel, totalTimeLabel,
            likeButton, saveButton,
            rateButton, qualityButton, episodeButton,
            subtitleLabel, progressTrack, progressDot
        ]
        let apply = {
            // 边缘栏与 Migu 一样按各自屏幕边缘位移；中央播放钮只做轻淡出。
            normalControls.forEach { $0.alpha = locked ? 0 : 1 }
            let topAlpha: CGFloat = locked ? 0 : (self.isAdjustmentGestureActive ? 0.4 : 1)
            self.backButton.alpha = topAlpha
            self.titleLabel.alpha = topAlpha
            self.moreButton.alpha = topAlpha
            self.playPauseButton.alpha = locked || !visible ? 0 : 1
            // 「更多」浮层打开期间右栏让位（见 sideColumnSuppressed 注释）。
            let suppress = self.sideColumnSuppressed
            self.volumeButton.alpha = suppress || locked ? 0 : 1
            // 锁定态呼出层只有解锁钮。
            self.lockButton.alpha = suppress ? 0 : (locked ? (visible ? 1 : 0) : 1)
            self.topScrimView.alpha = locked ? 0 : 1
            self.bottomScrimView.alpha = locked ? 0 : 1
            // 2026-12-02 修正：细进度线原先「未锁定 + 收起」就留，探针实测收起后底部
            // 仍有一条 2pt 亮线（43-hiddenSettled：local y 439.6，min 通道抬升≈167），
            // 正是用户 11-22 实报的「收起后残留白条」。改为只在清屏模式保留——
            // 清屏是用户主动要的「只剩画面」，那时它才是唯一进度指示；普通收起应全清。
            self.miniProgressTrack.alpha = !locked && !visible && self.playback.isCleanScreen ? 1 : 0
            self.applyChromeMotion(visible: visible, geometry: self.currentGeometry())
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: apply)
        } else {
            apply()
        }
        #if DEBUG
        // 收起后探针（2026-11-22 用户实报「收起后中央还留两条白条」）：
        // 0.45s 后（动画落定）把屏幕上**实际可见**的视图按 z 序打一遍，
        // 用来判定那两条白条到底属于哪个视图（还是视频画面里烧死的）。
        if !visible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.isChromeVisible else { return }
                self.debugDumpVisibleTree(reason: "hidden")
                self.debugDumpLeftovers(reason: "hidden")
                self.startHiddenWatch()
            }
        } else {
            stopHiddenWatch(reason: "chromeShown")
        }
        // `-playerDumpTree`：显隐切换各打一次全量 frame（可见态也能测，静止 unattached 视图不参与）
        if ProcessInfo.processInfo.arguments.contains("-playerDumpTree") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.isChromeVisible == visible else { return }
                self.debugDumpAllFrames(reason: visible ? "visShown" : "visHidden")
            }
        }
        #endif
        // 对账行（2026-11-22）：收起后仍看到残留时，一眼分清是 alpha 没落还是位移不够
        print("PLAYER_DBG [Fullscreen] visApply visible=\(visible) "
              + "play=\(playPauseButton.alpha) bar=\(barPlayButton.alpha) "
              + "track=\(progressTrack.alpha) mini=\(miniProgressTrack.alpha) "
              + "lock=\(lockButton.alpha) vol=\(volumeButton.alpha) "
              + "cleanScreen=\(playback.isCleanScreen) suppressSide=\(sideColumnSuppressed) "
              + "trackFrame=\(progressTrack.frame) miniFrame=\(miniProgressTrack.frame)")
    }

    private func currentGeometry() -> FullscreenLayoutGeometry {
        FullscreenLayoutGeometry(containerSize: bounds.size,
                                 localInsets: localInsets,
                                 screenSize: window?.bounds.size ?? .zero)
    }

    #if DEBUG
    /// 把窗口里**实际可见**（alpha>0.01 且未隐藏）的视图按层级打出来，附带 frame/文字。
    /// 判定「收起后残留白条」时：如果输出里没有任何白条尺寸的视图，那它就在视频画面里。
    private func debugDumpVisibleTree(reason: String) {
        guard let window else {
            print("PLAYER_DBG [Fullscreen] visTree SKIP reason=noWindow src=\(reason)")
            return
        }
        var lines: [String] = []
        func rect(_ r: CGRect) -> String {
            String(format: "(%.1f,%.1f,%.1f,%.1f)", r.minX, r.minY, r.width, r.height)
        }
        func walk(_ view: UIView, depth: Int) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            var s = "\(String(repeating: " ", count: depth))\(type(of: view)) "
                + "frame=\(rect(view.frame)) alpha=\(String(format: "%.2f", view.alpha))"
            if let label = view as? UILabel, let text = label.text, !text.isEmpty {
                s += " text=\"\(text.prefix(16))\""
            }
            lines.append(s)
            for sub in view.subviews { walk(sub, depth: depth + 1) }
            // 直接挂的 CALayer（视频层等）：没有 delegate 的那些
            for layer in view.layer.sublayers ?? [] where !(layer.delegate is UIView) {
                guard layer.opacity > 0.01, !layer.isHidden else { continue }
                lines.append("\(String(repeating: " ", count: depth + 1))[CALayer] \(type(of: layer)) "
                             + "frame=\(rect(layer.frame)) opacity=\(String(format: "%.2f", layer.opacity))")
            }
        }
        walk(window, depth: 0)
        print("PLAYER_DBG [Fullscreen] visTree begin src=\(reason) count=\(lines.count) window=\(rect(window.bounds))")
        for line in lines.prefix(160) { print("PLAYER_DBG [Fullscreen] visTree \(line)") }
        print("PLAYER_DBG [Fullscreen] visTree end src=\(reason)")
    }
    #endif

    /// 把各栏整体滑出各自的可见边界；布局用画布系数与屏幕可见带算位移，
    /// 容器尺寸/安全区变化时仍能确保控件完整离屏，而不是只偏移一个写死距离。
    private func applyChromeMotion(visible: Bool, geometry: FullscreenLayoutGeometry) {
        if lastMotionLoggedVisible != visible {
            lastMotionLoggedVisible = visible
            print("PLAYER_DBG [Fullscreen] chromeMotion mode=\(visible ? "edgeIn" : "edgeOut") "
                  + "duration=0.3 bounds=\(bounds) visibleY=\(geometry.visibleTop)...\(geometry.visibleBottom)")
        }
        let topGroup: [UIView] = [topScrimView, backButton, titleLabel, moreButton]
        // 底栏是「进度行 + 互动/工具行」一整块：点赞、收藏、倍速、清晰度、选集
        // 与进度条/时间同排，必须一起向下收起。它们不是左右侧栏——左右侧栏只有
        // 亮度（左）与锁定/音量（右），否则视觉上会横着滑走，跟底栏脱节。
        let bottomGroup: [UIView] = [
            bottomScrimView, subtitleLabel, barPlayButton,
            currentTimeLabel, totalTimeLabel, progressTrack, progressDot,
            likeButton, saveButton, rateButton, qualityButton, episodeButton
        ]
        let leftGroup: [UIView] = [brightnessButton]
        let rightGroup: [UIView] = [lockButton, volumeButton]

        func layoutRect(_ view: UIView) -> CGRect {
            layoutRects[ObjectIdentifier(view)] ?? view.frame
        }
        func union(_ views: [UIView]) -> CGRect {
            views.reduce(CGRect.null) { $0.union(layoutRect($1)) }
        }
        func apply(_ views: [UIView], transform: CGAffineTransform) {
            for view in views where view.transform != transform {
                view.transform = transform
            }
        }
        guard !visible else {
            apply(topGroup + bottomGroup + leftGroup + rightGroup, transform: .identity)
            playPauseButton.transform = .identity
            return
        }

        let top = union(topGroup)
        let bottom = union(bottomGroup)
        let left = union(leftGroup)
        let right = union(rightGroup)
        let gap: CGFloat = 8
        apply(topGroup, transform: CGAffineTransform(
            translationX: 0, y: geometry.visibleTop - top.maxY - gap))
        apply(bottomGroup, transform: CGAffineTransform(
            translationX: 0, y: geometry.visibleBottom - bottom.minY + gap))
        apply(leftGroup, transform: CGAffineTransform(
            translationX: -left.maxX - gap, y: 0))
        apply(rightGroup, transform: CGAffineTransform(
            translationX: bounds.width - right.minX + gap, y: 0))
        playPauseButton.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
    }

    // MARK: 布局（横屏本地坐标，Auto Layout constraints）

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if DEBUG
        // 用户实报的偶发画面异常只能靠「事后翻帧」定位：离屏即停
        // （抓帧在 layoutSubviews 里按几何启停，见下；-noFrameRing 可关）。
        if window == nil { DebugFrameRing.stop(reason: "detached") }
        #endif
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        #if DEBUG
        // 抓帧启停放在布局期：didMoveToWindow 时本层 bounds 还是 .zero（几何没算），
        // 用 bounds 判横屏会永远不成立。start 内部幂等，重复调用无副作用。
        if window != nil, bounds.width > bounds.height, bounds.height > 100 {
            DebugFrameRing.start(host: "PlayerFullscreenControlsView")
            DebugFrameRing.context = { [weak self] in
                guard let self else { return "gone" }
                return "chrome=\(self.isChromeVisible) scrub=\(self.playback.isScrubbing) "
                    + "clean=\(self.playback.isCleanScreen) play=\(self.playPauseButton.alpha) "
                    + "pill=\(String(format: "%.2f", self.adjustPill.alpha)) "
                    + "bubble=\(!self.previewBubble.isHidden)"
            }
        }
        #endif
        let w = bounds.width
        // 容器足迹=视频整幅矩形，横屏时两侧溢出屏幕被裁；本地 y 的中央 screenShort 段才是
        // 屏幕可见区。几何换算与抽屉共用 FullscreenLayoutGeometry，避免两处漂移
        let screenSize = window?.bounds.size ?? .zero
        let geo = FullscreenLayoutGeometry(containerSize: bounds.size,
                                           localInsets: localInsets,
                                           screenSize: screenSize)
        let spill = geo.spill
        let s = min(geo.sx, geo.sy)
        /// 画布 x（844 长轴）→ 容器 x
        func X(_ designX: CGFloat) -> CGFloat { geo.X(designX) }
        /// 画布 y（390 短轴）→ 容器 y
        func Y(_ designY: CGFloat) -> CGFloat { geo.Y(designY) }

        // 压暗层
        applyRectConstraints(CGRect(x: 0, y: 0, width: w, height: min(Y(96), bounds.height)), for: topScrimView)
        topScrim.frame = topScrimView.bounds
        applyRectConstraints(CGRect(x: 0, y: Y(250), width: w, height: max(bounds.height - Y(250), 1)), for: bottomScrimView)
        bottomScrim.frame = bottomScrimView.bounds

        // ── 顶栏 ──
        // 返回：18×20，左缘钉 X(edge)，命中区 44
        applyRectConstraints(centered(at: CGPoint(x: X(M.edge) + 9, y: Y(M.topRowMidY)), size: 44), for: backButton)
        applyRectConstraints(CGRect(x: (44 - 18) / 2, y: (44 - 20) / 2, width: 18, height: 20), for: backGlyph, in: backButton)
        // 剧名与集数：左缘 122（返回墨迹右缘 + 6），右缘不撞更多按钮。
        // 字号由 13 提到 16（2026-11-15 用户实报「太小了」），高度随之放大并保持中心在顶栏中线
        let titleLeft = X(122)
        let titleRight = X(M.edgeRight - 20)
        let titleH = 22 * s
        applyRectConstraints(CGRect(x: titleLeft, y: Y(M.topRowMidY) - titleH / 2,
                              width: max(titleRight - titleLeft, 40), height: titleH), for: titleLabel)
        titleLabel.font = Self.serifFont(16 * s, weight: .medium)
        // 更多：16×20，**墨迹**右缘钉 X(edgeRight)（⋮ 圆点窄，盒子补 moreInkInset），命中区 44
        applyRectConstraints(centered(at: CGPoint(x: X(M.edgeRight + M.moreInkInset) - 8, y: Y(41)), size: 44), for: moreButton)
        applyRectConstraints(CGRect(x: (44 - 16) / 2, y: (44 - 20) / 2, width: 16, height: 20), for: moreGlyph, in: moreButton)

        // ── 中部 ──
        // 亮度：26×26，左缘钉 X(edge)，命中区 44
        applyRectConstraints(centered(at: CGPoint(x: X(M.edge) + 13, y: Y(193)), size: 44), for: brightnessButton)
        applyRectConstraints(CGRect(x: (44 - 26) / 2, y: (44 - 26) / 2, width: 26, height: 26), for: brightnessGlyph, in: brightnessButton)
        // 暂停/播放：画布 48×48 @(398,174)，命中区 48（本身够大，不再扩）
        applyRectConstraints(CGRect(x: X(398), y: Y(174), width: 48 * s, height: 48 * s), for: playPauseButton)
        applyRectConstraints(CGRect(origin: .zero, size: CGSize(width: 48 * s, height: 48 * s)), for: playPauseGlyph, in: playPauseButton)
        playPauseGlyph.glyphScale = s
        // 锁 / 音量：44×44，右缘钉 X(edgeRight)（画布 734+44=778 时右留白只有 66，和其他行不齐）
        let sideBox = 44 * s
        applyRectConstraints(CGRect(x: X(M.edgeRight) - sideBox, y: Y(118), width: sideBox, height: sideBox), for: lockButton)
        applyRectConstraints(CGRect(origin: .zero, size: CGSize(width: sideBox, height: sideBox)), for: lockGlyph, in: lockButton)
        applyRectConstraints(CGRect(x: X(M.edgeRight) - sideBox, y: Y(172), width: sideBox, height: sideBox), for: volumeButton)
        applyRectConstraints(CGRect(origin: .zero, size: CGSize(width: sideBox, height: sideBox)), for: volumeGlyph, in: volumeButton)
        lockGlyph.glyphScale = s
        volumeGlyph.glyphScale = s
        brightnessGlyph.glyphScale = s

        // 字幕：画布 184×33 @(326,330)，水平居中
        let subtitleW = min(184 * geo.sx, w - 40)
        applyRectConstraints(CGRect(x: (w - subtitleW) / 2, y: Y(330), width: subtitleW, height: 33 * s), for: subtitleLabel)
        subtitleLabel.font = Self.sansFont(23 * s, weight: .bold)

        // ── 底栏 ──
        // 播放/暂停：20×20，左缘钉 X(edge)（整行左端 = 左边距线），命中区 44
        applyRectConstraints(centered(at: CGPoint(x: X(M.edge) + 10, y: Y(320)), size: 44), for: barPlayButton)
        let barGlyphRect = CGRect(x: (44 - 20) / 2, y: (44 - 20) / 2, width: 20, height: 20)
        applyRectConstraints(barGlyphRect, for: barPlayPauseGlyph, in: barPlayButton)
        barPlayPauseGlyph.glyphScale = s
        // 当前时间：右对齐，贴轨道左端 -timeGap（盒宽 70 以容 1:23:45）
        let timeW = 70 * geo.sx
        currentTimeLabel.textAlignment = .right
        applyRectConstraints(CGRect(x: X(M.trackLeading - M.timeGap) - timeW,
                              y: Y(311), width: timeW, height: 14 * s), for: currentTimeLabel)
        currentTimeLabel.font = Self.monoFont(11 * s)
        // 总时长：右对齐，墨迹右缘钉 X(edgeRight) —— 整行右端 = 右边距线。
        // 盒宽按时长文字实测宽度（00:24 与 1:23:45 不一样），这样轨道右端能恒留 timeGap
        totalTimeLabel.font = Self.monoFont(11 * s)
        totalTimeLabel.textAlignment = .right
        let totalW = ceil(totalTimeLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                            height: 14 * s)).width)
        applyRectConstraints(CGRect(x: X(M.edgeRight) - totalW, y: Y(311),
                              width: totalW, height: 14 * s), for: totalTimeLabel)
        // 进度轨道：左端 166，右端 = 时长墨迹左缘 - timeGap
        let trackX = X(M.trackLeading)
        let trackRight = X(M.edgeRight) - totalW - X(M.timeGap)
        let trackW = max(trackRight - trackX, 1)
        let trackH = max(2 * s, 2)
        applyRectConstraints(CGRect(x: trackX, y: Y(M.trackY), width: trackW, height: trackH), for: progressTrack)
        progressTrack.layer.cornerRadius = trackH / 2
        // 拖动预览（2026-11-16 手势 A 档）：松手才 seek，拖动中填充/圆点先走到目标位
        let shownProgress = previewFraction ?? progress
        let fillW = min(max(shownProgress, 0), 1) * trackW
        applyRectConstraints(CGRect(x: 0, y: 0, width: fillW, height: trackH), for: progressFill, in: progressTrack)
        progressFill.layer.cornerRadius = trackH / 2
        // 圆点 8×8：中心落在轨道中线上
        let dotSize = max(8 * s, 8)
        applyRectConstraints(CGRect(x: trackX + fillW - dotSize / 2,
                              y: Y(M.trackY) + trackH / 2 - dotSize / 2,
                              width: dotSize, height: dotSize), for: progressDot)
        progressDot.layer.cornerRadius = dotSize / 2

        // 控件收起时的细进度线：置于可见屏幕带底缘内侧，不与完整控制层的主轨重叠。
        // 取当前真实播放进度（非 previewFraction），避免松手预览残影留在线上。
        let miniX = X(M.edge)
        let miniRight = X(M.edgeRight)
        let miniH = max(2 * s, 2)
        let miniY = geo.visibleBottom - max(localInsets.bottom, 6 * s) - miniH
        applyRectConstraints(CGRect(x: miniX, y: miniY,
                              width: max(miniRight - miniX, 1), height: miniH), for: miniProgressTrack)
        miniProgressTrack.layer.cornerRadius = miniH / 2
        applyRectConstraints(CGRect(x: 0, y: 0,
                                      width: max(miniRight - miniX, 1) * min(max(progress, 0), 1),
                                      height: miniH), for: miniProgressFill, in: miniProgressTrack)
        miniProgressFill.layer.cornerRadius = miniH / 2

        // 预览气泡：中心 x = 目标点在轨道上的位置（钳进屏幕带防出屏），
        // 底缘在时间行（Y(311)）上方 4pt；宽按文字实测 + 16 内边距
        if !previewBubble.isHidden {
            let textW = ceil(previewBubble.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                               height: 16)).width)
            let bubbleW = min(max(textW + 16, 44), trackW)
            let bubbleH = 22 * s
            let centerX = min(max(trackX + shownProgress * trackW, trackX + bubbleW / 2),
                              trackRight - bubbleW / 2)
            let bubbleY = Y(M.trackY) - bubbleH - 6
            applyRectConstraints(CGRect(x: centerX - bubbleW / 2,
                                      y: bubbleY,
                                      width: bubbleW, height: bubbleH),
                               for: previewBubble)

            // 缩略图压在气泡上方，同宽居中；还没生成出来就只显示气泡
            if !previewThumb.isHidden {
                let thumbW = 120 * s
                let thumbH = 68 * s
                applyRectConstraints(CGRect(x: centerX - thumbW / 2,
                                          y: bubbleY - thumbH - 6,
                                          width: thumbW, height: thumbH),
                                   for: previewThumb)
                previewThumb.layer.cornerRadius = 4 * s
            }
        }

        // 亮度/音量指示浮层：屏幕带水平居中，y 挂在顶栏（Y(40)）与中部大钮（Y(174)）之间
        adjustLabel.font = Self.sansFont(12 * s, weight: .regular)
        previewBubble.font = Self.monoFont(11 * s)
        layoutAdjustPill(centerY: Y(100), pillH: 28 * s)
        // 长按 2x 提示：竖屏画布 y300 在横屏短轴上按同一比例落到 y130
        let ffW = 150 * s
        let ffH = 34 * s
        applyRectConstraints(CGRect(x: bounds.midX - ffW / 2, y: Y(130),
                                    width: ffW, height: ffH), for: fastForwardPill)

        // 点赞 / 收藏：只留图标（数字已移除）。左缘钉 X(edge)；
        // 点赞 × M.actionIconScale，收藏再 ×1.2（星形墨迹天生偏小）
        layoutAction(button: likeButton, glyph: likeGlyph, glyphScale: M.actionIconScale,
                     designX: M.edge, designMidY: M.actionMidY, scale: s, X: X, Y: Y)
        layoutAction(button: saveButton, glyph: saveGlyph, glyphScale: M.saveIconScale,
                     designX: 176, designMidY: M.actionMidY, scale: s, X: X, Y: Y)

        // 右栏工具：倍速 @596 / 1080P @658 按画布原位，选集右缘钉 X(edgeRight)
        layoutTool(rateButton, designX: 596, designW: 24, scale: s, X: X, Y: Y)
        layoutTool(qualityButton, designX: 658, designW: 36, scale: s, X: X, Y: Y)
        layoutToolTrailing(episodeButton, scale: s, X: X, Y: Y)

        // safe area / 横屏方向变化后重新计算边缘位移；日常进度 tick 下 transform 相同，
        // applyChromeMotion 内的相等判断会避免每秒重启一次动画。
        applyChromeMotion(visible: isChromeVisible, geometry: geo)

        // 一次性布局对账日志（排障用，按约定保留）
        if !didLogLayout {
            didLogLayout = true
            print("PLAYER_DBG [CHECK] fullscreenControls bounds=\(bounds) spill=\(spill) "
                  + "s=\(String(format: "%.3f", s)) track=\(layoutRects[ObjectIdentifier(progressTrack)] ?? .zero) "
                  + "insets=\(localInsets)")
        }
        #if DEBUG
        // 启动参数 `-playerDumpTree`：布局落定后把每个控件打一遍（本地坐标 + 窗口坐标），
        // 用来把「截图里看到的像素」和「代码里的设计坐标」对上，别再靠肉眼估位置。
        if !didDumpAllFrames, bounds.width > 0, bounds.height > 0,
           ProcessInfo.processInfo.arguments.contains("-playerDumpTree") {
            didDumpAllFrames = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.debugDumpAllFrames(reason: "afterLayout")
            }
        }
        #endif
    }

    #if DEBUG
    /// 全量转储（含 alpha=0 / hidden 的视图）：本地 frame、屏幕 frame（旋转+位移后）、alpha。
    /// 屏幕 frame 是关键 —— 容器自转 90°，本地坐标读者得自己换算，容易算错方向。
    func debugDumpAllFrames(reason: String) {
        guard let window else {
            print("PLAYER_DBG [Fullscreen] allFrames SKIP reason=noWindow src=\(reason)")
            return
        }
        func r(_ rect: CGRect) -> String {
            String(format: "(%.1f,%.1f,%.1f,%.1f)", rect.minX, rect.minY, rect.width, rect.height)
        }
        print("PLAYER_DBG [Fullscreen] allFrames begin src=\(reason) controlsBounds=\(r(bounds)) "
              + "insets=\(localInsets) window=\(r(window.bounds)) chome=\(isChromeVisible)")
        for (name, view) in orderedDumpTargets() {
            let screenFrame = view.convert(view.bounds, to: window)
            print("PLAYER_DBG [Fullscreen] allFrames \(name) "
                  + "\(String(describing: type(of: view))) "
                  + "local=\(r(view.frame)) screen=\(r(screenFrame)) "
                  + "alpha=\(String(format: "%.2f", view.alpha)) hidden=\(view.isHidden) "
                  + "transform=\(view.transform == .identity ? "I" : "\(view.transform)")")
        }
        print("PLAYER_DBG [Fullscreen] allFrames end src=\(reason)")
    }

    /// 收起态「屏幕中央还剩什么」的紧凑一行审计（2026-12-02 用户实报：
    /// 偶尔画面中央出现两条竖线、其余 UI 都不见了）。
    /// 只列**落在窗口可见区内**且 alpha>0.01 的控件，带名字与屏幕坐标，
    /// 一眼能分清残影属于哪个控件（例如 playPause 的暂停双竖条）。
    private func debugDumpLeftovers(reason: String) {
        let items = debugVisibleNow()
        let itemText = items.joined(separator: " ")
        print("PLAYER_DBG [CHECK] hidden leftover src=\(reason) chrome=\(isChromeVisible) "
              + "cleanScreen=\(playback.isCleanScreen) play=\(playPauseButton.alpha) "
              + "glyphPlaying=\(playPauseGlyph.isPlaying) count=\(items.count) "
              + "items=[\(itemText)]")
    }

    /// 「此刻屏幕上还看得见哪些控件」。与 debugDumpVisibleTree 的区别：
    /// 只查本层（控件层）的直接子视图 + 窗口顶层容器，一行打完；
    /// 且按 **layer.presentation().opacity** 判可见 —— 模型 alpha 已置 0、
    /// 但动画被打断/被替换时屏幕上可能还留着旧内容，那是「偶尔残留」的典型成因。
    private func debugVisibleNow() -> [String] {
        guard let window else { return ["NO_WINDOW"] }
        let win = window.bounds
        let names = Dictionary(uniqueKeysWithValues: orderedDumpTargets().map {
            (ObjectIdentifier($0.1), $0.0)
        })
        func describe(_ view: UIView, label: String) -> String? {
            guard let shown = effectivePresentationOpacity(view), shown > 0.01 else { return nil }
            let r = view.convert(view.bounds, to: window)
            guard r.width > 1, r.height > 1, r.intersects(win) else { return nil }
            let rectText = String(format: "(%.1f,%.1f,%.1fx%.1f)op%.2f",
                                  r.minX, r.minY, r.width, r.height, shown)
            return label + rectText
        }
        var out: [String] = []
        for sub in subviews {
            let label = names[ObjectIdentifier(sub)] ?? "?<\(type(of: sub))>"
            if let text = describe(sub, label: label) { out.append(text) }
        }
        // 窗口顶层只报「意外」视图：容器与转场层恒在，报进来只是噪声
        // （自身祖先链上的都不算，避免把视频/播放容器当成残留）。
        for sub in window.subviews {
            let className = String(describing: type(of: sub))
            if className == "UITransitionView" || className == "FullscreenPlayerView" { continue }
            if selfIsInside(sub) { continue }
            if let text = describe(sub, label: "win.\(className)") { out.append(text) }
        }
        return out
    }

    /// 沿祖先链累乘 presentation opacity（并尊重 isHidden）：
    /// 父视图动画中/被藏起来时，子视图自身 alpha=1 也不代表看得见。
    /// self 是否在这个视图的子树里（用来跳过「自己的祖先/容器」）
    private func selfIsInside(_ view: UIView) -> Bool {
        var cursor: UIView? = self
        while let cur = cursor {
            if cur === view { return true }
            cursor = cur.superview
        }
        return false
    }

    private func effectivePresentationOpacity(_ view: UIView) -> CGFloat? {
        var opacity: CGFloat = 1
        var cursor: UIView? = view
        while let cur = cursor {
            if cur.isHidden { return nil }
            let shown = cur.layer.presentation().map { CGFloat($0.opacity) } ?? cur.alpha
            opacity *= shown
            if opacity <= 0.01 { return nil }
            if cur === self { break }
            cursor = cur.superview
        }
        return opacity
    }

    // MARK: 收起态残留监视（DEBUG）

    /// 用户实报（2026-12-02）「偶尔屏幕中间出现两条竖线、其他 UI 都消失」，
    /// 触发时机随机（很可能紧跟一次手势打断的显隐动画），点探针抓不到。
    /// 改为收起期间后台定时扫，只在可见集合**变化**时打一行，稳态不刷屏。
    private func startHiddenWatch() {
        guard hiddenWatchTimer == nil else { return }
        hiddenWatchLast = ""
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.tickHiddenWatch()
        }
        RunLoop.main.add(timer, forMode: .common)
        hiddenWatchTimer = timer
        print("PLAYER_DBG [CHECK] hiddenWatch start interval=0.4")
    }

    private func stopHiddenWatch(reason: String) {
        guard let timer = hiddenWatchTimer else { return }
        timer.invalidate()
        hiddenWatchTimer = nil
        print("PLAYER_DBG [CHECK] hiddenWatch stop reason=\(reason) "
              + "lastNonEmpty=\(hiddenWatchLast.isEmpty ? "none" : hiddenWatchLast)")
        hiddenWatchLast = ""
    }

    private func tickHiddenWatch() {
        guard window != nil else { stopHiddenWatch(reason: "detached"); return }
        guard !isChromeVisible else { stopHiddenWatch(reason: "chromeVisible"); return }
        let items = debugVisibleNow()
        let text = items.joined(separator: " ")
        guard text != hiddenWatchLast else { return }
        hiddenWatchLast = text
        var surface = "none"
        if let container = superview {
            let r = container.convert(container.bounds, to: window)
            surface = String(format: "container(%.1f,%.1f,%.1fx%.1f)",
                             r.minX, r.minY, r.width, r.height)
        }
        print("PLAYER_DBG [CHECK] hiddenWatch tick count=\(items.count) \(surface) items=[\(text)]")
    }

    /// 转储顺序：按视觉分组，日志好读；名字一起打，免得对着行号数（2026-12-02）
    private func orderedDumpTargets() -> [(String, UIView)] {        [("topScrim", topScrimView), ("back", backButton), ("title", titleLabel),
         ("more", moreButton), ("brightness", brightnessButton), ("playPause", playPauseButton),
         ("lock", lockButton), ("volume", volumeButton), ("botScrim", bottomScrimView),
         ("barPlay", barPlayButton), ("curTime", currentTimeLabel), ("track", progressTrack),
         ("dot", progressDot), ("mini", miniProgressTrack), ("totalTime", totalTimeLabel),
         ("like", likeButton), ("save", saveButton), ("rate", rateButton),
         ("quality", qualityButton), ("episode", episodeButton), ("subtitle", subtitleLabel),
         ("bubble", previewBubble), ("thumb", previewThumb), ("adjustPill", adjustPill),
         ("ffPill", fastForwardPill)]
    }
    #endif

    // MARK: 布局辅助

    private struct RectConstraints {
        let leading: NSLayoutConstraint
        let top: NSLayoutConstraint
        let width: NSLayoutConstraint
        let height: NSLayoutConstraint
    }
    private var rectConstraints: [ObjectIdentifier: RectConstraints] = [:]
    /// Layout coordinates are kept separately from rendered frames because the containing
    /// controls may have a slide transform while AVPlayer progress ticks request new layout.
    private var layoutRects: [ObjectIdentifier: CGRect] = [:]

    /// Express the design-canvas placement as Auto Layout constraints. Canvas-derived constants
    /// still preserve the measured 844×390 geometry, while constraints own every UIView's layout;
    /// transforms only animate the edge groups and never rewrite layout constraints.
    private func applyRectConstraints(_ rect: CGRect, for view: UIView, in parent: UIView? = nil) {
        let container = parent ?? self
        let key = ObjectIdentifier(view)
        layoutRects[key] = rect
        if let c = rectConstraints[key] {
            if abs(c.leading.constant - rect.minX) > 0.01 { c.leading.constant = rect.minX }
            if abs(c.top.constant - rect.minY) > 0.01 { c.top.constant = rect.minY }
            if abs(c.width.constant - rect.width) > 0.01 { c.width.constant = rect.width }
            if abs(c.height.constant - rect.height) > 0.01 { c.height.constant = rect.height }
            return
        }

        view.translatesAutoresizingMaskIntoConstraints = false
        let c = RectConstraints(
            leading: view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: rect.minX),
            top: view.topAnchor.constraint(equalTo: container.topAnchor, constant: rect.minY),
            width: view.widthAnchor.constraint(equalToConstant: rect.width),
            height: view.heightAnchor.constraint(equalToConstant: rect.height))
        NSLayoutConstraint.activate([c.leading, c.top, c.width, c.height])
        rectConstraints[key] = c
    }

    /// 亮度/音量胶囊按当前文字实测宽度重排：文字变化时立即调用，不等下一次全屏 layout，
    /// 避免 9%→10%→100% 时旧宽度把新文本截成「…」。
    private func layoutAdjustPill(centerY: CGFloat, pillH: CGFloat) {
        guard bounds.width > 0, pillH > 0 else { return }
        let textW = ceil(adjustLabel.sizeThatFits(
            CGSize(width: CGFloat.greatestFiniteMagnitude, height: 18)).width)
        let maxW = min(bounds.width - 40, 200)
        let pillW = min(max(textW + 24, 64), maxW)
        applyRectConstraints(CGRect(x: bounds.midX - pillW / 2, y: centerY - pillH / 2,
                                  width: pillW, height: pillH), for: adjustPill)
        applyRectConstraints(CGRect(x: 12, y: (pillH - 18) / 2,
                                  width: pillW - 24, height: 18),
                           for: adjustLabel, in: adjustPill)
    }

    private func centered(at center: CGPoint, size: CGFloat) -> CGRect {
        CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
    }

    private func layoutAction(button: UIButton, glyph: FullscreenGlyphView,
                              glyphScale: CGFloat,
                              designX: CGFloat, designMidY: CGFloat,
                              scale s: CGFloat,
                              X: (CGFloat) -> CGFloat, Y: (CGFloat) -> CGFloat) {
        // 画布：图标 18，命中区图标 +10。数字已移除，整体只有一枚图标。
        // 放大倍数由调用方给（点赞 M.actionIconScale / 收藏 M.saveIconScale）
        let iconSize = 18 * glyphScale * s
        let pad = 5 * s
        let midY = Y(designMidY)
        applyRectConstraints(CGRect(x: X(designX) - pad, y: midY - iconSize / 2 - pad,
                              width: iconSize + pad * 2, height: iconSize + pad * 2), for: button)
        applyRectConstraints(CGRect(x: pad, y: pad, width: iconSize, height: iconSize),
                           for: glyph, in: button)
        glyph.glyphScale = s * glyphScale
    }

    private func layoutTool(_ button: UIButton, designX: CGFloat, designW: CGFloat,
                            scale s: CGFloat,
                            X: (CGFloat) -> CGFloat, Y: (CGFloat) -> CGFloat) {
        let midY = Y(M.toolMidY)
        // 命中区 60×40，文字按画布原位
        applyRectConstraints(CGRect(x: X(designX) - 12, y: midY - 20,
                              width: max(designW * s, 24) + 24, height: 40), for: button)
        button.titleLabel?.font = button.titleLabel?.font.withSize(12 * s)
    }

    /// 右缘钉死版：文字整体右对齐到 X(edgeRight)（选集这种贴右边距线的工具用）
    private func layoutToolTrailing(_ button: UIButton, scale s: CGFloat,
                                    X: (CGFloat) -> CGFloat, Y: (CGFloat) -> CGFloat) {
        button.titleLabel?.font = button.titleLabel?.font.withSize(12 * s)
        let textW = ceil(button.titleLabel?.intrinsicContentSize.width ?? 24 * s)
        let hitW = max(textW + 24, 44)
        button.contentHorizontalAlignment = .right
        applyRectConstraints(CGRect(x: X(M.edgeRight) - hitW, y: Y(M.toolMidY) - 20,
                              width: hitW, height: 40), for: button)
    }

    // MARK: 动作

    #if DEBUG
    /// 样张定帧：模拟器点不了「更多」三点，直接走同一回调打开自定义 popup。
    func debugOpenMoreMenu() {
        onMore?(moreButton)
    }
    #endif

    @objc private func backTapped() {
        print("PLAYER_DBG [Fullscreen] back icon → exitFullscreen")
        onBack?()
    }

    @objc private func moreTapped() {
        print("PLAYER_DBG [Fullscreen] more tap → menu")
        keepVisible()
        onMore?(moreButton)
    }

    @objc private func brightnessTapped() {
        // 2026-11-16 用户拍板：删掉「一键最亮 ↔ 还原」——行业无此交互（亮度靠左半屏
        // 竖滑渐变，已实现），按钮点击回归原语义：只续期控制层显示。icon 与按钮保留，
        // 用户另有用途；后续接什么行为由用户定
        keepVisible()
    }

    @objc private func playPauseTapped() {
        print("PLAYER_DBG [CHECK] fullscreen playPause tap → togglePlayback")
        playback.togglePlayback()
        keepVisible()
    }

    @objc private func lockTapped() {
        print("PLAYER_DBG [Fullscreen] lock tap locked=\(!playback.isFullscreenLocked)")
        playback.isFullscreenLocked.toggle()
        lockGlyph.isLocked = playback.isFullscreenLocked
        // 锁定后控件一律不显示（含点按呼出），由 updateVisibility 统一裁决
        userVisible = false
        hideWork?.cancel()
        updateVisibility(animated: true)
        // 解锁瞬间给一次呼出（否则解开后整层空白，用户以为卡了）
        if !playback.isFullscreenLocked { showTransient() }
    }

    @objc private func volumeTapped() {
        print("PLAYER_DBG [CHECK] fullscreen volume tap → isMuted=\(!playback.isMuted)")
        playback.isMuted.toggle()
        keepVisible()
    }

    @objc private func barPlayTapped() {
        print("PLAYER_DBG [CHECK] fullscreen bar play/pause tap → togglePlayback (isPlaying=\(playback.isPlaying))")
        playback.togglePlayback()
        keepVisible()
    }

    // 抽屉类按钮：**先续期再开抽屉**。openDrawer 内部会 hideTransient（抽屉自带关闭、
    // 解锁钮也不叠上去）——倒过来写会让控制层在抽屉上方立刻又冒出来（2026-11-22 日志实证：
    // drawer open → visible=false → 下一行 visible=true）。
    @objc private func rateTapped() {
        print("PLAYER_DBG [Fullscreen] rate tap → rate drawer")
        keepVisible()
        onRateTapped?()
    }

    @objc private func qualityTapped() {
        print("PLAYER_DBG [Fullscreen] quality tap")
        keepVisible()
        onQualityTapped?()
    }

    @objc private func episodeTapped() {
        print("PLAYER_DBG [Fullscreen] episode tap → episode drawer")
        keepVisible()
        onEpisodeTapped?()
    }

    @objc private func likeTapped() {
        print("PLAYER_DBG [CHECK] fullscreen like tap → \(!playback.liked)")
        playback.liked.toggle()
        keepVisible()
    }

    @objc private func saveTapped() {
        print("PLAYER_DBG [CHECK] fullscreen save tap → \(!playback.saved)")
        playback.saved.toggle()
        keepVisible()
    }

    // MARK: 外部数据注入（控制器在进入/切集时调用）

    /// 剧名与集数（画布 22:16「都重生了谁谈恋爱啊第一季  第8集」，两空格分隔）
    func updateTitle(series: String, index: Int) {
        titleLabel.text = "\(series)  第\(index)集"
    }

    /// 字幕（画布 22:40）：无字幕轨时整块隐藏
    func updateSubtitle(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitleLabel.text = (trimmed?.isEmpty == false) ? trimmed : nil
        subtitleLabel.isHidden = subtitleLabel.text == nil
    }

    // MARK: 字体与文案

    /// 衬线（画布用 Noto Serif SC；未内置字体时退回系统衬线，与 DWFont.serif 同口径）
    static func serifFont(_ size: CGFloat, weight: UIFont.Weight) -> UIFont {
        if let descriptor = UIFont.systemFont(ofSize: size, weight: weight)
            .fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    static func sansFont(_ size: CGFloat, weight: UIFont.Weight) -> UIFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func monoFont(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    // MARK: 图标构件（按画布几何绘制，尺寸随 glyphScale 缩放）
    //
    // 全部用 CGContext 直绘（不用 SwiftUI 的 Path / StrokeStyle——那是 SwiftUI 类型，
    // 在 UIKit 的 CGContext 闭包里不可用）。坐标一律取画布设计值 × 容器换算系数 s。

    /// 描边一条路径（统一 round cap/join：画布全部图标都是圆头线）
    private static func stroke(_ ctx: CGContext, _ path: CGPath, _ color: UIColor,
                               width: CGFloat, cap: CGLineCap = .round) {
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.setLineCap(cap)
        ctx.strokePath()
    }

    /// 填充一条路径
    private static func fill(_ ctx: CGContext, _ path: CGPath, _ color: UIColor) {
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }

    static func makeBackGlyph() -> FullscreenGlyphView {
        // 画布 22:15：7×14 的 V 形箭臂，描边 1.8
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 18
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 11.5 * s, y: 3 * s))
            path.addLine(to: CGPoint(x: 4.5 * s, y: 10 * s))
            path.addLine(to: CGPoint(x: 11.5 * s, y: 17 * s))
            stroke(ctx, path, color, width: 1.8 * s)
        }
    }

    static func makeMoreGlyph() -> FullscreenGlyphView {
        // 画布 22:21：三枚 2.8 圆点，竖向 y=2.6 / 8.6 / 14.6
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 16
            for y in [2.6, 8.6, 14.6] {
                let rect = CGRect(x: (16 - 2.8) / 2 * s, y: y * s,
                                  width: 2.8 * s, height: 2.8 * s)
                fill(ctx, CGPath(ellipseIn: rect, transform: nil), color)
            }
        }
    }

    static func makeBrightnessGlyph() -> FullscreenGlyphView {
        // 画布 22:25：日心 9.2 @(8.4,8.4) + 8 条射线到 20.8，描边 1.7
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 26
            let core = CGRect(x: 8.4 * s, y: 8.4 * s, width: 9.2 * s, height: 9.2 * s)
            stroke(ctx, CGPath(ellipseIn: core, transform: nil), color, width: 1.7 * s)
            let c = CGPoint(x: 13 * s, y: 13 * s)
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                let ray = CGMutablePath()
                ray.move(to: CGPoint(x: c.x + cos(a) * 7.6 * s, y: c.y + sin(a) * 7.6 * s))
                ray.addLine(to: CGPoint(x: c.x + cos(a) * 10.4 * s, y: c.y + sin(a) * 10.4 * s))
                stroke(ctx, ray, color, width: 1.7 * s)
            }
        }
    }

    static func makeLockGlyph() -> LockGlyphView {
        LockGlyphView()
    }

    static func makeVolumeGlyph() -> VolumeGlyphView {
        VolumeGlyphView()
    }

    static func makeHeartGlyph() -> FullscreenGlyphView {
        // 画布 22:50：18×18 内 14×12 实心心 @(2,3.5)
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 18
            let w = 14 * s, h = 12 * s, x = 2 * s, y = 3.5 * s
            let heart = CGMutablePath()
            heart.move(to: CGPoint(x: x + w / 2, y: y + h))
            heart.addCurve(to: CGPoint(x: x, y: y + h * 0.32),
                           control1: CGPoint(x: x + w * 0.22, y: y + h * 0.78),
                           control2: CGPoint(x: x, y: y + h * 0.58))
            heart.addCurve(to: CGPoint(x: x + w / 2, y: y + h * 0.22),
                           control1: CGPoint(x: x, y: y + h * 0.02),
                           control2: CGPoint(x: x + w * 0.34, y: y - h * 0.06))
            heart.addCurve(to: CGPoint(x: x + w, y: y + h * 0.32),
                           control1: CGPoint(x: x + w * 0.66, y: y - h * 0.06),
                           control2: CGPoint(x: x + w, y: y + h * 0.02))
            heart.addCurve(to: CGPoint(x: x + w / 2, y: y + h),
                           control1: CGPoint(x: x + w, y: y + h * 0.58),
                           control2: CGPoint(x: x + w * 0.78, y: y + h * 0.78))
            heart.closeSubpath()
            fill(ctx, heart, color)
        }
    }

    static func makeStarGlyph() -> FullscreenGlyphView {
        // 画布 22:61：18×18 内 14×13.4 实心五角星 @(2,1.8)
        FullscreenGlyphView { ctx, size, color in
            let s = size.width / 18
            let rect = CGRect(x: 2 * s, y: 1.8 * s, width: 14 * s, height: 13.4 * s)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerR = rect.width / 2
            let innerR = outerR * 0.42
            let star = CGMutablePath()
            for i in 0..<10 {
                let r = i.isMultiple(of: 2) ? outerR : innerR
                let a = -Double.pi / 2 + Double(i) * .pi / 5
                let p = CGPoint(x: center.x + cos(a) * r,
                                y: center.y + sin(a) * r * (rect.height / rect.width))
                if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
            }
            star.closeSubpath()
            fill(ctx, star, color)
        }
    }
}

// MARK: - 可描边图标视图（SwiftUI Canvas 思路的 UIKit 版）

/// 用 CGContext 绘制、随 tintColor 变色的图标。尺寸由外部 frame 决定，
/// glyphScale 用于在容器缩放时同步线宽（画布坐标 1:1 落在 44/48/26 的容器里）。
class FullscreenGlyphView: UIView {
    typealias Draw = (CGContext, CGSize, UIColor) -> Void

    private let draw: Draw
    private let drawsBackground: Bool
    var glyphScale: CGFloat = 1 {
        didSet {
            // layoutSubviews 每次都被 1Hz 进度 tick 触发（progress tick → setNeedsLayout），
            // 没有这个守卫就等于每秒强制重绘全部图标一次（2026-11-15 用户实报「icon 一直在刷」）
            guard glyphScale != oldValue else { return }
            setNeedsDisplay()
        }
    }

    override var tintColor: UIColor! {
        didSet { setNeedsDisplay() }
    }

    init(drawsBackground: Bool = false, draw: @escaping Draw) {
        self.draw = draw
        self.drawsBackground = drawsBackground
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        tintColor = .white
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        // UIKit 绘制上下文本身就是「左上原点、y 向下」，与画布坐标同向——不做翻转。
        // （这里不翻译 CTM：翻一次会把整枚图标上下颠倒）
        if drawsBackground {
            let radius = 11 * (bounds.width / 44)
            DWUIColor.overlayButton.withAlphaComponent(0.42).setFill()
            UIBezierPath(roundedRect: bounds, cornerRadius: radius).fill()
        }
        draw(ctx, bounds.size, tintColor)
    }
}

// MARK: - 播放/暂停图标（单视图按状态重绘）

/// 中部 48 框与底栏 20 框共用一套几何（按框宽等比），**状态变化只重绘、不插拔视图**。
///
/// 以前做成「播放三角 + 暂停双竖条两个视图来回 isHidden」，真机上切换时会闪一帧
/// （2026-11-15 用户实报「点击暂停和播放时 icon 一直在刷」）：两个视图的图层各自做
/// 隐显过渡，中间必然存在一帧「两个都在」或「两个都不在」。单视图重绘没有这个窗口。
final class PlayPauseGlyphView: FullscreenGlyphView {
    /// 基准框宽（48 = 中部大按钮，20 = 底栏小按钮），几何按实际 bounds 等比缩放
    private let box: CGFloat

    /// 播放中 = true（画双竖条）；暂停中 = false（画播放三角）
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            setNeedsDisplay()
        }
    }

    init(box: CGFloat) {
        self.box = box
        super.init(drawsBackground: false) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = bounds.width / box
        ctx.setFillColor(tintColor.cgColor)
        if isPlaying {
            // 暂停双竖条：48 框 = 两条 7×32 r3.5 @x14/27 y8；20 框 = 2.6×11 r1.3 @x6.2/11.2 y4.5
            // （两处都是「框宽的 0.4167 / 0.6667 起手」，按比例写出同一套系数）
            let barW = box * 7 / 48
            let barH = box * 32 / 48
            let barY = box * 8 / 48
            let xs = box == 20 ? [6.2, 11.2] : [14.0, 27.0]
            for x in xs {
                let bar = CGRect(x: x * s, y: barY * s, width: barW * s, height: barH * s)
                let path = CGPath(roundedRect: bar, cornerWidth: barW / 2 * s,
                                  cornerHeight: barW / 2 * s, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }
        } else {
            // 播放三角：48 框 = (16,10)-(36,24)-(16,38)；20 框 = (6,4.5)-(15,10)-(6,15.5)
            let tri = CGMutablePath()
            if box == 20 {
                tri.move(to: CGPoint(x: 6 * s, y: 4.5 * s))
                tri.addLine(to: CGPoint(x: 15 * s, y: 10 * s))
                tri.addLine(to: CGPoint(x: 6 * s, y: 15.5 * s))
            } else {
                tri.move(to: CGPoint(x: 16 * s, y: 10 * s))
                tri.addLine(to: CGPoint(x: 36 * s, y: 24 * s))
                tri.addLine(to: CGPoint(x: 16 * s, y: 38 * s))
            }
            tri.closeSubpath()
            ctx.addPath(tri)
            ctx.fillPath()
        }
    }
}

/// 音量图标（画布 22:36：喇叭 10×18 @(14,13) 描边 2 + 声波；静音时画斜线）
final class VolumeGlyphView: FullscreenGlyphView {
    var isMuted = false {
        didSet { setNeedsDisplay() }
    }

    init() {
        super.init(drawsBackground: true) { _, _, _ in }
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        // UIKit 上下文即「左上原点、y 向下」，与画布同向，不翻转
        let s = bounds.width / 44
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        // 喇叭轮廓（画布 22:36：10×18 @(14,13)，描边 2）
        let horn = CGMutablePath()
        horn.move(to: P(14, 19))
        horn.addLine(to: P(18, 19))
        horn.addLine(to: P(24, 13))
        horn.addLine(to: P(24, 31))
        horn.addLine(to: P(18, 25))
        horn.addLine(to: P(14, 25))
        horn.closeSubpath()
        ctx.addPath(horn)
        ctx.setStrokeColor(tintColor.cgColor)
        ctx.setLineWidth(2 * s)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()
        if isMuted {
            // 静音：一道斜线贯穿（3:36 右侧的声波位置）
            ctx.move(to: P(15, 15))
            ctx.addLine(to: P(31, 31))
            ctx.setStrokeColor(tintColor.cgColor)
            ctx.setLineWidth(2.2 * s)
            ctx.setLineCap(.round)
            ctx.strokePath()
        } else {
            // 声波：7×14 @(28,15) 的两段弧，简化为一段外弧
            ctx.addArc(center: P(24, 22), radius: 9 * s,
                       startAngle: -55 * .pi / 180, endAngle: 55 * .pi / 180, clockwise: false)
            ctx.setStrokeColor(tintColor.cgColor)
            ctx.setLineWidth(1.8 * s)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

/// 锁图标（画布 22:31：底 44 r11 #8C9190 a0.42；锁梁 @(17,11) 描边 2、
/// 锁体 14×13 r2.5 @(15,19) 描边 2、锁孔竖线 3.5）。
/// 锁定态：底换朱砂（#A05243 a0.55）并高亮锁孔，一眼可辨「已经锁上了」
final class LockGlyphView: FullscreenGlyphView {
    var isLocked = false {
        didSet {
            guard isLocked != oldValue else { return }
            setNeedsDisplay()
        }
    }

    init() {
        super.init(drawsBackground: false) { _, _, _ in }
        // 锁定态由自己绘制，但底色的圆角/颜色在 draw 里；这里只需允许交互外的重绘
    }

    required init?(coder: NSCoder) { fatalError("不支持") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = bounds.width / 44

        // 底（画布 a0.42 灰；锁定态换朱砂）
        let bg = isLocked
            ? DWUIColor.overlayCinnabar.withAlphaComponent(0.55)
            : DWUIColor.overlayButton.withAlphaComponent(0.42)
        bg.setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: 11 * s).fill()

        // UIKit 上下文即「左上原点、y 向下」，与画布同向，不翻转
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        ctx.setStrokeColor(tintColor.cgColor)
        ctx.setLineWidth(2 * s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // 锁梁：从 y=19 竖直上升到 y=15，拱过顶部再回到 y=19
        ctx.move(to: P(17, 19))
        ctx.addLine(to: P(17, 15))
        ctx.addArc(center: P(22, 15), radius: 5 * s,
                   startAngle: .pi, endAngle: 0, clockwise: false)
        ctx.addLine(to: P(27, 19))
        ctx.strokePath()
        // 锁体 14×13 r2.5 @(15,19)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 15 * s, y: 19 * s,
                                                     width: 14 * s, height: 13 * s),
                                 cornerRadius: 2.5 * s).cgPath)
        ctx.strokePath()
        // 锁孔竖线
        ctx.move(to: P(22, 24))
        ctx.addLine(to: P(22, 27.5))
        ctx.strokePath()
    }
}
