import AppKit

typealias ToolPalette = ToolTheme.Palette
typealias ToolFonts = ToolTypography.AppKitMirror

extension NSTextField {
    static func toolLabel(_ text: String, font: NSFont, color: NSColor = ToolPalette.textPrimary) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

class ToolSurface: NSView {
    override var isFlipped: Bool { true }
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var stroke: NSColor = .clear { didSet { needsDisplay = true } }
    var strokeWidth: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let inset = strokeWidth / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = strokeWidth
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class ToolPageView: ToolSurface {
    fileprivate let buttons = NSHashTable<ToolActionButton>.weakObjects()
    var isLive = false {
        didSet {
            setAccessibilityHidden(!isLive)
            for button in buttons.allObjects { button.updateInteraction() }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isLive ? super.hitTest(point) : nil
    }

    private let header = ToolSurface()
    private let rail = ToolSurface()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let chrome: IndexPageChrome
    private var sections: [(view: NSView, height: CGFloat?)] = []

    init(_ title: String, subtitle: String, semantic: IndexWorkspaceSemantic) {
        chrome = semantic.resolvedWorkspace.pageShell.chrome
        titleLabel = .toolLabel(title, font: ToolFonts.pageTitle)
        subtitleLabel = .toolLabel(subtitle, font: ToolFonts.body, color: ToolPalette.textSecondary)
        super.init(frame: .zero)
        fill = ToolPalette.workspaceBackground
        rail.fill = ToolPalette.accent
        rail.radius = chrome.headerRailWidth / 2
        addSubview(header)
        header.addSubview(rail)
        header.addSubview(titleLabel)
        header.addSubview(subtitleLabel)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 固定区按原高度排布，其余空间留给内部滚动的主面板。
    func addSection(_ section: NSView, height: CGFloat? = nil) {
        sections.append((section, height))
        addSubview(section)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x = chrome.horizontalPadding
        let width = max(0, bounds.width - 2 * x)
        let leading = chrome.headerLeadingPadding - 2
        let titleHeight = titleLabel.intrinsicContentSize.height
        let subtitleHeight = subtitleLabel.intrinsicContentSize.height
        let headerHeight = titleHeight + 2 + subtitleHeight
        header.frame = CGRect(x: x, y: chrome.topPadding, width: width, height: headerHeight)
        titleLabel.frame = CGRect(x: leading, y: 0, width: max(0, width - leading), height: titleHeight)
        subtitleLabel.frame = CGRect(x: leading, y: titleHeight + 2, width: max(0, width - leading), height: subtitleHeight)
        rail.frame = CGRect(x: 0, y: 4, width: chrome.headerRailWidth, height: max(0, headerHeight - 8))
        var y = header.frame.maxY + chrome.headerBottomPadding
        let fixed = sections.reduce(CGFloat.zero) { $0 + ($1.height ?? 0) + chrome.sectionSpacing }
        let count = max(1, sections.filter { $0.height == nil }.count)
        let flexible = max(0, bounds.height - chrome.bottomPadding - y - fixed) / CGFloat(count)
        for section in sections {
            y += chrome.sectionSpacing
            let height = section.height ?? flexible
            section.view.frame = CGRect(x: x, y: y, width: width, height: height)
            y += height
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ToolPalette.border.setFill()
        CGRect(x: header.frame.minX, y: header.frame.maxY + chrome.headerBottomPadding - 0.5,
               width: header.frame.width, height: 0.5).fill()
    }

    func animateHeader(reduceMotion: Bool) {
        header.wantsLayer = true
        rail.wantsLayer = true
        guard let layer = header.layer, let accent = rail.layer else { return }
        layer.removeAnimation(forKey: "arrival")
        accent.removeAnimation(forKey: "rise")
        guard !reduceMotion else { return }
        let points = ToolMotion.Curve.enterControlPoints
        let timing = CAMediaTimingFunction(controlPoints: Float(points.x1), Float(points.y1), Float(points.x2), Float(points.y2))
        func animation(_ key: String, from: CGFloat, to: CGFloat) -> CABasicAnimation {
            let result = CABasicAnimation(keyPath: key)
            result.fromValue = from
            result.toValue = to
            result.duration = ToolMotion.Duration.enter
            result.timingFunction = timing
            return result
        }
        let group = CAAnimationGroup()
        group.duration = ToolMotion.Duration.enter
        group.animations = [animation("opacity", from: 0, to: 1),
                            animation("transform.translation.y", from: ToolMotion.Distance.headerRise, to: 0)]
        layer.add(group, forKey: "arrival")
        accent.add(animation("transform.scale.y", from: 0, to: 1), forKey: "rise")
    }
}

final class ToolPanelView: ToolSurface {
    let titleLabel: NSTextField
    private let accessory: NSView?
    private let content: NSView

    init(_ title: String, content: NSView, accessory: NSView? = nil) {
        titleLabel = .toolLabel(title, font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)
        self.content = content
        self.accessory = accessory
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        radius = IndexPanelMetrics.cornerRadius
        wantsLayer = true
        let panelShadow = NSShadow()
        panelShadow.shadowColor = ToolPalette.panelShadow
        panelShadow.shadowBlurRadius = ToolTheme.Shadow.panel.radius
        panelShadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.panel.y)
        shadow = panelShadow
        addSubview(titleLabel)
        addSubview(content)
        if let accessory { addSubview(accessory) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func height(forContent height: CGFloat) -> CGFloat {
        IndexPanelMetrics.headerHeight + 2 * IndexPanelMetrics.contentPadding + height
    }

    override func layout() {
        super.layout()
        let h = IndexPanelMetrics.headerHeight
        let x = IndexPanelMetrics.headerHorizontalPadding
        let size = accessory?.intrinsicContentSize ?? .zero
        accessory?.frame = CGRect(x: bounds.width - x - size.width, y: (h - size.height) / 2,
                                  width: size.width, height: size.height)
        let labelHeight = titleLabel.intrinsicContentSize.height
        titleLabel.frame = CGRect(x: x - 2, y: (h - labelHeight) / 2,
                                  width: max(0, bounds.width - 2 * x - size.width - 8), height: labelHeight)
        let inset = IndexPanelMetrics.contentPadding
        content.frame = CGRect(x: inset, y: h + inset, width: max(0, bounds.width - 2 * inset),
                               height: max(0, bounds.height - h - 2 * inset))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ToolPalette.border.setFill()
        CGRect(x: 0, y: IndexPanelMetrics.headerHeight - 0.5, width: bounds.width, height: 0.5).fill()
    }
}

/// 在父页面完成首次布局之前允许零宽度。仅在收到真实边界后排布按钮。
final class ToolButtonStrip: ToolSurface {
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for case let button as NSButton in subviews {
            let size = button.intrinsicContentSize
            button.frame = CGRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + 6
        }
    }
}

final class ToolActionButton: NSButton {
    enum Style { case primary, secondary, icon, badge, segment }
    private let style: Style
    private let performAction: () -> Void
    private var hover: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private weak var page: ToolPageView?
    // 独立面板由窗口管理交互，工具页额外遵守自己的停靠状态。
    var isLive: Bool { window != nil && (page?.isLive ?? true) }
    var onPark: (() -> Void)?

    init(_ title: String, symbol: String? = nil, style: Style, action: @escaping () -> Void) {
        self.style = style
        performAction = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(activate)
        isBordered = false
        switch style {
        case .badge: font = ToolFonts.monoValueSmall
        case .segment: font = ToolFonts.label
        case .primary: font = ToolFonts.bodyMedium()
        case .icon, .secondary: font = ToolFonts.buttonSmall
        }
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = style == .icon ? .imageOnly : .imageLeading
        }
        setActionLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        page?.buttons.remove(self)
        var parent = superview
        while let view = parent, !(view is ToolPageView) { parent = view.superview }
        page = window == nil ? nil : parent as? ToolPageView
        page?.buttons.add(self)
        updateInteraction()
    }

    func setActionLabel(_ label: String) {
        setAccessibilityLabel(label)
        setAccessibilityHelp(label)
        updateInteraction()
    }

    fileprivate func updateInteraction() {
        if !isLive {
            hovered = false
            onPark?()
        }
        toolTip = isLive && style == .icon ? accessibilityLabel() : nil
    }

    @objc private func activate() {
        guard isLive else { return }
        performAction()
    }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .primary, .segment:
            let text = (title as NSString).size(withAttributes: [.font: font ?? ToolFonts.label])
            return NSSize(width: ceil(text.width) + (style == .primary ? 24 : 26),
                          height: style == .primary ? ToolMetrics.ControlHeight.cta32 : ToolMetrics.ControlHeight.compact28)
        case .badge: return NSSize(width: ceil((title as NSString).size(withAttributes: [.font: ToolFonts.monoValueSmall]).width) + 16, height: 24)
        case .secondary: return NSSize(width: max(60, super.intrinsicContentSize.width + 14), height: 28)
        case .icon: return NSSize(width: 24, height: 24)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        hover = tracking
    }

    override func mouseEntered(with event: NSEvent) { hovered = isLive }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        let highlighted = (hovered || isHighlighted) && isEnabled
        if style == .primary || style == .segment {
            let primary = style == .primary
            let radius = primary ? ToolMetrics.CornerRadius.field : ToolMetrics.CornerRadius.nestedControl
            if primary || (highlighted && !selected) {
                let fill = primary ? (highlighted ? ToolPalette.accentHover : ToolPalette.accent) : ToolPalette.hoverFill
                fill.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            }
            let color = primary ? ToolPalette.onAccent : (selected ? ToolPalette.textPrimary : ToolPalette.textSecondary)
            let attrs: [NSAttributedString.Key: Any] = [.font: font ?? ToolFonts.label, .foregroundColor: color]
            let size = (title as NSString).size(withAttributes: attrs)
            (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                     withAttributes: attrs)
            return
        }
        let resting: NSColor = style == .icon ? .clear : ToolPalette.editorBackground
        let color = selected ? ToolPalette.selectionFill : highlighted ? ToolPalette.hoverFill : resting
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: style == .badge ? 2 : 0.5),
                                 xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control)
        color.setFill()
        shape.fill()
        if style != .icon {
            (selected ? ToolPalette.selectionStroke : ToolPalette.border).setStroke()
            shape.lineWidth = style == .badge ? 1 : 0.5
            shape.stroke()
        }
        if style == .icon {
            super.draw(dirtyRect)
            return
        }
        let ink = selected ? ToolPalette.accentHover : style == .badge || !isEnabled ? ToolPalette.textSecondary : ToolPalette.textPrimary
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? ToolFonts.buttonSmall, .foregroundColor: ink
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        var x = (bounds.width - textSize.width - (image == nil ? 0 : 18)) / 2
        if let image {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(.init(paletteColors: [ink]))
            image.withSymbolConfiguration(config)?.draw(
                in: CGRect(x: x, y: bounds.midY - 6.5, width: 13, height: 13),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
            x += 18
        }
        (title as NSString).draw(at: CGPoint(x: x, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
    }
}
