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
    private var hovering = false { didSet { needsDisplay = true } }
    private let hint: String?

    init(_ title: String, style: Style = .quiet(), identifier: String? = nil, label: String? = nil, hint: String? = nil) {
        self.style = style
        self.hint = hint
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        focusRingType = .none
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

    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        needsDisplay = true
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let quiet: Bool
        if case .quiet = style { quiet = true } else { quiet = false }
        let isSearch: Bool
        if case .search = style { isSearch = true } else { isSearch = false }
        let thickness: CGFloat = isSearch ? 1.5 : 0.5
        let radius = quiet ? ToolMetrics.CornerRadius.control : ToolMetrics.CornerRadius.field
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2),
                                 xRadius: radius, yRadius: radius)
        if quiet {
            (isHighlighted ? ToolPalette.activeFill : hovering ? ToolPalette.hoverFill : .clear).setFill()
            shape.fill()
        } else {
            (hovering || isHighlighted ? ToolPalette.utilityBackground : ToolPalette.panelBackground).setFill()
            shape.fill()
            (isSearch ? ToolPalette.accentBorder : ToolPalette.border).setStroke()
            shape.lineWidth = thickness
            shape.stroke()
        }
        if window?.firstResponder === self && isEnabled {
            let line = ToolMetrics.BorderWidth.focus
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2),
                                    xRadius: radius, yRadius: radius)
            ToolPalette.focusRing.setStroke()
            ring.lineWidth = line
            ring.stroke()
        }
        let mid = bounds.midY
        switch style {
        case .search:
            symbol("magnifyingglass", x: 22, size: ToolMetrics.IconSize.large, color: ToolPalette.accent)
            text(title, font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary, x: 40, y: mid, right: bounds.width - 54)
            AppKitKeycap.draw("⌘K", in: NSRect(x: bounds.width - 47, y: mid - 9, width: 33, height: 18))
        case let .tool(icon, detail):
            let size = ToolMetrics.Workbench.toolCardIconBox
            let box = NSRect(x: 10, y: mid - size / 2, width: size, height: size)
            ToolPalette.selectionFill.setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
            symbol(icon, x: box.midX, size: ToolMetrics.IconSize.medium, color: ToolPalette.accent)
            text(title, font: .systemFont(ofSize: ToolFonts.body.pointSize, weight: .semibold),
                 color: ToolPalette.textPrimary, x: box.maxX + 10, y: mid - 8, right: bounds.width - 24)
            text(detail, font: ToolFonts.caption(), color: ToolPalette.textTertiary,
                 x: box.maxX + 10, y: mid + 9, right: bounds.width - 24)
            symbol("chevron.right", x: bounds.width - 13, size: 9, color: ToolPalette.textTertiary)
        case let .category(category, count):
            symbol(category.systemImage, x: 18, size: ToolMetrics.IconSize.small, color: ToolPalette.textSecondary)
            let digits = NSFont.monospacedDigitSystemFont(ofSize: ToolFonts.caption().pointSize, weight: .regular)
            let countWidth = ceil(("\(count)" as NSString).size(withAttributes: [.font: digits]).width)
            let countX = bounds.width - 10 - countWidth
            text(title, font: ToolFonts.body, color: ToolPalette.textPrimary, x: 34, y: mid, right: countX - 21)
            text("\(count)", font: digits, color: ToolPalette.textTertiary, x: countX, y: mid, right: bounds.width)
            let dot = NSBezierPath(ovalIn: NSRect(x: countX - 13, y: mid - 2.5, width: 5, height: 5))
            ToolTheme.categoryNSGradient(category.id)?.draw(in: dot, angle: 45)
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
