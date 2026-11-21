import UIKit
import SwiftUI

// MARK: - 播放器「更多」自定义菜单（2026-11-21）
//
// 用户要求：横屏与竖屏的「更多」不再用系统 Menu / UIAlertController，统一成自定义 popup。
// 开源方案调研结论（不引依赖）：
//   - aheze/Popovers：最接近（MIT，SwiftUI/UIKit + anchor），但为单个菜单引入整包不划算；
//   - qusc/SwiftUI-Popover：要求 Swift 6，本项目锁 Swift 5；
//   - exyte/AnchoredPopup：iOS17+、从触发视图生长，依赖同样偏重；
//   - Sheeeeeeeeet / ChidoriMenu：系统菜单/动作表外观，定制仍需重写。
// SwiftUI 侧与下载页排序共用 Components/AnchoredMenu；本文件只保留横屏 UIKit 卡片，
// 几何复用 AnchoredMenuMetrics，配色走播放器墨本。

/// 横屏 UIKit 侧几何/色值；几何与 SwiftUI 侧共用 `AnchoredMenuMetrics`。
enum PlayerMoreMenuStyle {
    static let width = AnchoredMenuMetrics.playerWidth
    static let rowHeight = AnchoredMenuMetrics.playerRowHeight
    static let cornerRadius = AnchoredMenuMetrics.playerCornerRadius
    static let horizontalPadding = AnchoredMenuMetrics.horizontalPadding
    static let iconSize = AnchoredMenuMetrics.iconSize
    static let iconTextGap = AnchoredMenuMetrics.iconTextGap
    static let cardPadding = AnchoredMenuMetrics.cardPadding
    static let anchorGap = AnchoredMenuMetrics.anchorGap

    static let background = DWUIColor.ratePanel.withAlphaComponent(0.97)
    static let border = UIColor.white.withAlphaComponent(0.14)
    static let text = DWUIColor.overlayInk
    static let icon = DWUIColor.overlayInkSub
    static let separator = UIColor.white.withAlphaComponent(0.08)
    static let pressed = UIColor.white.withAlphaComponent(0.08)
}

// MARK: - UIKit（横屏全屏容器）

/// 横屏「更多」：挂在 `PlayerFullscreenControlsView`（随容器旋转）里的锚定卡片。
/// 用 Auto Layout + UIStackView（AGENTS：UIKit 新代码不再手算 frame）。
final class PlayerMoreMenuView: UIView {
    private let items: [AnchoredMenuItem]
    /// 行图标覆盖（item.id → UIImage）：与页面按钮同源时由调用方注入
    private let iconOverrides: [String: UIImage]
    private let card = UIView()
    /// 纸片底与描边都用同一枚带箭头的气泡 Path：卡片自身的 border 会画在子层之上，
    /// 无法被箭头盖住（底部会留一条横线），所以卡片 border 归零、描边交给 CAShapeLayer
    private let fillLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    /// 箭头在右侧（全屏「更多」在顶栏右上，popup 放它左侧）
    private var arrowTipY: CGFloat = 0
    private var sourceView: UIView?
    private var onDismiss: (() -> Void)?
    private var isDismissing = false

    init(items: [AnchoredMenuItem],
         source: UIView,
         iconOverrides: [String: UIImage] = [:],
         onDismiss: (() -> Void)? = nil) {
        self.items = items
        self.iconOverrides = iconOverrides
        self.sourceView = source
        self.onDismiss = onDismiss
        super.init(frame: .zero)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 必须先 addSubview 再 install：约束会跨 source（moreButton）与本视图，
    /// 没有共同祖先时 Auto Layout 会直接抛 NSGenericException（2026-11-21 首次截图实证）。
    func install(in container: UIView) {
        frame = container.bounds
        build(in: container)
    }

    private func build(in container: UIView) {
        // 点空白关闭
        let backdrop = UIControl()
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.10)
        backdrop.addTarget(self, action: #selector(backdropTapped), for: .touchUpInside)
        addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .clear
        // 阴影挂在填充层（卡片自身无底色，挂它算不出轮廓）
        fillLayer.fillColor = PlayerMoreMenuStyle.background.cgColor
        fillLayer.shadowColor = UIColor.black.cgColor
        fillLayer.shadowOpacity = 0.35
        fillLayer.shadowRadius = 18
        fillLayer.shadowOffset = CGSize(width: 0, height: 8)
        strokeLayer.fillColor = UIColor.clear.cgColor
        strokeLayer.strokeColor = PlayerMoreMenuStyle.border.cgColor
        strokeLayer.lineWidth = 1
        card.layer.insertSublayer(fillLayer, at: 0)
        addSubview(card)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        for (index, item) in items.enumerated() {
            let row = PlayerMoreMenuRow(item: item, overrideIcon: iconOverrides[item.id])
            row.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(row)
            row.heightAnchor.constraint(equalToConstant: PlayerMoreMenuStyle.rowHeight).isActive = true

            if index < items.count - 1 {
                let separatorRow = UIView()
                let line = UIView()
                line.backgroundColor = PlayerMoreMenuStyle.separator
                line.translatesAutoresizingMaskIntoConstraints = false
                separatorRow.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(
                        equalTo: separatorRow.leadingAnchor,
                        constant: PlayerMoreMenuStyle.horizontalPadding + 20 + PlayerMoreMenuStyle.iconTextGap),
                    line.trailingAnchor.constraint(equalTo: separatorRow.trailingAnchor),
                    line.topAnchor.constraint(equalTo: separatorRow.topAnchor),
                    line.bottomAnchor.constraint(equalTo: separatorRow.bottomAnchor),
                ])
                stack.addArrangedSubview(separatorRow)
                separatorRow.heightAnchor.constraint(equalToConstant: 1).isActive = true
            }
        }

        // 描边最后加：画在所有行之上，箭头缺口才是一整条连续轮廓
        card.layer.addSublayer(strokeLayer)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor,
                                       constant: PlayerMoreMenuStyle.cardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor,
                                          constant: -PlayerMoreMenuStyle.cardPadding),
            card.widthAnchor.constraint(equalToConstant: PlayerMoreMenuStyle.width),
        ])

        // 2026-11-21 用户要求：popup 放到「更多」按钮**左侧**（原先是下方、右缘对齐），
        // 箭头从卡片右缘指向按钮中线。注意锚点是 44×44 的命中框，可见「⋮」只有 16 宽、
        // 左右各留 14pt —— 直接贴 source.leading 会让箭头离可见图标 25pt（实测截图），
        // 所以卡片右缘压进命中框 3pt，箭头尖点距可见图标约 4.5pt。
        guard let sourceView else { return }
        let trailing = card.trailingAnchor.constraint(
            equalTo: sourceView.leadingAnchor,
            constant: 3)
        trailing.priority = .defaultHigh
        let top = card.topAnchor.constraint(equalTo: sourceView.topAnchor)
        top.priority = .defaultHigh
        NSLayoutConstraint.activate([
            trailing,
            top,
            card.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 8),
            card.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 8),
            card.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8),
        ])

        // 进场：淡入 + 轻微下移
        alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: -6)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 1
            self.card.transform = .identity
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateBubble()
    }

    /// 气泡几何：圆角矩形 + 右缘箭头，箭头尖点对准「更多」按钮中线
    private func updateBubble() {
        let bounds = card.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let half = AnchoredMenuMetrics.arrowWidth / 2
        let arrow = AnchoredMenuMetrics.arrowHeight
        let r = min(PlayerMoreMenuStyle.cornerRadius, min(bounds.width, bounds.height) / 2)
        if let sourceView, sourceView.superview != nil {
            let center = convert(sourceView.center, from: sourceView.superview)
            arrowTipY = center.y - card.frame.minY
        }
        let cy = min(max(arrowTipY, r + half), bounds.height - r - half)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: bounds.width - r, y: 0))
        path.addQuadCurve(to: CGPoint(x: bounds.width, y: r),
                          controlPoint: CGPoint(x: bounds.width, y: 0))
        path.addLine(to: CGPoint(x: bounds.width, y: cy - half))
        path.addLine(to: CGPoint(x: bounds.width + arrow - 0.5, y: cy))
        path.addLine(to: CGPoint(x: bounds.width, y: cy + half))
        path.addLine(to: CGPoint(x: bounds.width, y: bounds.height - r))
        path.addQuadCurve(to: CGPoint(x: bounds.width - r, y: bounds.height),
                          controlPoint: CGPoint(x: bounds.width, y: bounds.height))
        path.addLine(to: CGPoint(x: r, y: bounds.height))
        path.addQuadCurve(to: CGPoint(x: 0, y: bounds.height - r),
                          controlPoint: CGPoint(x: 0, y: bounds.height))
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0),
                          controlPoint: CGPoint(x: 0, y: 0))
        path.close()
        fillLayer.frame = bounds
        strokeLayer.frame = bounds
        fillLayer.path = path.cgPath
        strokeLayer.path = path.cgPath
    }

    func dismiss(animated: Bool) {
        guard !isDismissing else { return }
        isDismissing = true
        let finish = {
            self.removeFromSuperview()
            self.onDismiss?()
            self.onDismiss = nil
        }
        guard animated else {
            finish()
            return
        }
        UIView.animate(withDuration: 0.14, animations: {
            self.alpha = 0
            self.card.transform = CGAffineTransform(translationX: 0, y: -4)
        }, completion: { _ in finish() })
    }

    @objc private func backdropTapped() {
        dismiss(animated: true)
    }

    @objc private func rowTapped(_ sender: PlayerMoreMenuRow) {
        print("PLAYER_DBG [Fullscreen] more menu select \(sender.item.id)")
        dismiss(animated: false)
        sender.item.action()
    }
}

private final class PlayerMoreMenuRow: UIControl {
    let item: AnchoredMenuItem

    init(item: AnchoredMenuItem, overrideIcon: UIImage?) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        // 覆盖图标是已按墨色渲染好的位图，不能再跟 tintColor 走模板着色
        let image = overrideIcon.map { $0.withRenderingMode(.alwaysOriginal) }
            ?? UIImage(systemName: item.icon)
        let icon = UIImageView(image: image)
        icon.tintColor = PlayerMoreMenuStyle.icon
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: PlayerMoreMenuStyle.iconSize).isActive = true

        let label = UILabel()
        label.text = item.title
        label.font = UIFont.systemFont(ofSize: 15)
        label.textColor = PlayerMoreMenuStyle.text
        label.lineBreakMode = .byTruncatingTail

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.spacing = PlayerMoreMenuStyle.iconTextGap
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor,
                                           constant: PlayerMoreMenuStyle.horizontalPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor,
                                            constant: -PlayerMoreMenuStyle.horizontalPadding),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        accessibilityLabel = item.title
        accessibilityTraits = .button
        addTarget(self, action: #selector(pressDown), for: .touchDown)
        addTarget(self, action: #selector(pressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func pressDown() {
        backgroundColor = PlayerMoreMenuStyle.pressed
    }

    @objc private func pressUp() {
        backgroundColor = .clear
    }
}

// MARK: - 行图标桥接

/// 清屏行图标（UIKit 侧）：与竖屏 `OverlayCleanScreenGlyph` 同一套 24 单位坐标——
/// 外框 2.6…21.4 r4.6、箭头 1.5pt 圆头；**改图元时两处必须同步**
///（不用 ImageRenderer：它是 @MainActor API，本项目锁 Swift 5 + GCD，不适合在 UIKit 里引并发标注）。
/// 坐标与 `PlayerOverlayGlyphs.swift` 的 Canvas 逐点一致。
func playerMoreMenuCleanIcon(isClean: Bool, size: CGFloat = 20) -> UIImage {
    let format = UIGraphicsImageRendererFormat.default()
    format.opaque = false
    format.scale = 3
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
    return renderer.image { ctx in
        let c = ctx.cgContext
        let s = size / 24
        c.setStrokeColor(PlayerMoreMenuStyle.icon.cgColor)
        c.setLineWidth(1.5 * s)
        c.setLineCap(.round)
        c.setLineJoin(.round)

        c.addPath(UIBezierPath(roundedRect: CGRect(x: 2.6 * s, y: 2.6 * s,
                                                   width: 18.8 * s, height: 18.8 * s),
                               cornerRadius: 4.6 * s).cgPath)
        c.strokePath()

        let p = UIBezierPath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        func segment(_ a: CGPoint, _ b: CGPoint) {
            p.move(to: a)
            p.addLine(to: b)
        }
        if isClean {
            // 清屏中：箭头朝外（还原界面）
            segment(point(11, 11), point(7.5, 7.5))
            segment(point(7.5, 7.5), point(9.7, 7.5))
            segment(point(7.5, 7.5), point(7.5, 9.7))
            segment(point(13, 13), point(16.5, 16.5))
            segment(point(16.5, 16.5), point(14.3, 16.5))
            segment(point(16.5, 16.5), point(16.5, 14.3))
        } else {
            // 未清屏：两枚箭头相对（向内）
            segment(point(7.5, 7.5), point(11, 11))
            segment(point(11, 11), point(8.8, 11))
            segment(point(11, 11), point(11, 8.8))
            segment(point(16.5, 16.5), point(13, 13))
            segment(point(13, 13), point(15.2, 13))
            segment(point(13, 13), point(13, 15.2))
        }
        c.addPath(p.cgPath)
        c.strokePath()
    }
}
