import AppKit
import Combine

@MainActor
final class ToolToastHost: NSView {
    private let center: ToolToastCenter
    private var observation: AnyCancellable?
    private var cards: [ToolToastCard] = []

    init(center: ToolToastCenter) {
        self.center = center
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        observation = center.$messages.sink { [weak self] messages in
            self?.display(messages)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func layout() {
        super.layout()
        positionCards(animated: false)
    }

    private func display(_ messages: [ToolToastMessage]) {
        let animated = window?.isVisible == true && !ToolMotion.systemReduceMotionEnabled
        let active = Set(messages.map(\.id))
        for card in cards where !active.contains(card.message.id) {
            card.hide(animated: animated)
        }
        let previous = Dictionary(uniqueKeysWithValues: cards.map { ($0.message.id, $0) })
        cards = messages.map { message in
            if let card = previous[message.id] { return card }
            let card = ToolToastCard(message: message, center: center)
            addSubview(card)
            if animated { card.alphaValue = 0 }
            return card
        }
        positionCards(animated: animated)
    }

    private func positionCards(animated: Bool) {
        var y: CGFloat = 18
        for card in cards.reversed() {
            let origin = NSPoint(x: max(0, bounds.width - card.frame.width - 18), y: y)
            y += card.frame.height + 8
            if !animated {
                card.setFrameOrigin(origin)
                continue
            }
            if card.alphaValue == 0 {
                card.setFrameOrigin(NSPoint(x: origin.x, y: origin.y - ToolMotion.Distance.base))
            }
            ToolMotion.AppKitPreset.toastEnter.animate {
                card.animator().setFrameOrigin(origin)
                card.animator().alphaValue = 1
            }
        }
    }
}

@MainActor
final class ToolToastCard: ToolSurface {
    let message: ToolToastMessage
    private weak var center: ToolToastCenter?
    private var exiting = false

    init(message: ToolToastMessage, center: ToolToastCenter) {
        self.message = message
        self.center = center
        let text = NSTextField(wrappingLabelWithString: message.text)
        text.font = ToolFonts.label
        text.textColor = ToolPalette.textPrimary
        text.maximumNumberOfLines = 2
        text.lineBreakMode = .byWordWrapping
        text.cell?.truncatesLastVisibleLine = true
        text.preferredMaxLayoutWidth = 246
        text.frame.size.width = text.preferredMaxLayoutWidth
        text.setAccessibilityLabel(message.accessibilityLabel)
        let height = max(18, ceil(text.intrinsicContentSize.height))
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: height + 20))
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = ToolPalette.subtleShadow
        shadow.shadowBlurRadius = ToolTheme.Shadow.floating.radius
        shadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.floating.y)
        self.shadow = shadow
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let icon = NSImageView(frame: NSRect(x: 12, y: 11, width: 16, height: 16))
        icon.image = LucideIconRenderer.templateImage(symbol: message.tone.systemImage, pointSize: ToolMetrics.IconSize.medium)
        icon.contentTintColor = message.tone.nativeTint
        icon.setAccessibilityElement(false)
        addSubview(icon)
        text.frame = NSRect(x: 36, y: 10, width: 246, height: height)
        addSubview(text)
        let close = ToolActionButton("关闭提示", symbol: "xmark", style: .icon) { [weak center] in
            center?.dismiss(message.id)
        }
        close.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.micro, weight: .bold)
        close.contentTintColor = ToolPalette.textSecondary
        close.frame = NSRect(x: 288, y: (frame.height - ToolMetrics.ControlHeight.icon24) / 2,
                             width: ToolMetrics.ControlHeight.icon24, height: ToolMetrics.ControlHeight.icon24)
        addSubview(close)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        var bg: CGColor?
        var border: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = ToolPalette.popoverBackground.cgColor
            border = ToolPalette.border.cgColor
        }
        layer.backgroundColor = bg
        layer.borderColor = border
        layer.borderWidth = ToolMetrics.BorderWidth.hairline
        layer.cornerRadius = ToolMetrics.CornerRadius.modal
        layer.cornerCurve = .continuous
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { center?.pauseDismissal(for: message.id) }
    override func mouseExited(with event: NSEvent) { center?.resumeDismissal(for: message.id) }
    override func hitTest(_ point: NSPoint) -> NSView? { exiting ? nil : super.hitTest(point) }

    func hide(animated: Bool) {
        guard animated else { removeFromSuperview(); return }
        exiting = true
        setAccessibilityHidden(true)
        subviews.forEach { $0.toolTip = nil }
        ToolMotion.AppKitPreset.toastExit.animate {
            animator().setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY - ToolMotion.Distance.small))
            animator().alphaValue = 0
        } completion: { [weak self] in
            self?.removeFromSuperview()
        }
    }
}
