import AppKit

/// 保留按钮的键盘、辅助功能与按下反馈，图标和标题按侧栏的固定列对齐。
final class SidebarLabelButton: NSButton {
    enum Position { case header, tool, dashboard, footer }
    private let position: Position
    private let disclosure: NSImageView?
    private var expanded: Bool?
    private var favoriteSection = false
    private var selected = false
    private var hovered = false
    private var iconName = ""
    override var isFlipped: Bool { true }

    init(_ position: Position) {
        self.position = position
        disclosure = position == .header ? NSImageView() : nil
        super.init(frame: .zero)
        // 自绘按钮由视图本身发布中文标签，避免 NSButtonCell 只报告图标名称。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        if let disclosure {
            disclosure.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            disclosure.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.micro, weight: .bold)
            disclosure.frame = NSRect(x: 8, y: (SidebarMetrics.groupHeaderHeight - 12) / 2, width: 10, height: 12)
            disclosure.setAccessibilityElement(false)
            addSubview(disclosure)
        }
        if position == .footer || position == .dashboard {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                           owner: self, userInfo: nil))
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
        disclosure?.contentTintColor = foreground
        if position == .footer || position == .dashboard {
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
        }
        needsDisplay = true
    }

    func configure(_ name: String, icon: String, selected: Bool = false, label: String? = nil) {
        if title != name { title = name }
        if icon != iconName {
            iconName = icon
            image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        self.selected = selected
        setAccessibilityLabel(label ?? name)
        needsDisplay = true
    }

    func configureHeader(expanded: Bool, favoriteSection: Bool, animated: Bool) {
        self.favoriteSection = favoriteSection
        let shouldAnimate = animated && self.expanded != nil && self.expanded != expanded
        self.expanded = expanded
        guard let disclosure else { return }
        disclosure.contentTintColor = foreground
        // 按钮坐标向下为正，右箭头沿正角度旋转后指向展开的内容。
        let rotation: CGFloat = expanded ? 90 : 0
        if shouldAnimate {
            ToolMotion.AppKitPreset.accordion.animate { disclosure.animator().frameCenterRotation = rotation }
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

    override func draw(_ dirtyRect: NSRect) {
        let radius = SidebarMetrics.rowCornerRadius
        if isHighlighted || ((position == .footer || position == .dashboard) && hovered) || (position == .dashboard && selected) {
            let fill = (position == .dashboard && selected) ? ToolPalette.selectionFill : ToolPalette.hoverFill
            (isHighlighted ? ToolPalette.activeFill : fill).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let color = foreground
        var iconColor = color
        var size = ToolMetrics.IconSize.medium
        var weight = NSFont.Weight.regular
        var textFont = ToolFonts.label
        var left: CGFloat
        var iconWidth = SidebarMetrics.iconSize
        var spacing: CGFloat = 8
        var right = bounds.width
        var minScale: CGFloat = 1
        switch position {
        case .header:
            left = 26
            right -= 8
            weight = .medium
            if !selected { textFont = ToolFonts.compactBody }
        case .tool:
            left = SidebarMetrics.toolRowHorizontalPadding + SidebarMetrics.toolRowHierarchyIndent
            iconWidth = 18
            size = ToolMetrics.IconSize.large
            iconColor = selected ? ToolPalette.textPrimary : ToolPalette.textSecondary
            textFont = ToolFonts.bodyLarge(weight: selected ? .medium : .regular)
            minScale = 0.72
        case .dashboard:
            left = SidebarMetrics.toolRowHorizontalPadding
            spacing = 9
            size = ToolMetrics.IconSize.small
            weight = selected ? .semibold : .medium
            right -= left + 33 + spacing
            AppKitKeycap.draw("⌘0", in: NSRect(x: right + spacing, y: bounds.midY - 9, width: 33, height: 18))
        case .footer:
            iconWidth = 15
            minScale = 0.85
            let textWidth = (title as NSString).size(withAttributes: [.font: textFont]).width
            left = max(0, (bounds.width - iconWidth - spacing - textWidth) / 2)
        }
        let symbol = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(.init(paletteColors: [iconColor]))
        if let image = image?.withSymbolConfiguration(symbol) {
            let origin = NSPoint(x: left + (iconWidth - image.size.width) / 2, y: bounds.midY - image.size.height / 2)
            image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        }
        left += iconWidth + spacing
        let width = right - left
        guard width > 0 else { return }
        let text = title as NSString
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.allowsDefaultTighteningForTruncation = true
        var attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: color, .paragraphStyle: style]
        if position == .header { attributes[.kern] = 0.2 }
        let textWidth = text.size(withAttributes: attributes).width
        if minScale < 1, textWidth > width {
            attributes[.font] = NSFontManager.shared.convert(textFont, toSize: textFont.pointSize * max(minScale, width / textWidth))
        }
        let height = ceil(text.size(withAttributes: attributes).height)
        text.draw(in: NSRect(x: left, y: bounds.midY - height / 2, width: width, height: height), withAttributes: attributes)
    }
}

/// 导航与收藏是两个独立的原生按钮。轨道继续负责整行命中和展开过渡。
final class SidebarNavigationRow: NSView, NSMenuDelegate {
    let primary: SidebarLabelButton
    let favorite: TitlebarButton?
    private let hover = ToolSurface()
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
        setAccessibilityElement(false)
        hover.fill = ToolPalette.hoverFill
        hover.radius = SidebarMetrics.rowCornerRadius
        hover.strokeWidth = 0
        hover.alphaValue = 0
        hover.setAccessibilityElement(false)
        addSubview(hover)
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

    override func layout() {
        super.layout()
        hover.frame = bounds
        let trailing = favorite == nil ? 0 : 24 + SidebarMetrics.toolRowHorizontalPadding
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
        if animated {
            ToolMotion.AppKitPreset.controlFeedback.animate { hover.animator().alphaValue = value ? 1 : 0 }
        } else { hover.alphaValue = value ? 1 : 0 }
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
        // 行按钮的动作可以绕过列表的 mouseDown。保留键盘已聚焦的按钮，退出原编辑器。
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
