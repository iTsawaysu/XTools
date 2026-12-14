import AppKit

final class TitlebarButton: NSButton {
    private let pointSize: CGFloat
    private let isFavorite: Bool
    private var hovering = false {
        didSet {
            guard !isFavorite else { return }
            contentTintColor = hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary
            needsDisplay = true
        }
    }

    init(symbol: String, size: CGFloat, isFavorite: Bool = false) {
        self.isFavorite = isFavorite
        pointSize = size
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        title = ""
        isBordered = false
        focusRingType = .exterior
        imagePosition = .imageOnly
        wantsLayer = true
        contentTintColor = ToolPalette.textSecondary
        setSymbol(symbol)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }

    func setSymbol(_ name: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: isFavorite ? .medium : .regular))
    }

    func updateLabel(_ label: String) {
        guard accessibilityLabel() != label else { return }
        setAccessibilityLabel(label)
        guard window != nil, !ToolMotion.systemReduceMotionEnabled else { return }
        let fade = CATransition()
        fade.duration = ToolMotion.Duration.quick
        layer?.add(fade, forKey: "iconSwap")
        let scale: CABasicAnimation
        if isFavorite {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.stiffness = 340
            spring.damping = 26.6
            spring.duration = spring.settlingDuration
            scale = spring
        } else {
            scale = CABasicAnimation(keyPath: "transform.scale")
            scale.duration = ToolMotion.Duration.quick
        }
        scale.fromValue = ToolMotion.Scale.iconInserted
        scale.toValue = 1
        layer?.add(scale, forKey: "scale")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if (hovering && !isFavorite) || isHighlighted {
            (isHighlighted ? ToolPalette.activeFill : ToolPalette.hoverFill).setFill()
            let radius = ToolMetrics.CornerRadius.control
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}

final class CommandTriggerButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        title = "跳转工具…"
        isBordered = false
        image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        setAccessibilityLabel("跳转工具")
        setAccessibilityHelp("打开命令面板，快捷键 Command-K")
        sizeToFit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var titleSize: NSSize { (title as NSString).size(withAttributes: [.font: ToolFonts.compactBody]) }
    override var intrinsicContentSize: NSSize { NSSize(width: 80 + ceil(titleSize.width), height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        let dimmed = alphaValue < 1
        let ink = isHighlighted && !dimmed ? ToolPalette.textPrimary : ToolPalette.textSecondary
        let chip = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
        (isHighlighted && !dimmed ? ToolPalette.activeFill : ToolPalette.commandTriggerChip).setFill()
        chip.fill()
        if !dimmed {
            ToolPalette.border.setStroke()
            chip.lineWidth = 0.5
            chip.stroke()
        }
        let symbol = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.small, weight: .medium)
            .applying(.init(paletteColors: [ink]))
        image?.withSymbolConfiguration(symbol)?.draw(
            in: CGRect(x: 9, y: bounds.midY - 6.5, width: 13, height: 13), from: .zero,
            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        )
        (title as NSString).draw(at: CGPoint(x: 30, y: (bounds.height - titleSize.height) / 2),
                                 withAttributes: [.font: ToolFonts.compactBody, .foregroundColor: ink])
        let key = CGRect(x: bounds.width - 42, y: bounds.midY - 9, width: 33, height: 18)
        AppKitKeycap.draw("⌘K", in: key)
    }
}
