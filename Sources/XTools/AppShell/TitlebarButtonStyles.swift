import AppKit

final class TitlebarButton: NSButton {
    private let pointSize: CGFloat
    private let isFavorite: Bool
    private var symbolName: String
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }
    override var contentTintColor: NSColor? {
        didSet { needsDisplay = true }
    }

    init(symbol: String, size: CGFloat, isFavorite: Bool = false) {
        self.isFavorite = isFavorite
        self.symbolName = symbol
        pointSize = size
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        title = ""
        isBordered = false
        focusRingType = .exterior
        imagePosition = .imageOnly
        wantsLayer = true
        contentTintColor = isFavorite ? ToolPalette.textSecondary : ToolPalette.textPrimary.withAlphaComponent(0.78)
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
        symbolName = name
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: isFavorite ? .medium : .regular))
        needsDisplay = true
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
            scale = ToolMotion.AppKitPreset.favoriteBounce()
        } else {
            scale = CABasicAnimation(keyPath: "transform.scale")
            scale.duration = ToolMotion.Duration.quick
            scale.fromValue = ToolMotion.Scale.iconInserted
            scale.toValue = 1
        }
        layer?.add(scale, forKey: "scale")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if (hovering || isHighlighted) && isEnabled {
            (isHighlighted ? ToolPalette.activeFill : ToolPalette.hoverFill).setFill()
            let radius = ToolMetrics.CornerRadius.control
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let ink: NSColor
        if !isEnabled {
            ink = ToolPalette.textTertiary
        } else if !isFavorite && (hovering || isHighlighted) {
            ink = ToolPalette.textPrimary
        } else {
            ink = contentTintColor ?? ToolPalette.textPrimary
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: isFavorite ? .medium : .regular)
            .applying(.init(paletteColors: [ink]))
        guard let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = icon.size
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

final class CommandTriggerButton: NSButton {
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        title = "跳转工具…"
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        setAccessibilityLabel("跳转工具")
        setAccessibilityHelp("打开命令面板，快捷键 Command-K")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
        sizeToFit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var titleSize: NSSize { (title as NSString).size(withAttributes: [.font: ToolFonts.compactBody]) }
    override var intrinsicContentSize: NSSize { NSSize(width: 80 + ceil(titleSize.width), height: ToolMetrics.ControlHeight.compact28) }

    override func draw(_ dirtyRect: NSRect) {
        let dimmed = alphaValue < 1 || !isEnabled
        let ink = (hovering || isHighlighted) && !dimmed ? ToolPalette.textPrimary : ToolPalette.textSecondary
        let radius = ToolMetrics.CornerRadius.control
        let chip = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill: NSColor
        if isHighlighted && !dimmed {
            fill = ToolPalette.activeFill
        } else if hovering && !dimmed {
            fill = ToolPalette.hoverFill
        } else {
            fill = ToolPalette.commandTriggerChip
        }
        fill.setFill()
        chip.fill()
        let symbol = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.small, weight: .medium)
            .applying(.init(paletteColors: [ink]))
        image?.withSymbolConfiguration(symbol)?.draw(
            in: CGRect(x: 9, y: bounds.midY - 6.5, width: 13, height: 13), from: .zero,
            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        )
        (title as NSString).draw(at: CGPoint(x: 28, y: (bounds.height - titleSize.height) / 2),
                                 withAttributes: [.font: ToolFonts.compactBody, .foregroundColor: ink])
        let key = CGRect(x: bounds.width - 40, y: bounds.midY - 9, width: 32, height: 18)
        AppKitKeycap.draw("⌘K", in: key)
    }
}
