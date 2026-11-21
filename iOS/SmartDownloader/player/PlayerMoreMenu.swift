import UIKit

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
    private let card = UIView()
    private var sourceView: UIView?
    private var onDismiss: (() -> Void)?
    private var isDismissing = false

    init(items: [AnchoredMenuItem],
         source: UIView,
         onDismiss: (() -> Void)? = nil) {
        self.items = items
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
        card.backgroundColor = PlayerMoreMenuStyle.background
        card.layer.cornerRadius = PlayerMoreMenuStyle.cornerRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = PlayerMoreMenuStyle.border.cgColor
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.35
        card.layer.shadowRadius = 18
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(card)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        for (index, item) in items.enumerated() {
            let row = PlayerMoreMenuRow(item: item)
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

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor,
                                       constant: PlayerMoreMenuStyle.cardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor,
                                          constant: -PlayerMoreMenuStyle.cardPadding),
            card.widthAnchor.constraint(equalToConstant: PlayerMoreMenuStyle.width),
        ])

        // 锚在「更多」按钮下方、右缘对齐；容器不够高时向上翻。
        guard let sourceView else { return }
        let below = card.topAnchor.constraint(
            equalTo: sourceView.bottomAnchor,
            constant: PlayerMoreMenuStyle.anchorGap)
        below.priority = .defaultHigh
        let trailing = card.trailingAnchor.constraint(equalTo: sourceView.trailingAnchor)
        trailing.priority = .defaultHigh
        let bottomLimit = card.bottomAnchor.constraint(
            lessThanOrEqualTo: container.bottomAnchor, constant: -8)
        bottomLimit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            below,
            trailing,
            card.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 8),
            card.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 8),
            bottomLimit,
        ])

        // 进场：淡入 + 轻微下移
        alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: -6)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 1
            self.card.transform = .identity
        }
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

    init(item: AnchoredMenuItem) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(systemName: item.icon))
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
