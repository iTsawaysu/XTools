import AppKit

private final class DashboardLayerButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class DashboardButton: NSButton {
    enum Style {
        case search
        case tool(symbol: String, detail: String)
        case category(ToolCategory, count: Int)
        case quiet(symbol: String? = nil)
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { DashboardLayerButtonCell.self }
        set {}
    }

    var style: Style {
        didSet {
            applyStyle()
            needsLayout = true
            needsDisplay = true
        }
    }
    override var title: String {
        didSet {
            titleField.stringValue = title
            needsLayout = true
        }
    }
    var onPress: ((DashboardButton) -> Void)?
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
    private let hint: String?

    private let leadingIcon = LucideIconView(size: 15)
    private let titleField = NSTextField.toolLabel("", font: ToolFonts.body, color: ToolPalette.textPrimary)
    private let detailField = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let trailingChevron = LucideIconView(symbol: "chevron.right", size: 10, color: ToolPalette.textTertiary)
    private let keycapView = AppKitKeycapView("⌘K")

    init(_ title: String, style: Style = .quiet(), identifier: String? = nil, label: String? = nil, hint: String? = nil) {
        self.style = style
        self.hint = hint
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        target = self
        action = #selector(activate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label ?? title)
        if let identifier { setAccessibilityIdentifier(identifier) }
        if let hint { setAccessibilityHelp(hint) }

        for sub in [leadingIcon as NSView, titleField, detailField, trailingChevron, keycapView] {
            sub.setAccessibilityElement(false)
            addSubview(sub)
        }
        applyStyle()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func applyStyle() {
        titleField.stringValue = title
        switch style {
        case .search:
            leadingIcon.symbolName = "magnifyingglass"
            leadingIcon.pointSize = ToolMetrics.IconSize.large
            leadingIcon.isHidden = false
            titleField.font = ToolFonts.bodyMedium()
            detailField.isHidden = true
            trailingChevron.isHidden = true
            keycapView.isHidden = false
        case let .tool(icon, detail):
            leadingIcon.symbolName = icon
            leadingIcon.pointSize = ToolMetrics.IconSize.large
            leadingIcon.isHidden = false
            titleField.font = .systemFont(ofSize: ToolFonts.body.pointSize, weight: .semibold)
            detailField.stringValue = detail
            detailField.font = ToolFonts.caption()
            detailField.isHidden = false
            trailingChevron.isHidden = false
            keycapView.isHidden = true
        case let .category(category, count):
            leadingIcon.symbolName = category.systemImage
            leadingIcon.pointSize = ToolMetrics.IconSize.small
            leadingIcon.isHidden = false
            titleField.font = ToolFonts.body
            detailField.stringValue = "\(count)"
            detailField.font = ToolFonts.caption()
            detailField.alignment = .right
            detailField.isHidden = false
            trailingChevron.isHidden = true
            keycapView.isHidden = true
        case let .quiet(icon):
            if let icon {
                leadingIcon.symbolName = icon
                leadingIcon.pointSize = ToolMetrics.IconSize.small
                leadingIcon.isHidden = false
            } else {
                leadingIcon.isHidden = true
            }
            titleField.font = ToolFonts.buttonSmall
            detailField.isHidden = true
            trailingChevron.isHidden = true
            keycapView.isHidden = true
        }
    }

    func setLive(_ live: Bool) {
        isEnabled = live
        toolTip = live ? hint : nil
        if !live { hovering = false }
    }

    override var intrinsicContentSize: NSSize {
        let text = ceil(titleField.toolFittingSize.width)
        return NSSize(width: text + 20, height: ToolMetrics.ControlHeight.compact28)
    }

    private var canActivate: Bool { isEnabled && window != nil && !isHiddenOrHasHiddenAncestor }

    override func accessibilityPerformPress() -> Bool {
        canActivate && sendAction(action, to: target)
    }

    @objc private func activate() {
        guard canActivate else { return }
        onPress?(self)
    }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius: CGFloat
        switch style {
        case .quiet, .tool: radius = ToolMetrics.CornerRadius.control
        case .search, .category: radius = ToolMetrics.CornerRadius.field
        }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).fill()
    }

    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let mid = bounds.midY
        switch style {
        case .search:
            let s = leadingIcon.pointSize
            leadingIcon.frame = NSRect(x: 16, y: mid - s / 2, width: s, height: s)
            let ks = keycapView.intrinsicContentSize
            keycapView.frame = NSRect(x: bounds.width - ks.width - 14, y: mid - ks.height / 2, width: ks.width, height: ks.height)
            let th = titleField.toolFittingSize.height
            titleField.frame = NSRect(x: 40, y: mid - th / 2, width: max(0, keycapView.frame.minX - 48), height: th)
        case .tool:
            let s = leadingIcon.pointSize
            leadingIcon.frame = NSRect(x: 12, y: mid - s / 2, width: s, height: s)
            trailingChevron.frame = NSRect(x: bounds.width - 18, y: mid - 5, width: 10, height: 10)
            let th = titleField.toolFittingSize.height
            let dh = detailField.toolFittingSize.height
            let textW = max(0, trailingChevron.frame.minX - 42)
            titleField.frame = NSRect(x: 38, y: mid - (th + dh + 2) / 2, width: textW, height: th)
            detailField.frame = NSRect(x: 38, y: titleField.frame.maxY + 2, width: textW, height: dh)
        case .category:
            let s = leadingIcon.pointSize
            leadingIcon.frame = NSRect(x: 12, y: mid - s / 2, width: s, height: s)
            let ds = detailField.toolFittingSize
            let countX = bounds.width - 12 - ds.width
            detailField.frame = NSRect(x: countX, y: mid - ds.height / 2, width: ds.width, height: ds.height)
            let th = titleField.toolFittingSize.height
            titleField.frame = NSRect(x: 32, y: mid - th / 2, width: max(0, countX - 40), height: th)
        case let .quiet(icon):
            let s = leadingIcon.pointSize
            if icon != nil {
                leadingIcon.frame = NSRect(x: 10, y: mid - s / 2, width: s, height: s)
            }
            let th = titleField.toolFittingSize.height
            let x: CGFloat = icon == nil ? 9 : 28
            titleField.frame = NSRect(x: x, y: mid - th / 2, width: max(0, bounds.width - x - 8), height: th)
        }
    }

    override func updateLayer() {
        guard let layer else { return }
        let radius: CGFloat
        let restingFill: NSColor
        let hasBorder: Bool
        switch style {
        case .quiet, .tool:
            radius = ToolMetrics.CornerRadius.control
            restingFill = .clear
            hasBorder = false
        case .search, .category:
            radius = ToolMetrics.CornerRadius.field
            restingFill = ToolPalette.panelBackground
            hasBorder = true
        }
        let fill: NSColor
        if isHighlighted && isEnabled {
            fill = ToolPalette.activeFill
        } else if hovering && isEnabled {
            fill = restingFill == .clear ? ToolPalette.hoverFill : ToolPalette.utilityBackground
        } else {
            fill = restingFill
        }

        var cgBg: CGColor?
        var cgBorder: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cgBg = fill == .clear ? nil : fill.cgColor
            if hasBorder {
                cgBorder = (hovering && isEnabled ? ToolPalette.strongBorder : ToolPalette.border).cgColor
            }
        }
        layer.backgroundColor = cgBg
        layer.borderColor = cgBorder
        layer.borderWidth = cgBorder == nil ? 0 : ToolMetrics.BorderWidth.hairline
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous

        switch style {
        case .search:
            leadingIcon.tintColor = hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary
            titleField.textColor = hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary
        case .tool:
            leadingIcon.tintColor = hovering ? ToolPalette.accent : ToolPalette.textSecondary
            titleField.textColor = ToolPalette.textPrimary
            detailField.textColor = ToolPalette.textTertiary
        case .category:
            leadingIcon.tintColor = hovering ? ToolPalette.accent : ToolPalette.textSecondary
            titleField.textColor = ToolPalette.textPrimary
            detailField.textColor = ToolPalette.textTertiary
        case .quiet:
            leadingIcon.tintColor = hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary
            titleField.textColor = hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary
        }
    }
}
