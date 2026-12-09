import AppKit

struct SidebarNavigationListConfiguration {
    let entries: [SidebarNavigationEntry]
    let selectedToolID: ToolID?
    let selectedSection: ToolNavigationSection?
    let favoriteOrder: [ToolID]
    let isSearchActive: Bool
    let reduceMotion: Bool
    let colorScheme: AppThemePreference
    let onSelectTool: (ToolID) -> Void
    let onToggleFavorite: (ToolID) -> Void
    let onToggleSection: (ToolNavigationSection) -> Void
    var onToggleSectionExclusive: ((ToolNavigationSection) -> Void)? = nil
    var onMoveFavorite: ((ToolID, Int) -> Void)? = nil
}

final class SidebarContentView: NSView {
    let search = SidebarSearchTextField()
    let list = SidebarNavigationListCoordinator()
    private let scrollView: NSScrollView
    private let dashboard = SidebarLabelButton(.dashboard)
    private let settings = SidebarLabelButton(.footer)
    private let themeButton = SidebarLabelButton(.footer)
    private let brand = NSTextField(labelWithString: "")
    private let empty = ToolSurface()
    private var theme: AppThemePreference = .system
    var onDashboard: (() -> Void)?
    var onPreferences: (() -> Void)?
    var onSelectTheme: ((AppThemePreference) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        scrollView = list.makeScrollView()
        super.init(frame: frame)
        setAccessibilityElement(false)
        let name = NSMutableAttributedString(string: "~/devtools", attributes: [
            .font: ToolFonts.brandMark, .foregroundColor: ToolPalette.accent
        ])
        name.addAttribute(.foregroundColor, value: ToolPalette.textTertiary, range: NSRange(location: 0, length: 2))
        brand.attributedStringValue = name
        addSubview(brand)
        addSubview(search)
        dashboard.setAccessibilityIdentifier("sidebar.dashboard")
        dashboard.target = self
        dashboard.action = #selector(openDashboard)
        addSubview(dashboard)
        addSubview(scrollView)
        themeButton.target = self
        themeButton.action = #selector(openThemeMenu)
        addSubview(themeButton)
        settings.configure("设置", icon: "gearshape")
        settings.target = self
        settings.action = #selector(openSettings)
        addSubview(settings)
        empty.fill = ToolPalette.panelBackground
        empty.stroke = ToolPalette.border
        empty.radius = ToolMetrics.CornerRadius.field
        empty.isHidden = true
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.medium, weight: .medium)
        icon.contentTintColor = ToolPalette.textTertiary
        icon.setAccessibilityElement(false)
        icon.frame = NSRect(x: 0, y: 18, width: 0, height: 15)
        icon.autoresizingMask = .width
        empty.addSubview(icon)
        let label = NSTextField.toolLabel("没有匹配的工具", font: ToolFonts.label, color: ToolPalette.textSecondary)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 39, width: 0, height: 17)
        label.autoresizingMask = .width
        empty.addSubview(label)
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var headerHeight: CGFloat {
        SidebarMetrics.titlebarHeight + SidebarMetrics.searchTopPadding
            + SidebarMetrics.searchSurfaceHeight + SidebarMetrics.searchBottomPadding
    }

    private var footerOrigin: CGFloat { bounds.height - 46.5 }

    override func layout() {
        super.layout()
        let width = bounds.width
        let brandHeight = brand.intrinsicContentSize.height
        brand.frame = NSRect(x: SidebarMetrics.brandHorizontalPadding + 28,
                             y: (SidebarMetrics.titlebarHeight - brandHeight) / 2,
                             width: max(0, width - 56), height: brandHeight)
        let searchInset = SidebarMetrics.searchHorizontalPadding
        search.frame = NSRect(x: searchInset, y: SidebarMetrics.titlebarHeight + SidebarMetrics.searchTopPadding,
                              width: max(0, width - searchInset * 2), height: SidebarMetrics.searchSurfaceHeight)
        let inset = SidebarMetrics.toolRowHorizontalPadding
        dashboard.frame = NSRect(x: inset, y: headerHeight + 8, width: max(0, width - inset * 2),
                                 height: SidebarMetrics.expandedRowHeight)
        let listY = dashboard.frame.maxY + 4
        scrollView.frame = NSRect(x: 0, y: listY, width: width, height: max(0, footerOrigin - listY))
        empty.frame = NSRect(x: 12, y: listY + 12, width: max(0, width - 24), height: 72)
        let buttonWidth = max(0, (width - 26) / 2)
        themeButton.frame = NSRect(x: 10, y: footerOrigin + 8.5, width: buttonWidth, height: 30)
        settings.frame = NSRect(x: themeButton.frame.maxX + 6, y: themeButton.frame.minY, width: buttonWidth, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        ToolPalette.border.setFill()
        NSRect(x: 0, y: headerHeight - 0.5, width: bounds.width, height: 0.5).fill()
        NSRect(x: 0, y: footerOrigin, width: bounds.width, height: 0.5).fill()
        NSRect(x: bounds.width - 0.5, y: 0, width: 0.5, height: bounds.height).fill()
        let mark = NSRect(x: SidebarMetrics.brandHorizontalPadding, y: (SidebarMetrics.titlebarHeight - 22) / 2,
                          width: 22, height: 22)
        let radius = ToolMetrics.CornerRadius.nestedControl
        ToolPalette.accent.setFill()
        NSBezierPath(roundedRect: mark, xRadius: radius, yRadius: radius).fill()
        let symbol = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.small, weight: .bold)
            .applying(.init(paletteColors: [ToolPalette.onAccent]))
        if let image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(symbol) {
            let origin = NSPoint(x: mark.midX - image.size.width / 2, y: mark.midY - image.size.height / 2)
            image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    func update(_ configuration: SidebarNavigationListConfiguration, theme: AppThemePreference, enabled: Bool) {
        self.theme = theme
        if !enabled, let window, let responder = window.firstResponder as? NSView,
           responder === search.field.currentEditor() || responder.isDescendant(of: self) {
            window.makeFirstResponder(nil)
        }
        search.setEnabled(enabled)
        for button in [settings, dashboard, themeButton] { button.isEnabled = enabled }
        list.documentView.isKeyboardNavigationEnabled = enabled
        setAccessibilityHidden(!enabled)
        dashboard.configure("工作台", icon: "square.grid.3x3", selected: configuration.selectedToolID == nil)
        themeButton.configure(theme.title, icon: theme.icon, label: "主题，当前\(theme.menuTitle)")
        empty.isHidden = !configuration.isSearchActive || !configuration.entries.isEmpty
        list.update(scrollView: scrollView, configuration: configuration)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        list.documentView.isKeyboardNavigationEnabled ? super.hitTest(point) : nil
    }

    @objc private func openDashboard() { onDashboard?() }
    @objc private func openSettings() { onPreferences?() }

    @objc private func openThemeMenu() {
        let menu = NSMenu()
        for option in AppThemePreference.allCases {
            let item = menu.addItem(withTitle: option.menuTitle, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == theme ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: themeButton.frame.minX, y: themeButton.frame.maxY), in: self)
    }

    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preference = AppThemePreference(rawValue: raw) else { return }
        onSelectTheme?(preference)
    }
}
