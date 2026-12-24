import AppKit

/// 工作台中的复合卡片以单个按钮参与焦点和辅助功能导航。
final class DashboardButton: NSButton {
    enum Style {
        case search
        case tool(symbol: String, detail: String)
        case category(ToolCategory, count: Int)
        case quiet(symbol: String? = nil)
    }

    var style: Style { didSet { needsDisplay = true } }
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
        // 默认由 NSButtonCell 代发 AX，使用自绘标签时需让按钮自身保留名称和标识。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label ?? title)
        if let identifier { setAccessibilityIdentifier(identifier) }
        if let hint { setAccessibilityHelp(hint) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        isEnabled = live
        toolTip = live ? hint : nil
        if !live { hovering = false }
    }

    override var intrinsicContentSize: NSSize {
        let text = (title as NSString).size(withAttributes: [.font: ToolFonts.buttonSmall])
        return NSSize(width: ceil(text.width) + 18, height: ToolMetrics.ControlHeight.compact28)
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

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat
        let restingFill: NSColor
        switch style {
        case .quiet, .tool:
            radius = ToolMetrics.CornerRadius.control
            restingFill = .clear
        case .search, .category:
            radius = ToolMetrics.CornerRadius.field
            restingFill = ToolPalette.panelBackground
        }
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill: NSColor
        if isHighlighted && isEnabled {
            fill = ToolPalette.activeFill
        } else if hovering && isEnabled {
            fill = restingFill == .clear ? ToolPalette.hoverFill : ToolPalette.utilityBackground
        } else {
            fill = restingFill
        }
        fill.setFill()
        shape.fill()
        let mid = bounds.midY
        switch style {
        case .search:
            symbol("magnifyingglass", x: 22, size: ToolMetrics.IconSize.large, color: ToolPalette.textSecondary)
            text(title, font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary, x: 40, y: mid, right: bounds.width - 54)
            AppKitKeycap.draw("⌘K", in: NSRect(x: bounds.width - 47, y: mid - 9, width: 33, height: 18))
        case let .tool(icon, detail):
            symbol(icon, x: 20, size: ToolMetrics.IconSize.large,
                   color: hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary)
            text(title, font: .systemFont(ofSize: ToolFonts.body.pointSize, weight: .semibold),
                 color: ToolPalette.textPrimary, x: 38, y: mid - 8, right: bounds.width - 22)
            text(detail, font: ToolFonts.caption(), color: ToolPalette.textTertiary,
                 x: 38, y: mid + 9, right: bounds.width - 22)
            symbol("chevron.right", x: bounds.width - 12, size: 9, color: ToolPalette.textTertiary)
        case let .category(category, count):
            symbol(category.systemImage, x: 18, size: ToolMetrics.IconSize.small,
                   color: hovering ? ToolPalette.textPrimary : ToolPalette.textSecondary)
            let digits = NSFont.monospacedDigitSystemFont(ofSize: ToolFonts.caption().pointSize, weight: .regular)
            let countWidth = ceil(("\(count)" as NSString).size(withAttributes: [.font: digits]).width)
            let countX = bounds.width - 12 - countWidth
            text(title, font: ToolFonts.body, color: ToolPalette.textPrimary, x: 34, y: mid, right: countX - 10)
            text("\(count)", font: digits, color: ToolPalette.textTertiary, x: countX, y: mid, right: bounds.width)
        case let .quiet(icon):
            if let icon {
                symbol(icon, x: 16, size: ToolMetrics.IconSize.small, color: ToolPalette.textSecondary)
            }
            text(title, font: ToolFonts.buttonSmall, color: ToolPalette.textSecondary,
                 x: icon == nil ? 9 : 29, y: mid, right: bounds.width - 8)
        }
    }

    private func symbol(_ name: String, x: CGFloat, size: CGFloat, color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let rect = NSRect(x: x - icon.size.width / 2, y: bounds.midY - icon.size.height / 2,
                          width: icon.size.width, height: icon.size.height)
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func text(_ string: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat, right: CGFloat) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        let height = ceil((string as NSString).size(withAttributes: attributes).height)
        (string as NSString).draw(in: NSRect(x: x, y: y - height / 2, width: max(0, right - x), height: height),
                                  withAttributes: attributes)
    }
}
