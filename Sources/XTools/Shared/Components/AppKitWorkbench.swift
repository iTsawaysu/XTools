import AppKit

typealias ToolPalette = ToolTheme.Palette
typealias ToolFonts = ToolTypography.AppKitMirror

private final class ToolLabel: NSTextField {
    override var intrinsicContentSize: NSSize {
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

    var toolFittingSize: NSSize {
        guard let cell else { return intrinsicContentSize }
        let size = cell.cellSize
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }
}

class ToolSurface: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var stroke: NSColor = .clear { didSet { needsDisplay = true } }
    var restingHairline: NSColor? = nil { didSet { needsDisplay = true } }
    var strokeWidth: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func updateLayer() {
        guard let layer else { return }
        var bg: CGColor?
        var border: CGColor?
        var width: CGFloat = 0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = fill == .clear ? nil : fill.cgColor
            if stroke != .clear && strokeWidth > 0 {
                border = stroke.cgColor
                width = strokeWidth
            } else if let hairline = restingHairline {
                border = hairline.cgColor
                width = ToolMetrics.BorderWidth.hairline
            }
        }
        layer.backgroundColor = bg
        layer.borderColor = border
        layer.borderWidth = width
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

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
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private var headerAccessory: NSView?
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
        container.addSubview(header)
        header.addSubview(titleLabel)
        header.addSubview(subtitleLabel)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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

    func addSection(_ section: NSView, height: CGFloat? = nil) {
        sections.append((section, height, nil))
        container.addSubview(section)
        needsLayout = true
    }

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

    func setHeaderAccessory(_ accessory: NSView?) {
        headerAccessory?.removeFromSuperview()
        headerAccessory = accessory
        if let accessory {
            header.addSubview(accessory)
        }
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
        guard bounds.width > 0 else { return }
        scrollView?.frame = bounds
        let contentWidth = scrollView?.contentSize.width ?? 0
        let viewportWidth = contentWidth > 0 ? contentWidth : bounds.width
        layoutSections(in: viewportWidth)
        if let actual = scrollView?.contentSize.width, actual > 0, actual != viewportWidth {
            layoutSections(in: actual)
        }
    }

    private func layoutSections(in viewportWidth: CGFloat) {
        let x = chrome.horizontalPadding
        let width = max(0, viewportWidth - 2 * x)
        let leading = chrome.headerLeadingPadding
        let titleHeight = titleLabel.toolFittingSize.height
        let accessorySize = headerAccessory?.intrinsicContentSize ?? .zero
        let accessoryReservedWidth = (headerAccessory != nil && accessorySize.width > 0 && width > accessorySize.width + 240)
            ? accessorySize.width + 16 : 0
        let textColumnWidth = max(0, width - leading - accessoryReservedWidth)
        let subtitleWidth = min(720, textColumnWidth)
        subtitleLabel.preferredMaxLayoutWidth = subtitleWidth
        let subtitleHeight = subtitleLabel.cell?.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: subtitleWidth, height: .greatestFiniteMagnitude)
        ).height ?? subtitleLabel.toolFittingSize.height
        let textBlockHeight = titleHeight + 4 + subtitleHeight
        let headerHeight: CGFloat
        if let headerAccessory, accessorySize.width > 0 {
            if accessoryReservedWidth > 0 {
                headerHeight = max(textBlockHeight, accessorySize.height)
                headerAccessory.frame = CGRect(
                    x: width - accessorySize.width,
                    y: (headerHeight - accessorySize.height) / 2,
                    width: accessorySize.width,
                    height: accessorySize.height
                )
            } else {
                headerHeight = textBlockHeight + 10 + accessorySize.height
                headerAccessory.frame = CGRect(
                    x: leading,
                    y: textBlockHeight + 10,
                    width: min(width - leading, accessorySize.width),
                    height: accessorySize.height
                )
            }
        } else {
            headerHeight = textBlockHeight
        }
        header.frame = CGRect(x: x, y: chrome.topPadding, width: width, height: headerHeight)
        titleLabel.frame = CGRect(x: leading, y: 0, width: textColumnWidth, height: titleHeight)
        subtitleLabel.frame = CGRect(x: leading, y: titleHeight + 4, width: subtitleWidth, height: subtitleHeight)
        var y = header.frame.maxY + chrome.headerBottomPadding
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
        stroke = .clear
        strokeWidth = 0
        restingHairline = ToolPalette.border
        radius = IndexPanelMetrics.cornerRadius
        addSubview(titleLabel)
        addSubview(content)
        if let accessory { addSubview(accessory) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func height(forContent height: CGFloat) -> CGFloat {
        IndexPanelMetrics.headerHeight + IndexPanelMetrics.contentPadding + height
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
        content.frame = CGRect(x: inset, y: h, width: max(0, bounds.width - 2 * inset),
                               height: max(0, bounds.height - h - inset))
    }
}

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

private final class LayerOnlyButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class ToolActionButton: NSButton {
    enum Style { case primary, secondary, quiet, icon, badge, segment, snippet }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { LayerOnlyButtonCell.self }
        set {}
    }

    private let style: Style
    private let performAction: () -> Void
    private var hover: NSTrackingArea?
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isLive)
            needsDisplay = true
        }
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if style != .segment {
                ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: !isLive)
            }
            needsDisplay = true
        }
    }
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }
    override var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }
    override var title: String {
        didSet {
            titleField?.stringValue = title
            needsLayout = true
            needsDisplay = true
        }
    }
    override var contentTintColor: NSColor? {
        didSet { needsDisplay = true }
    }
    private weak var page: ToolPageView?
    var isLive: Bool { window != nil && (page?.isLive ?? true) }
    var onPark: (() -> Void)?
    private var copyReset: Task<Void, Never>?
    private var originalLabel: String?
    private var originalHelp: String?
    private var progress: NSProgressIndicator?

    private var symbolName: String? {
        didSet {
            if let symbolName {
                let icon = ensureIconView()
                icon.symbolName = symbolName
                icon.isHidden = progress != nil
            } else {
                iconView?.symbolName = ""
                iconView?.isHidden = true
            }
            needsLayout = true
            needsDisplay = true
        }
    }
    private var iconView: LucideIconView?
    private let titleField: NSTextField?
    private let keycapView: AppKitKeycapView?

    private func ensureIconView() -> LucideIconView {
        if let iconView { return iconView }
        let icon = LucideIconView(size: style == .icon ? 14 : 12.5)
        icon.setAccessibilityElement(false)
        addSubview(icon)
        iconView = icon
        return icon
    }

    private let keycap: String?
    private var keycapWidth: CGFloat {
        guard let keycapView else { return 0 }
        return keycapView.intrinsicContentSize.width
    }

    init(_ title: String, symbol: String? = nil, style: Style, keycap: String? = nil, action: @escaping () -> Void) {
        self.keycap = keycap
        self.style = style
        self.keycapView = keycap.map { AppKitKeycapView($0, onAccent: style == .primary) }
        self.titleField = style == .icon ? nil : NSTextField.toolLabel("", font: ToolFonts.buttonSmall, color: ToolPalette.textPrimary)
        performAction = action
        super.init(frame: .zero)
        self.title = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        target = self
        self.action = #selector(activate)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        switch style {
        case .snippet: font = ToolFonts.monoCaption
        case .badge: font = ToolFonts.monoValueSmall
        case .segment: font = ToolFonts.label
        case .primary: font = ToolFonts.bodyMedium()
        case .icon, .secondary, .quiet: font = ToolFonts.buttonSmall
        }
        if let titleField {
            titleField.font = font
            titleField.stringValue = title
            titleField.setAccessibilityElement(false)
            addSubview(titleField)
        }
        if let keycapView {
            keycapView.setAccessibilityElement(false)
            addSubview(keycapView)
        }
        if let symbol {
            symbolName = symbol
            let icon = ensureIconView()
            icon.symbolName = symbol
            icon.isHidden = false
            imagePosition = style == .icon ? .imageOnly : .imageLeading
        }
        setActionLabel(title)
        needsDisplay = true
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

    func setActivity(_ busy: Bool, label: String, busyLabel: String) {
        if busy, progress == nil {
            resetCopyFeedback()
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.setAccessibilityElement(false)
            addSubview(spinner)
            progress = spinner
            iconView?.isHidden = true
            needsLayout = true
            needsDisplay = true
        } else if !busy, let progress {
            progress.stopAnimation(nil)
            progress.removeFromSuperview()
            self.progress = nil
            iconView?.isHidden = symbolName == nil
            needsLayout = true
            needsDisplay = true
        }
        if originalLabel != nil {
            originalLabel = label
            originalHelp = label
        } else {
            setActionLabel(busy ? busyLabel : label)
        }
    }

    override func layout() {
        super.layout()
        let hasIcon = symbolName != nil && progress == nil
        if style == .icon {
            if let iconView {
                let side = iconView.pointSize
                iconView.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            }
            progress?.frame = NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
            return
        }
        let textSize = titleField?.toolFittingSize ?? .zero
        let iconSpace: CGFloat = (symbolName != nil || progress != nil) ? 18 : 0
        let trailing: CGFloat = keycapView == nil ? 0 : keycapWidth + 8
        let totalWidth = iconSpace + textSize.width + trailing
        var x = max(6, (bounds.width - totalWidth) / 2)
        if let progress {
            progress.frame = NSRect(x: x, y: bounds.midY - 7, width: 14, height: 14)
            x += 18
        } else if hasIcon, let iconView {
            let side = iconView.pointSize
            iconView.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
            x += 18
        }
        let titleW = min(textSize.width, max(0, bounds.width - x - trailing - 4))
        let titleRect = NSRect(x: x, y: (bounds.height - textSize.height) / 2, width: titleW, height: textSize.height)
        titleField?.frame = titleRect
        if let keycapView {
            keycapView.frame = NSRect(x: titleRect.maxX + 8, y: bounds.midY - 9, width: keycapWidth, height: 18)
        }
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
        if symbolName != nil {
            let nextSymbol = copied ? "checkmark" : IndexActionSymbol.copy
            symbolName = nextSymbol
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
        let fontUsed = font ?? ToolFonts.buttonSmall
        let text = (title as NSString).size(withAttributes: [.font: fontUsed])
        let iconExtra: CGFloat = symbolName == nil ? 0 : 18
        switch style {
        case .primary, .segment:
            return NSSize(width: ceil(text.width) + (style == .primary ? 24 : 24) + iconExtra
                          + (keycapView == nil ? 0 : keycapWidth + 8),
                          height: style == .primary ? ToolMetrics.ControlHeight.cta32 : ToolMetrics.ControlHeight.compact28)
        case .snippet:
            return NSSize(width: ceil(text.width) + 14 + iconExtra, height: ToolMetrics.ControlHeight.icon24)
        case .badge:
            return NSSize(width: ceil(text.width) + 16 + iconExtra, height: 24)
        case .secondary, .quiet:
            return NSSize(width: max(style == .quiet ? 44 : 60, ceil(text.width) + 18 + iconExtra + (keycapView == nil ? 0 : keycapWidth + 8)), height: 28)
        case .icon:
            return NSSize(width: 24, height: 24)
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        let selected = state == .on
        let pressed = isHighlighted && isEnabled
        let highlighted = (hovered || pressed) && isEnabled

        let bgColor: NSColor
        let borderColor: NSColor
        let ink: NSColor
        let cornerRadius: CGFloat

        switch style {
        case .primary:
            cornerRadius = ToolMetrics.CornerRadius.field
            if !isEnabled {
                bgColor = ToolPalette.disabledPrimaryFill
                borderColor = ToolPalette.border
                ink = ToolPalette.disabledPrimaryInk
            } else {
                bgColor = pressed ? ToolPalette.accentPressed : (hovered ? ToolPalette.accentHover : ToolPalette.accent)
                borderColor = .clear
                ink = ToolPalette.onAccent
            }
            keycapView?.onAccent = isEnabled
        case .segment:
            cornerRadius = ToolMetrics.CornerRadius.nestedControl
            bgColor = (highlighted && !selected) ? (pressed ? ToolPalette.activeFill : ToolPalette.hoverFill) : .clear
            borderColor = .clear
            ink = selected ? ToolPalette.textPrimary : ToolPalette.textSecondary
        default:
            cornerRadius = ToolMetrics.CornerRadius.control
            let resting: NSColor = (style == .icon || style == .quiet) ? .clear : ToolPalette.utilityBackground
            let confirmed = originalLabel != nil && style == .secondary
            if confirmed {
                bgColor = ToolPalette.successSoft
            } else if selected {
                bgColor = ToolPalette.selectionFill
            } else if pressed {
                bgColor = ToolPalette.activeFill
            } else if hovered && isEnabled {
                bgColor = resting == .clear ? ToolPalette.hoverFill : ToolPalette.activeFill
            } else {
                bgColor = resting
            }
            borderColor = (style == .secondary || style == .badge) && !confirmed ? ToolPalette.border : .clear
            if originalLabel != nil { ink = ToolPalette.success }
            else if selected { ink = ToolPalette.accent }
            else if !isEnabled { ink = ToolPalette.textTertiary }
            else if style == .icon { ink = (hovered || pressed) ? ToolPalette.textPrimary : (contentTintColor ?? ToolPalette.textSecondary) }
            else if style == .snippet || style == .badge || style == .quiet { ink = (hovered || pressed) ? ToolPalette.textPrimary : ToolPalette.textSecondary }
            else { ink = ToolPalette.textPrimary }
        }

        var cgBg: CGColor?
        var cgBorder: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cgBg = bgColor == .clear ? nil : bgColor.cgColor
            cgBorder = borderColor == .clear ? nil : borderColor.cgColor
        }
        layer.backgroundColor = cgBg
        layer.borderColor = cgBorder
        layer.borderWidth = cgBorder == nil ? 0 : ToolMetrics.BorderWidth.hairline
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous

        titleField?.textColor = ink
        iconView?.tintColor = ink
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
        symbol.image = icon.map { LucideIconRenderer.templateImage(symbol: $0, pointSize: 22) }
        symbol.isHidden = icon == nil
        message.stringValue = text
        message.textColor = heading == nil && !busy ? ToolPalette.textTertiary : ToolPalette.textSecondary
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        stroke = .clear
        strokeWidth = 0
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
