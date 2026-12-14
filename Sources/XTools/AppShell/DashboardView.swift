import AppKit
import Combine

/// 工作台的滚动位置、最近和收藏展开状态跟随页面实例，停靠时暂停刷新和交互。
final class DashboardContentView: ToolSurface {
    private typealias Metrics = ToolMetrics.Workbench
    private let store: ToolLaunchHistoryStore
    private let registry: ToolRegistry
    private let favorites: FavoritesStore
    private let routing: any DetailActionRouting
    private let knownToolIDs: Set<ToolID>
    private let scroll = NSScrollView()
    private let document = ToolSurface()
    private let header = ToolSurface()
    private let title = NSTextField.toolLabel("工作台", font: .systemFont(ofSize: 20, weight: .semibold))
    private let subtitle = NSTextField.toolLabel("搜索、最近与收藏——任何工具两步内到达。",
                                               font: ToolFonts.bodyLarge, color: ToolPalette.textSecondary)
    private let lock = NSImageView()
    private let privacy = NSTextField.toolLabel("内容只在当前页面处理", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let divider = ToolSurface()
    private let search = DashboardButton("搜索工具或命令…", style: .search, identifier: "dashboard.search",
                                         label: "搜索工具、命令或操作", hint: "打开命令面板（⌘K）")
    private let recent: DashboardPanel
    private let favoritesPanel: DashboardPanel
    private let categoryTitle = NSTextField.toolLabel("分类", font: ToolFonts.bodyLarge(weight: .semibold))
    private let categoryCount: NSTextField
    private let categories: [DashboardButton]
    private let suggestionBar = SmartPasteSuggestionView(floating: false)
    private var observation: AnyCancellable?
    private var live = false
    private var reduceMotion = false
    private var awaitingArrival = false
    private(set) var categoryPopover: NSPopover?
    private weak var categoryAnchor: DashboardButton?

    init(store: ToolLaunchHistoryStore, registry: ToolRegistry, favorites: FavoritesStore, routing: any DetailActionRouting) {
        self.store = store
        self.registry = registry
        self.favorites = favorites
        self.routing = routing
        let groups = registry.categoryGroups()
        knownToolIDs = Set(groups.flatMap { $0.tools.map(\.id) })
        categoryCount = .toolLabel("\(groups.count) 个分类 · \(knownToolIDs.count) 个工具",
                                   font: ToolFonts.caption(), color: ToolPalette.textTertiary)
        categories = groups.map { group in
            let category = group.category
            return DashboardButton(category.title, style: .category(category, count: group.tools.count),
                                   identifier: "dashboard.category.\(category.id.rawValue)",
                                   label: "打开\(category.title)分类")
        }
        recent = DashboardPanel(recent: true, routing: routing)
        favoritesPanel = DashboardPanel(recent: false, routing: routing)
        super.init(frame: .zero)

        fill = ToolPalette.workspaceBackground
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        addSubview(scroll)
        lock.image = NSImage(systemSymbolName: "lock", accessibilityDescription: nil)
        lock.symbolConfiguration = .init(pointSize: ToolFonts.caption().pointSize, weight: .regular)
        lock.contentTintColor = ToolPalette.textTertiary
        lock.setAccessibilityElement(false)
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        divider.setAccessibilityElement(false)
        for view in [title as NSView, subtitle, lock, privacy, divider] { header.addSubview(view) }
        for view in [header as NSView, search, suggestionBar, recent, favoritesPanel, categoryTitle, categoryCount] {
            document.addSubview(view)
        }

        suggestionBar.isHidden = true
        search.setAccessibilityHelp("打开命令面板，快捷键 Command-K")
        search.onPress = { _ in routing.openCommandPalette() }
        for panel in [recent, favoritesPanel] {
            panel.onResize = { [weak self] in self?.needsLayout = true }
        }
        for (button, group) in zip(categories, groups) {
            button.setAccessibilityHelp("打开该分类的工具列表")
            button.onPress = { [weak self] button in self?.showCategory(group, from: button) }
            document.addSubview(button)
        }
        // objectWillChange 先于属性写入发出，等主循环收到最终值再投影。
        observation = store.objectWillChange.merge(with: favorites.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadLists() }
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(suggestion: SmartPasteMonitor.Suggestion?,
                onOpen: ((SmartPasteMonitor.Suggestion) -> Void)?,
                onDismiss: (() -> Void)?,
                live: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if let suggestion {
            suggestionBar.update(suggestion, onOpen: { onOpen?(suggestion) }, onDismiss: { onDismiss?() })
        }
        if suggestionBar.isHidden != (suggestion == nil) {
            suggestionBar.isHidden = suggestion == nil
            needsLayout = true
        }
        setLive(live)
    }

    func setLive(_ enabled: Bool) {
        let entering = enabled && !live
        live = enabled
        setAccessibilityHidden(!enabled)
        search.setLive(enabled)
        suggestionBar.setLive(enabled && !suggestionBar.isHidden)
        for button in categories { button.setLive(enabled) }
        for panel in [recent, favoritesPanel] { panel.setLive(enabled) }
        if entering {
            reloadLists()
            awaitingArrival = !reduceMotion
            needsLayout = true
        } else if !enabled {
            categoryPopover?.close()
            categoryPopover = nil
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
                window?.makeFirstResponder(nil)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        live ? super.hitTest(point) : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            categoryPopover?.close()
            categoryPopover = nil
        }
    }

    private func reloadLists() {
        guard live else { return }
        let now = Date()
        recent.update(store.recentTools(knownToolIDs: knownToolIDs).compactMap { item in
            guard let tool = registry.tool(for: item.toolID) else { return nil }
            let category = registry.categoryTitle(for: tool.categoryID) ?? tool.categoryID.rawValue
            return DashboardPanel.Item(tool: tool, detail: "\(category) · \(Self.relativeTime(item.lastOpenedAt, now: now))")
        })
        favoritesPanel.update(registry.tools(for: favorites.favoriteIDs).map {
            DashboardPanel.Item(tool: $0, detail: registry.categoryTitle(for: $0.categoryID) ?? $0.categoryID.rawValue)
        })
    }

    private static func relativeTime(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
        return "\(Int(seconds / 86400)) 天前"
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        guard bounds.width > 0 else { return }
        // 常驻系统滚动条会占用内容宽度。以实际的 clip 宽度计算网格列数。
        layoutDocument(width: scroll.contentSize.width)
        if document.frame.width != scroll.contentSize.width {
            layoutDocument(width: scroll.contentSize.width)
        }
        if awaitingArrival, live, window != nil {
            awaitingArrival = false
            if !reduceMotion {
                dashboardArrival(header, distance: ToolMotion.Distance.headerRise)
                recent.animateEmptyState()
                favoritesPanel.animateEmptyState()
            }
        }
    }

    private func layoutDocument(width viewport: CGFloat) {
        let width = min(Metrics.mainMaxWidth, max(0, viewport - 2 * Metrics.horizontalInset))
        let x = (viewport - width) / 2
        let titleSize = title.toolFittingSize
        let subtitleSize = subtitle.toolFittingSize
        let titleHeight = titleSize.height
        let subtitleHeight = subtitleSize.height
        let headerHeight = titleHeight + 6 + subtitleHeight + 18
        header.frame = NSRect(x: x, y: Metrics.topInset, width: width, height: headerHeight)
        title.frame = NSRect(x: -2, y: 0, width: titleSize.width, height: titleHeight)
        subtitle.frame = NSRect(x: -2, y: titleHeight + 6, width: width + 4, height: subtitleHeight)
        let privacySize = privacy.toolFittingSize
        privacy.frame = NSRect(x: width - privacySize.width + 2, y: 0, width: privacySize.width, height: privacySize.height)
        lock.frame = NSRect(x: privacy.frame.minX - 18, y: 0, width: 12, height: privacySize.height)
        divider.frame = NSRect(x: 0, y: headerHeight - 0.5, width: width, height: 0.5)
        search.frame = NSRect(x: x, y: header.frame.maxY + Metrics.sectionGap, width: width, height: Metrics.searchHeroHeight)
        var y = search.frame.maxY
        if !suggestionBar.isHidden {
            suggestionBar.frame = NSRect(x: x, y: y + 10, width: width, height: suggestionBar.intrinsicContentSize.height)
            y = suggestionBar.frame.maxY
        }
        y += Metrics.sectionGap
        let panelWidth = max(0, (width - 16) / 2)
        let left = recent.place(x: x, y: y, width: panelWidth)
        let right = favoritesPanel.place(x: x + panelWidth + 16, y: y, width: panelWidth)
        y = max(left, right) + 24
        let heading = categoryTitle.toolFittingSize
        let count = categoryCount.toolFittingSize
        categoryTitle.frame = NSRect(x: x - 2, y: y, width: heading.width, height: heading.height)
        categoryCount.frame = NSRect(x: x + width - count.width + 2,
                                     y: y + categoryTitle.firstBaselineOffsetFromTop - categoryCount.firstBaselineOffsetFromTop,
                                     width: count.width, height: count.height)
        let bottom = layoutDashboardGrid(categories, x: x, y: categoryTitle.frame.maxY + 10, width: width,
                                         minimum: 150, height: Metrics.categoryChipHeight)
        document.setFrameSize(NSSize(width: viewport, height: max(scroll.contentSize.height, bottom + ToolMetrics.Spacing.page)))
    }

    private func showCategory(_ group: ToolRegistryCategoryGroup, from button: DashboardButton) {
        guard live else { return }
        if let active = categoryPopover, active.isShown {
            active.close()
            if categoryAnchor === button { return }
        }
        let popup = NSPopover()
        popup.behavior = .transient
        popup.animates = !reduceMotion
        let list = ToolSurface()
        for (index, tool) in group.tools.enumerated() {
            let item = DashboardButton(tool.title, style: .quiet(symbol: tool.systemImage), hint: "打开\(tool.title)")
            item.setLive(true)
            item.frame = NSRect(x: 0, y: CGFloat(index) * 32, width: 232, height: 28)
            let id = tool.id
            item.onPress = { [weak self, weak popup] _ in
                guard let self, let popup, self.live, self.categoryPopover === popup, popup.isShown else { return }
                popup.close()
                self.routing.selectTool(id)
            }
            list.addSubview(item)
        }
        let listHeight = max(0, CGFloat(group.tools.count) * 32 - 4)
        list.frame = NSRect(x: 0, y: 0, width: 232, height: listHeight)
        let body = ToolSurface(frame: NSRect(x: 0, y: 0, width: 260, height: 56 + min(320, listHeight)))
        body.fill = ToolPalette.panelBackground
        let label = NSTextField.toolLabel(group.category.title, font: ToolFonts.sectionTitle)
        label.frame = NSRect(x: 12, y: 14, width: 152, height: 18)
        let count = NSTextField.toolLabel("\(group.tools.count) 个工具", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
        count.alignment = .right
        count.frame = NSRect(x: 166, y: 17, width: 82, height: 16)
        let scroller = NSScrollView(frame: NSRect(x: 14, y: 42, width: 232, height: min(320, listHeight)))
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = list
        body.addSubview(label)
        body.addSubview(count)
        body.addSubview(scroller)
        let controller = NSViewController()
        controller.view = body
        popup.contentViewController = controller
        popup.contentSize = body.frame.size
        categoryPopover = popup
        categoryAnchor = button
        popup.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
}

@MainActor
func dashboardArrival(_ view: NSView, distance: CGFloat) {
    view.wantsLayer = true
    let motion = ToolMotion.AppKitPreset.pageEnter
    let arrival = CAAnimationGroup()
    arrival.duration = motion.duration
    arrival.timingFunction = motion.timingFunction
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = arrival.duration
    let rise = CABasicAnimation(keyPath: "transform.translation.y")
    rise.fromValue = view.layer?.isGeometryFlipped == true ? distance : -distance
    rise.toValue = 0
    rise.duration = arrival.duration
    arrival.animations = [fade, rise]
    view.layer?.add(arrival, forKey: "dashboard.arrival")
}
