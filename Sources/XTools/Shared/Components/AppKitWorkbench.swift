import AppKit

typealias ToolPalette = ToolTheme.Palette
typealias ToolFonts = ToolTypography.AppKitMirror

private final class ToolLabel: NSTextField {
    override var intrinsicContentSize: NSSize {
        // 按自然宽度排版时也要留出单元格的文字内边距。换行标签仍由 AppKit 按限宽测量。
        guard lineBreakMode == .byTruncatingTail, preferredMaxLayoutWidth == 0,
              cell != nil else { return super.intrinsicContentSize }
        return toolFittingSize
    }
}

extension NSTextField {
    static func toolLabel(_ text: String, font: NSFont, color: NSColor = ToolPalette.textPrimary) -> NSTextField {
        let label = ToolLabel(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// `intrinsicContentSize` 对部分中文标签会少算约一个字符的宽度，导致单行标签提前出现省略号。
    var toolFittingSize: NSSize {
        guard let cell else { return intrinsicContentSize }
        let size = cell.cellSize
        return NSSize(width: ceil(size.width), height: ceil(size.height))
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

/// 可选择的结果仍会参与 AppKit 的键盘焦点遍历，离场时需与输入框一同退出。
final class ToolResultLabel: NSTextField {
    private weak var page: ToolPageView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        page?.results.remove(self)
        let parents = sequence(first: self as NSView, next: \.superview)
        page = window == nil ? nil : parents.first { $0 is ToolPageView } as? ToolPageView
        page?.results.add(self)
        isSelectable = page?.isLive == true
    }
}

final class ToolPageView: ToolSurface {
    fileprivate let results = NSHashTable<ToolResultLabel>.weakObjects()
    let inputs = NSHashTable<ToolInputView>.weakObjects()
    fileprivate let buttons = NSHashTable<ToolActionButton>.weakObjects()
    var isLive = false {
        didSet {
            setAccessibilityHidden(!isLive)
            for label in results.allObjects { label.isSelectable = isLive }
            for input in inputs.allObjects { input.setLive(isLive) }
            for button in buttons.allObjects { button.updateInteraction() }
            refreshPageScroller()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isLive ? super.hitTest(point) : nil
    }

    private let header = ToolSurface()
    private let rail = ToolSurface()
    private let divider = ToolSurface()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let chrome: IndexPageChrome
    private(set) var scrollView: NSScrollView?
    private var scrollerArrival: Task<Void, Never>?
    private var scrollerGeneration = 0
    private var container: NSView { scrollView?.documentView ?? self }
    private weak var fillingSection: NSView?
    private var sections: [(view: NSView, height: CGFloat?, measure: ((CGFloat) -> CGFloat)?)] = []

    init(_ title: String, subtitle: String, semantic: IndexWorkspaceSemantic) {
        let shell = semantic.resolvedWorkspace.pageShell
        chrome = shell.chrome
        titleLabel = .toolLabel(title, font: ToolFonts.pageTitle)
        subtitleLabel = .toolLabel(subtitle, font: ToolFonts.body, color: ToolPalette.textSecondary)
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.lineBreakMode = .byWordWrapping
        titleLabel.setAccessibilityElement(true)
        titleLabel.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        super.init(frame: .zero)
        fill = ToolPalette.workspaceBackground
        rail.fill = ToolPalette.accent
        rail.radius = chrome.headerRailWidth / 2
        if shell.layout == .scroll {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false
            scroll.hasVerticalScroller = false
            scroll.autohidesScrollers = true
            scroll.documentView = ToolSurface()
            addSubview(scroll)
            scrollView = scroll
        }
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        divider.setAccessibilityElement(false)
        container.addSubview(header)
        container.addSubview(divider)
        header.addSubview(rail)
        header.addSubview(titleLabel)
        header.addSubview(subtitleLabel)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 切页时避免系统自动闪现滚动条，停靠和快速回访时撤销上一轮请求。
    private func refreshPageScroller() {
        guard let scrollView else { return }
        scrollerArrival?.cancel()
        scrollerGeneration &+= 1
        let arrival = scrollerGeneration
        scrollView.hasVerticalScroller = false
        guard isLive else { return }
        scrollerArrival = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(IndexPageArrivalScrollerSuppressor.settleDelay))
            guard !Task.isCancelled, let self, self.isLive else { return }
            self.scrollView?.hasVerticalScroller = IndexPageArrivalScrollerSuppressor.indicatorVisibility(
                entryGeneration: self.scrollerGeneration, settledGeneration: arrival
            ) == .automatic
            self.needsLayout = true
        }
    }

    /// 固定区按原高度排布，其余空间留给内部滚动的主面板。
    func addSection(_ section: NSView, height: CGFloat? = nil) {
        sections.append((section, height, nil))
        container.addSubview(section)
        needsLayout = true
    }

    /// 测量宽度已扣除页面两侧留白。内容变化后由调用方请求重新布局。
    func addSection(_ section: NSView, fillsRemainingHeight: Bool = false, heightForWidth: @escaping (CGFloat) -> CGFloat) {
        if fillsRemainingHeight { fillingSection = section }
        sections.append((section, nil, heightForWidth))
        container.addSubview(section)
        needsLayout = true
    }

    func setSubtitle(_ value: String) {
        subtitleLabel.stringValue = value
        needsLayout = true
    }

    func setSectionHeight(_ section: NSView, height: CGFloat) {
        guard let index = sections.firstIndex(where: { $0.view === section }),
              sections[index].height != height else { return }
        sections[index] = (section, height, nil)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scrollView?.frame = bounds
        let viewportWidth = scrollView?.contentSize.width ?? bounds.width
        layoutSections(in: viewportWidth)
        // 系统设置为始终显示滚动条时，首次溢出可能改变可用宽度。
        if let actual = scrollView?.contentSize.width, actual != viewportWidth {
            layoutSections(in: actual)
        }
    }

    private func layoutSections(in viewportWidth: CGFloat) {
        let x = chrome.horizontalPadding
        let width = max(0, viewportWidth - 2 * x)
        let leading = chrome.headerLeadingPadding
        let titleHeight = titleLabel.toolFittingSize.height
        let subtitleWidth = min(720, max(0, width - leading))
        subtitleLabel.preferredMaxLayoutWidth = subtitleWidth
        let subtitleHeight = subtitleLabel.cell?.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: subtitleWidth, height: .greatestFiniteMagnitude)
        ).height ?? subtitleLabel.toolFittingSize.height
        let headerHeight = titleHeight + 2 + subtitleHeight
        header.frame = CGRect(x: x, y: chrome.topPadding, width: width, height: headerHeight)
        titleLabel.frame = CGRect(x: leading, y: 0, width: max(0, width - leading), height: titleHeight)
        subtitleLabel.frame = CGRect(x: leading, y: titleHeight + 2, width: subtitleWidth, height: subtitleHeight)
        rail.frame = CGRect(x: 0, y: 4, width: chrome.headerRailWidth, height: max(0, headerHeight - 8))
        var y = header.frame.maxY + chrome.headerBottomPadding
        divider.frame = CGRect(x: x, y: y - 0.5, width: width, height: 0.5)
        // 普通弹性区从零开始，指定填充区从测量高度开始，共同平分剩余空间。
        let sizes = sections.map { section in
            let measured = section.height ?? section.measure?(width)
            return (minimum: max(0, measured ?? 0), expands: measured == nil || section.view === fillingSection)
        }
        let fixed = sizes.reduce(CGFloat.zero) { $0 + $1.minimum + chrome.sectionSpacing }
        let count = sizes.count(where: { $0.expands })
        let flexible = max(0, bounds.height - chrome.bottomPadding - y - fixed) / CGFloat(max(1, count))
        for (section, size) in zip(sections, sizes) {
            y += chrome.sectionSpacing
            let height = size.minimum + (size.expands ? flexible : 0)
            section.view.frame = CGRect(x: x, y: y, width: width, height: height)
            y += height
        }
        scrollView?.documentView?.setFrameSize(NSSize(width: viewportWidth, height: y + chrome.bottomPadding))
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
    var contentPadding = IndexPanelMetrics.contentPadding { didSet { needsLayout = true } }
    let titleLabel: NSTextField
    private let accessory: NSView?
    private let content: NSView

    init(_ title: String, content: NSView, accessory: NSView? = nil) {
        titleLabel = .toolLabel(title, font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)
        titleLabel.setAccessibilityElement(true)
        titleLabel.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        self.content = content
        self.accessory = accessory
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        stroke = ToolPalette.border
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
        titleLabel.frame = CGRect(x: x, y: (h - labelHeight) / 2,
                                  width: max(0, bounds.width - 2 * x - size.width - 8), height: labelHeight)
        let inset = contentPadding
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
    private let spacing: CGFloat = 6

    override var intrinsicContentSize: NSSize {
        var size = NSSize.zero
        for case let button as NSButton in subviews {
            let item = button.intrinsicContentSize
            size.width += item.width + (size.width > 0 ? spacing : 0)
            size.height = max(size.height, item.height)
        }
        return size
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for case let button as NSButton in subviews {
            let size = button.intrinsicContentSize
            button.frame = CGRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + spacing
        }
    }
}

final class ToolActionButton: NSButton {
    enum Style { case primary, secondary, quiet, icon, badge, segment, snippet }
    private let style: Style
    private let performAction: () -> Void
    private var hover: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private weak var page: ToolPageView?
    // 独立面板由窗口管理交互，工具页额外遵守自己的停靠状态。
    var isLive: Bool { window != nil && (page?.isLive ?? true) }
    var onPark: (() -> Void)?
    private var copyReset: Task<Void, Never>?
    private var originalLabel: String?
    private var originalHelp: String?
    private var progress: NSProgressIndicator?

    private let keycap: String?
    private var keycapWidth: CGFloat {
        guard let keycap else { return 0 }
        let label = AppKitKeycap.spacedLabel(keycap) as NSString
        return ceil(label.size(withAttributes: [.font: ToolFonts.keycap]).width) + 14
    }

    init(_ title: String, symbol: String? = nil, style: Style, keycap: String? = nil, action: @escaping () -> Void) {
        self.keycap = keycap
        self.style = style
        performAction = action
        super.init(frame: .zero)
        self.title = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        target = self
        self.action = #selector(activate)
        isBordered = false
        focusRingType = .exterior
        switch style {
        case .snippet: font = ToolFonts.monoCaption
        case .badge: font = ToolFonts.monoValueSmall
        case .segment: font = ToolFonts.label
        case .primary: font = ToolFonts.bodyMedium()
        case .icon, .secondary, .quiet: font = ToolFonts.buttonSmall
        }
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = style == .icon ? .imageOnly : .imageLeading
        }
        setActionLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius = style == .primary ? ToolMetrics.CornerRadius.field : ToolMetrics.CornerRadius.control
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).fill()
    }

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

    /// 原位替换图标，保留标题和按钮宽度。仅在操作期间创建进度控件。
    func setActivity(_ busy: Bool, label: String, busyLabel: String) {
        if busy, progress == nil {
            resetCopyFeedback()
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.setAccessibilityElement(false)
            addSubview(spinner)
            progress = spinner
            needsLayout = true
            needsDisplay = true
        } else if !busy, let progress {
            progress.stopAnimation(nil)
            progress.removeFromSuperview()
            self.progress = nil
            needsDisplay = true
        }
        if originalLabel != nil {
            // 复制成功的短暂反馈结束后恢复空闲文案。
            originalLabel = label
            originalHelp = label
        } else {
            setActionLabel(busy ? busyLabel : label)
        }
    }

    override func layout() {
        super.layout()
        guard let progress else { return }
        let width = (title as NSString).size(withAttributes: [.font: font ?? ToolFonts.buttonSmall]).width
        let x = style == .icon ? bounds.midX - 7 : (bounds.width - width - 18) / 2
        progress.frame = NSRect(x: x, y: bounds.midY - 7, width: 14, height: 14)
    }

    fileprivate func updateInteraction() {
        if let progress {
            progress.isHidden = !isLive
            if isLive { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        }
        if !isLive {
            hovered = false
            resetCopyFeedback()
            onPark?()
        }
        let help = accessibilityHelp()
        let hasHint = style == .icon || style == .quiet || keycap != nil || help != title
        toolTip = isLive && hasHint ? help : nil
    }

    override func accessibilityPerformPress() -> Bool {
        guard isLive, isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
        return sendAction(action, to: target)
    }

    func confirmCopy() {
        copyReset?.cancel()
        if originalLabel == nil {
            originalLabel = accessibilityLabel() ?? title
            originalHelp = accessibilityHelp()
        }
        updateCopyFeedback(true, label: "已复制")
        copyReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ToolMotion.CopyTick.hold))
            guard !Task.isCancelled else { return }
            self?.resetCopyFeedback()
        }
    }

    func resetCopyFeedback() {
        guard let originalLabel else { return }
        self.originalLabel = nil
        copyReset?.cancel()
        copyReset = nil
        updateCopyFeedback(false, label: originalLabel)
        originalHelp = nil
    }

    private func updateCopyFeedback(_ copied: Bool, label: String) {
        if isLive && !ToolMotion.systemReduceMotionEnabled {
            let transition = CATransition()
            transition.duration = copied ? ToolMotion.CopyTick.out : ToolMotion.CopyTick.back
            layer?.add(transition, forKey: "feedback")
            if copied && style == .icon {
                layer?.add(ToolMotion.AppKitPreset.confirmation(), forKey: "confirmation")
            } else {
                layer?.removeAnimation(forKey: "confirmation")
            }
        }
        if image != nil {
            image = NSImage(systemSymbolName: copied ? "checkmark" : IndexActionSymbol.copy, accessibilityDescription: nil)
        }
        contentTintColor = copied ? ToolPalette.success : ToolPalette.textSecondary
        setAccessibilityLabel(label)
        let help = copied ? label : originalHelp ?? label
        setAccessibilityHelp(help)
        toolTip = isLive ? help : nil
        needsDisplay = true
    }

    @objc private func activate() {
        guard isLive, isEnabled else { return }
        performAction()
    }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .primary, .segment:
            let text = (title as NSString).size(withAttributes: [.font: font ?? ToolFonts.label])
            return NSSize(width: ceil(text.width) + (style == .primary ? 24 : 26) + (image == nil ? 0 : 18)
                          + (keycap == nil ? 0 : keycapWidth + 8),
                          height: style == .primary ? ToolMetrics.ControlHeight.cta32 : ToolMetrics.ControlHeight.compact28)
        case .snippet:
            return NSSize(width: ceil((title as NSString).size(withAttributes: [.font: ToolFonts.monoCaption]).width) + 14,
                          height: ToolMetrics.ControlHeight.icon24)
        case .badge: return NSSize(width: ceil((title as NSString).size(withAttributes: [.font: ToolFonts.monoValueSmall]).width) + 16, height: 24)
        case .secondary, .quiet: return NSSize(width: max(60, super.intrinsicContentSize.width + 14), height: 28)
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
            drawTitle(with: color)
            return
        }
        let resting: NSColor
        switch style {
        case .icon, .snippet, .quiet: resting = .clear
        case .secondary: resting = ToolPalette.utilityBackground
        default: resting = ToolPalette.editorBackground
        }
        let color = selected ? ToolPalette.selectionFill : isHighlighted && isEnabled ? ToolPalette.activeFill : highlighted ? ToolPalette.hoverFill : resting
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: style == .badge ? 2 : 0.5),
                                 xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control)
        let confirmed = originalLabel != nil && style == .secondary
        (confirmed ? ToolPalette.successSoft : color).setFill()
        shape.fill()
        if style != .icon && style != .quiet {
            let outline = selected ? ToolPalette.selectionStroke : ToolPalette.border
            (confirmed ? ToolPalette.success.withAlphaComponent(0.35) : outline).setStroke()
            shape.lineWidth = style == .badge ? 1 : 0.5
            shape.stroke()
        }
        if style == .icon {
            if progress == nil { super.draw(dirtyRect) }
            return
        }
        let ink: NSColor
        if originalLabel != nil { ink = ToolPalette.success }
        else if selected { ink = ToolPalette.accentHover }
        else if !isEnabled { ink = ToolPalette.textTertiary }
        else if style == .snippet || style == .badge || style == .quiet { ink = ToolPalette.textSecondary }
        else { ink = ToolPalette.textPrimary }
        drawTitle(with: ink)
    }

    private func drawTitle(with ink: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? ToolFonts.buttonSmall, .foregroundColor: ink
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let trailing = keycap == nil ? 0 : keycapWidth + 8
        var x = (bounds.width - textSize.width - trailing - (image == nil ? 0 : 18)) / 2
        if let keycap {
            let frame = NSRect(x: bounds.width - x - keycapWidth, y: bounds.midY - 9, width: keycapWidth, height: 18)
            AppKitKeycap.draw(keycap, in: frame, onAccent: style == .primary)
        }
        if let image, progress == nil {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(.init(paletteColors: [ink]))
            image.withSymbolConfiguration(config)?.draw(
                in: CGRect(x: x, y: bounds.midY - 6.5, width: 13, height: 13),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }
        if image != nil { x += 18 }
        (title as NSString).draw(at: CGPoint(x: x, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
    }
}

final class ToolResultStatus: ToolSurface {
    private let symbol = NSImageView()
    private let title = NSTextField.toolLabel("", font: ToolFonts.bodyMedium())
    private let message = NSTextField.toolLabel("", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
    private let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = ToolMetrics.CornerRadius.field
        symbol.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.large, weight: .regular)
        symbol.contentTintColor = ToolPalette.textTertiary
        symbol.setAccessibilityElement(false)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("处理中…")
        addSubview(symbol)
        addSubview(title)
        addSubview(message)
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String, title heading: String? = nil, icon: String? = nil, busy: Bool = false) {
        title.stringValue = heading ?? ""
        title.isHidden = heading == nil
        symbol.image = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        symbol.isHidden = icon == nil
        message.stringValue = text
        message.textColor = heading == nil && !busy ? ToolPalette.textTertiary : ToolPalette.textSecondary
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        stroke = heading == nil ? ToolPalette.border : .clear
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: title.isHidden ? 70 : 68 + title.intrinsicContentSize.height + message.intrinsicContentSize.height)
    }

    override func layout() {
        super.layout()
        let labelSize = message.intrinsicContentSize
        let width = min(max(0, bounds.width - 24), labelSize.width)
        let shift: CGFloat = spinner.isHidden ? 0 : 11
        let y: CGFloat
        if title.isHidden {
            y = bounds.midY - labelSize.height / 2
        } else {
            symbol.frame = NSRect(x: bounds.midX - 16, y: 12, width: 32, height: 32)
            let size = title.intrinsicContentSize
            title.frame = NSRect(x: bounds.midX - size.width / 2, y: 52, width: size.width, height: size.height)
            y = title.frame.maxY + 4
        }
        message.frame = NSRect(x: bounds.midX - width / 2 + shift, y: y, width: width, height: labelSize.height)
        spinner.frame = NSRect(x: message.frame.minX - 22, y: bounds.midY - 7, width: 14, height: 14)
    }
}
