import AppKit

private final class SidebarLayerButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class SidebarLabelButton: NSButton {
    enum Position { case header, tool, dashboard, footer }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { SidebarLayerButtonCell.self }
        set {}
    }

    private let position: Position
    private let disclosure: LucideIconView?
    private let iconView = LucideIconView(size: 14)
    private let titleLabel = NSTextField.toolLabel("", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private let keycapView: AppKitKeycapView?

    private var expanded: Bool?
    private var favoriteSection = false
    private var selected = false
    private var hovered = false
    private var iconName = ""

    init(_ position: Position) {
        self.position = position
        disclosure = position == .header ? LucideIconView(symbol: "chevron.right", size: 10) : nil
        keycapView = position == .dashboard ? AppKitKeycapView("⌘0") : nil
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true

        if let disclosure {
            disclosure.frame = NSRect(x: 8, y: (SidebarMetrics.groupHeaderHeight - 10) / 2, width: 10, height: 10)
            disclosure.setAccessibilityElement(false)
            addSubview(disclosure)
        }
        iconView.setAccessibilityElement(false)
        titleLabel.setAccessibilityElement(false)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        addSubview(iconView)
        addSubview(titleLabel)
        if let keycapView {
            keycapView.setAccessibilityElement(false)
            addSubview(keycapView)
        }
        if position == .footer || position == .dashboard {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                           owner: self, userInfo: nil))
        }
        configureStyleMetrics()
    }

    private func configureStyleMetrics() {
        switch position {
        case .header:
            iconView.pointSize = ToolMetrics.IconSize.small
            titleLabel.font = ToolFonts.compactBody
        case .tool:
            iconView.pointSize = 14.5
            titleLabel.font = ToolFonts.bodyLarge(weight: .regular)
        case .dashboard:
            iconView.pointSize = ToolMetrics.IconSize.small
            titleLabel.font = ToolFonts.label
        case .footer:
            iconView.pointSize = ToolMetrics.IconSize.small
            titleLabel.font = ToolFonts.label
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: false)
            needsDisplay = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: SidebarMetrics.rowCornerRadius, yRadius: SidebarMetrics.rowCornerRadius).fill()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor, !isAccessibilityHidden() else { return false }
        return sendAction(action, to: target)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        if position == .footer || position == .dashboard {
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
        }
        needsDisplay = true
    }

    func configure(_ name: String, icon: String, selected: Bool = false, label: String? = nil) {
        if title != name {
            title = name
            titleLabel.stringValue = name
        }
        if icon != iconName {
            iconName = icon
            iconView.symbolName = icon
        }
        self.selected = selected
        switch position {
        case .header:
            titleLabel.font = selected ? ToolFonts.label : ToolFonts.compactBody
        case .tool:
            titleLabel.font = ToolFonts.bodyLarge(weight: selected ? .medium : .regular)
        case .dashboard:
            titleLabel.font = .systemFont(ofSize: 12.5, weight: selected ? .semibold : .medium)
        case .footer:
            titleLabel.font = ToolFonts.label
        }
        setAccessibilityLabel(label ?? name)
        needsLayout = true
        needsDisplay = true
    }

    func configureHeader(expanded: Bool, favoriteSection: Bool, animated: Bool) {
        self.favoriteSection = favoriteSection
        let shouldAnimate = animated && self.expanded != nil && self.expanded != expanded
        self.expanded = expanded
        guard let disclosure else { return }
        disclosure.tintColor = foreground
        let rotation: CGFloat = expanded ? 90 : 0
        if shouldAnimate {
            ToolMotion.AppKitPreset.accordion.animate {
                disclosure.animator().frameCenterRotation = rotation
            }
        } else {
            disclosure.frameCenterRotation = rotation
        }
    }

    private var foreground: NSColor {
        switch position {
        case .header:
            if selected { return ToolPalette.textPrimary }
            return hovered || expanded == true ? ToolPalette.textSecondary : ToolPalette.textTertiary
        case .tool: return selected ? ToolPalette.textPrimary : ToolPalette.textSecondary
        case .dashboard: return selected || hovered ? ToolPalette.textPrimary : ToolPalette.textSecondary
        case .footer: return hovered ? ToolPalette.textPrimary : ToolPalette.textSecondary
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let iconSide = iconView.pointSize
        let textH = ceil(titleLabel.toolFittingSize.height)
        var left: CGFloat
        var iconWidth: CGFloat = SidebarMetrics.iconSize
        var spacing: CGFloat = 8
        var right = bounds.width

        switch position {
        case .header:
            left = 24
            right -= 8
        case .tool:
            left = SidebarMetrics.toolRowHorizontalPadding + 2
            iconWidth = 15
            spacing = 6
            right -= 2
        case .dashboard:
            left = SidebarMetrics.toolRowHorizontalPadding
            spacing = 9
            let ks = keycapView?.intrinsicContentSize ?? NSSize(width: 28, height: 18)
            keycapView?.frame = NSRect(x: bounds.width - left - ks.width, y: bounds.midY - ks.height / 2,
                                       width: ks.width, height: ks.height)
            right = (keycapView?.frame.minX ?? bounds.width) - 6
        case .footer:
            iconWidth = 14
            spacing = 6
            let tw = ceil(titleLabel.toolFittingSize.width)
            left = max(4, (bounds.width - iconWidth - spacing - tw) / 2)
        }

        iconView.frame = NSRect(
            x: left + (iconWidth - iconSide) / 2,
            y: bounds.midY - iconSide / 2,
            width: iconSide,
            height: iconSide
        )
        let textX = left + iconWidth + spacing
        let textW = max(0, right - textX)
        titleLabel.frame = NSRect(x: textX, y: bounds.midY - textH / 2, width: textW, height: textH)
    }

    override func updateLayer() {
        guard let layer else { return }
        let showFill = isHighlighted
            || ((position == .footer || position == .dashboard) && hovered)
            || (position == .dashboard && selected)
        var cgBg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if showFill {
                let fill = (position == .dashboard && selected) ? ToolPalette.selectionFill : ToolPalette.hoverFill
                cgBg = (isHighlighted ? ToolPalette.activeFill : fill).cgColor
            }
        }
        layer.backgroundColor = cgBg
        layer.cornerRadius = SidebarMetrics.rowCornerRadius
        layer.cornerCurve = .continuous

        let color = foreground
        titleLabel.textColor = color
        disclosure?.tintColor = color
        if position == .tool {
            iconView.tintColor = selected ? ToolPalette.accent : ToolPalette.textSecondary
        } else if position == .dashboard {
            iconView.tintColor = selected ? ToolPalette.accent : color
        } else {
            iconView.tintColor = color
        }
    }
}

final class SidebarNavigationRow: NSView, NSMenuDelegate {
    let primary: SidebarLabelButton
    let favorite: TitlebarButton?
    private let hoverLayer = CALayer()
    private var item: ToolNavigationItem?
    private var reduceMotion = false
    private(set) var isHovered = false
    var currentConfiguration: (() -> SidebarNavigationListConfiguration?)?
    private var track: SidebarNavigationTrackView? { superview as? SidebarNavigationTrackView }
    private var canActivate: Bool {
        guard let track, track.interaction.isInteractionEnabled,
              let document = track.superview as? SidebarNavigationDocumentView else { return false }
        return document.isKeyboardNavigationEnabled && !isHiddenOrHasHiddenAncestor
    }

    init(kind: SidebarNavigationTrackKind) {
        primary = SidebarLabelButton(kind == .header ? .header : .tool)
        favorite = kind == .header ? nil : TitlebarButton(symbol: "star", size: ToolMetrics.IconSize.micro, isFavorite: true)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        hoverLayer.cornerRadius = SidebarMetrics.rowCornerRadius
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        layer?.addSublayer(hoverLayer)
        primary.target = self
        primary.action = #selector(activateRow)
        addSubview(primary)
        if let favorite {
            let context = NSMenu()
            context.autoenablesItems = false
            context.delegate = self
            menu = context
            primary.menu = context
            favorite.menu = context
            favorite.target = self
            favorite.action = #selector(toggleFavorite(_:))
            addSubview(favorite)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHoverLayerColor()
    }

    private func updateHoverLayerColor() {
        var bg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = ToolPalette.hoverFill.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.backgroundColor = bg
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        CATransaction.commit()
        let trailing: CGFloat = favorite == nil ? 0 : 24 + 2
        primary.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - trailing), height: bounds.height)
        favorite?.frame = NSRect(x: primary.frame.maxX, y: bounds.midY - 12, width: 24, height: 24)
    }

    func update(entry: SidebarNavigationEntry, isHighlighted: Bool,
                isSearchActive: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        switch entry.content {
        case .header(let group, let expanded):
            let prefix = isSearchActive ? "搜索时保持展开" : (expanded ? "折叠" : "展开")
            primary.configure(group.title, icon: group.systemImage, selected: isHighlighted, label: prefix + group.title)
            primary.setAccessibilityIdentifier("sidebar.group." + group.id)
            primary.setAccessibilityValue(expanded ? "已展开" : "已收起")
            primary.configureHeader(expanded: expanded, favoriteSection: group.section == .favorites,
                                    animated: !isSearchActive && !reduceMotion)
        case .item(let item, _):
            let changed = self.item != nil && self.item?.isFavorite != item.isFavorite
            self.item = item
            primary.configure(item.title, icon: item.systemImage, selected: isHighlighted)
            primary.toolTip = item.title
            primary.setAccessibilityIdentifier("sidebar.tool." + item.id.rawValue)
            primary.setAccessibilityValue(isHighlighted ? "已选择" : "")
            primary.setAccessibilitySelected(isHighlighted)
            guard let favorite else { return }
            favorite.setSymbol(item.isFavorite ? "star.fill" : "star")
            favorite.contentTintColor = item.isFavorite
                ? (isHighlighted ? ToolPalette.accent : ToolPalette.textTertiary) : ToolPalette.textSecondary
            let label = (item.isFavorite ? "取消收藏" : "收藏") + item.title
            favorite.setAccessibilityIdentifier("sidebar.favorite." + item.id.rawValue)
            if changed && !reduceMotion { favorite.updateLabel(label) }
            else { favorite.setAccessibilityLabel(label) }
            updateFavoriteVisibility(animated: changed && !reduceMotion)
        case .spacing: break
        }
    }

    func setHovered(_ value: Bool) {
        isHovered = value
        let animated = !reduceMotion && window != nil
        primary.setHovered(value)
        updateHoverLayerColor()
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? ToolMotion.Duration.micro : 0)
        hoverLayer.opacity = value ? 1 : 0
        CATransaction.commit()
        updateFavoriteVisibility(animated: animated)
    }

    private func updateFavoriteVisibility(animated: Bool) {
        guard let favorite, let item else { return }
        let visible = item.isFavorite || isHovered
        favorite.toolTip = visible ? (item.isFavorite ? "取消收藏" : "加入收藏") : nil
        favorite.setAccessibilityHidden(!visible)
        if animated {
            ToolMotion.AppKitPreset.controlFeedback.animate { favorite.animator().alphaValue = visible ? 1 : 0 }
        } else { favorite.alphaValue = visible ? 1 : 0 }
    }

    @objc private func activateRow() {
        guard canActivate else { return }
        if let document = track?.superview as? SidebarNavigationDocumentView, window?.firstResponder !== primary {
            window?.makeFirstResponder(document)
        }
        if let event = NSApp.currentEvent, let onHeader = track?.onActivateHeader { onHeader(event) }
        else { track?.onActivateRow?() }
    }

    @objc private func toggleFavorite(_ sender: Any) {
        guard canActivate, let item else { return }
        if sender is NSButton && !item.isFavorite && !isHovered { return }
        currentConfiguration?()?.onToggleFavorite(item.id)
    }

    @objc private func moveFavorite(_ sender: NSMenuItem) {
        guard canActivate, let item, item.isFavorite else { return }
        currentConfiguration?()?.onMoveFavorite?(item.id, sender.tag)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard canActivate, let item, let configuration = currentConfiguration?() else { return }
        if item.isFavorite, configuration.onMoveFavorite != nil,
           let index = configuration.favoriteOrder.firstIndex(of: item.id) {
            for (label, offset) in [("上移收藏", -1), ("下移收藏", 1)] {
                let action = menu.addItem(withTitle: label, action: #selector(moveFavorite(_:)), keyEquivalent: "")
                action.target = self
                action.tag = offset
                action.isEnabled = configuration.favoriteOrder.indices.contains(index + offset)
            }
            menu.addItem(.separator())
        }
        let title = item.isFavorite ? "取消收藏" : "加入收藏"
        menu.addItem(withTitle: title, action: #selector(toggleFavorite(_:)), keyEquivalent: "").target = self
    }
}
