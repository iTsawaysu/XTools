import AppKit

private final class TitlebarLayerCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class TitlebarButton: NSButton {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { TitlebarLayerCell.self }
        set {}
    }

    private let pointSize: CGFloat
    private let isFavorite: Bool
    private var symbolName: String
    private let iconView: LucideIconView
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
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    init(symbol: String, size: CGFloat, isFavorite: Bool = false) {
        self.isFavorite = isFavorite
        self.symbolName = symbol
        pointSize = size
        iconView = LucideIconView(symbol: symbol, size: size)
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        title = ""
        isBordered = false
        focusRingType = .exterior
        imagePosition = .imageOnly
        wantsLayer = true
        iconView.setAccessibilityElement(false)
        addSubview(iconView)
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
        iconView.symbolName = name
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

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: (bounds.width - pointSize) / 2, y: (bounds.height - pointSize) / 2,
                                width: pointSize, height: pointSize)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        var bg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if (hovering || isHighlighted) && isEnabled {
                bg = (isHighlighted ? ToolPalette.activeFill : ToolPalette.hoverFill).cgColor
            }
        }
        layer.backgroundColor = bg
        layer.cornerRadius = ToolMetrics.CornerRadius.control
        layer.cornerCurve = .continuous

        let ink: NSColor
        if !isEnabled {
            ink = ToolPalette.textTertiary
        } else if !isFavorite && (hovering || isHighlighted) {
            ink = ToolPalette.textPrimary
        } else {
            ink = contentTintColor ?? ToolPalette.textPrimary
        }
        iconView.tintColor = ink
    }
}

final class CommandTriggerButton: NSButton {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { TitlebarLayerCell.self }
        set {}
    }

    private let iconView = LucideIconView(symbol: "magnifyingglass", size: ToolMetrics.IconSize.small)
    private let labelView = NSTextField.toolLabel("搜索工具", font: ToolFonts.compactBody, color: ToolPalette.textSecondary)
    private let keycapView = AppKitKeycapView("⌘K")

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
        title = "搜索工具"
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        iconView.setAccessibilityElement(false)
        labelView.setAccessibilityElement(false)
        keycapView.setAccessibilityElement(false)
        addSubview(iconView)
        addSubview(labelView)
        addSubview(keycapView)
        setAccessibilityLabel("跳转工具")
        setAccessibilityHelp("打开命令面板，快捷键 Command-K")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
        let size = intrinsicContentSize
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
        self.frame = NSRect(origin: .zero, size: size)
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

    override var intrinsicContentSize: NSSize {
        let labelW = ceil(labelView.toolFittingSize.width)
        let keyW = ceil(keycapView.intrinsicContentSize.width)
        // 10 (lead) + 12 (icon) + 7 (gap) + label + 14 (gap) + keycap + 6 (trail) -> never truncates!
        return NSSize(width: 10 + 12 + 7 + labelW + 14 + keyW + 6, height: ToolMetrics.ControlHeight.compact28)
    }

    override func layout() {
        super.layout()
        let iconSide: CGFloat = 12
        iconView.frame = NSRect(x: 10, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
        let keySize = keycapView.intrinsicContentSize
        keycapView.frame = NSRect(x: bounds.width - keySize.width - 6, y: (bounds.height - keySize.height) / 2,
                                  width: keySize.width, height: keySize.height)
        let labelSize = labelView.toolFittingSize
        let maxLabelW = max(0, keycapView.frame.minX - 29 - 6)
        labelView.frame = NSRect(x: 29, y: (bounds.height - labelSize.height) / 2,
                                 width: min(labelSize.width, maxLabelW), height: labelSize.height)
    }

    override func updateLayer() {
        guard let layer else { return }
        let dimmed = alphaValue < 1 || !isEnabled
        let ink = (hovering || isHighlighted) && !dimmed ? ToolPalette.textPrimary : ToolPalette.textSecondary
        let fill: NSColor
        if isHighlighted && !dimmed {
            fill = ToolPalette.activeFill
        } else if hovering && !dimmed {
            fill = ToolPalette.hoverFill
        } else {
            fill = ToolPalette.commandTriggerChip
        }
        var cgBg: CGColor?
        var cgBorder: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cgBg = fill.cgColor
            cgBorder = ToolPalette.border.cgColor
        }
        layer.backgroundColor = cgBg
        layer.borderColor = cgBorder
        layer.borderWidth = ToolMetrics.BorderWidth.hairline
        layer.cornerRadius = ToolMetrics.CornerRadius.control
        layer.cornerCurve = .continuous
        iconView.tintColor = ink
        labelView.textColor = ink
    }
}
