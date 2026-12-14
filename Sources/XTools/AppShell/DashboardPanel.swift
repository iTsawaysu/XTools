import AppKit

/// 工作台内的两类网格共用按最小列宽自适应的排布规则。返回下一行起点之前的内容下缘。
@MainActor
func layoutDashboardGrid(_ buttons: [DashboardButton], x: CGFloat, y: CGFloat, width: CGFloat,
                         minimum: CGFloat, height: CGFloat) -> CGFloat {
    let gap = ToolMetrics.Spacing.sm
    let columns = max(1, Int((width + gap) / (minimum + gap)))
    let cellWidth = max(0, (width + gap) / CGFloat(columns) - gap)
    for (index, button) in buttons.enumerated() {
        button.frame = NSRect(x: x + CGFloat(index % columns) * (cellWidth + gap),
                              y: y + CGFloat(index / columns) * (height + gap), width: cellWidth, height: height)
    }
    return buttons.last?.frame.maxY ?? y
}

final class DashboardPanel: ToolSurface {
    struct Item: Equatable {
        let tool: RegisteredTool
        let detail: String
    }

    private let recent: Bool
    private let title: NSTextField
    private let detail = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let toggle = DashboardButton("")
    private let empty = ToolSurface()
    private let icon = NSImageView()
    private let emptyTitle: NSTextField
    private let message: NSTextField
    private let browse: DashboardButton
    private var items: [Item] = []
    private var expanded = false
    private var cards: [DashboardButton] = []
    private var live = false
    private let routing: any DetailActionRouting
    var onResize: (() -> Void)?

    init(recent: Bool, routing: any DetailActionRouting) {
        self.recent = recent
        self.routing = routing
        title = .toolLabel(recent ? "最近使用" : "收藏", font: ToolFonts.sectionTitle)
        emptyTitle = .toolLabel(recent ? "暂无记录" : "暂无收藏", font: ToolFonts.bodyMedium())
        message = .toolLabel(recent ? "打开工具后会显示在这里。" : "在侧栏点星标收藏工具。",
                             font: ToolFonts.body, color: ToolPalette.textSecondary)
        browse = DashboardButton(recent ? "打开命令面板" : "浏览全部工具")
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.panel
        addSubview(title)
        addSubview(detail)
        addSubview(toggle)
        addSubview(empty)
        icon.image = NSImage(systemSymbolName: recent ? "clock" : "star", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.large, weight: .regular)
        icon.contentTintColor = ToolPalette.textTertiary
        icon.setAccessibilityElement(false)
        empty.addSubview(icon)
        empty.addSubview(emptyTitle)
        empty.addSubview(message)
        empty.addSubview(browse)
        toggle.onPress = { [weak self] _ in
            guard let self else { return }
            self.expanded.toggle()
            self.updateCards()
        }
        browse.onPress = { _ in routing.openCommandPalette() }
        updateCards()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ items: [Item]) {
        guard self.items != items else { return }
        self.items = items
        updateCards()
    }

    func setLive(_ enabled: Bool) {
        live = enabled
        toggle.setLive(enabled)
        browse.setLive(enabled)
        for card in cards { card.setLive(enabled) }
    }

    func animateEmptyState() {
        guard items.isEmpty else { return }
        dashboardArrival(empty, distance: ToolMotion.EmptyArrival.riseDistance)
    }

    private func updateCards() {
        detail.stringValue = recent ? "本机使用记录" : items.isEmpty ? "收藏工具" : "\(items.count) 个收藏"
        empty.isHidden = !items.isEmpty
        toggle.isHidden = items.isEmpty
        toggle.title = expanded ? "收起" : "查看全部 \(items.count) \(recent ? "条" : "个")"
        toggle.setAccessibilityLabel(toggle.title)
        let visible = items.prefix(expanded ? items.count : 4)
        // 常规刷新只更新相对时间和位置。保留仍在列表中的按钮与键盘焦点。
        let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.identifier, $0) })
        let section = recent ? "recent" : "favorite"
        let next = visible.map { item -> DashboardButton in
            let tool = item.tool
            let id = "dashboard.\(section).\(tool.id.rawValue)"
            let style = DashboardButton.Style.tool(symbol: tool.systemImage, detail: item.detail)
            let identifier = NSUserInterfaceItemIdentifier(id)
            if let card = byID[identifier] {
                card.style = style
                return card
            }
            let card = DashboardButton(tool.title, style: style, identifier: id, label: "打开\(tool.title)")
            card.identifier = identifier
            card.setLive(live)
            let toolID = tool.id
            card.onPress = { [routing] _ in routing.selectTool(toolID) }
            return card
        }
        if cards != next {
            cards = next
            // 保持子视图和辅助功能遍历顺序与收藏移动后的视觉顺序一致。
            subviews = [title as NSView, detail, toggle, empty] + cards
        }
        onResize?()
    }

    func place(x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let innerWidth = max(0, width - 28)
        let titleSize = title.toolFittingSize
        let headerHeight = max(titleSize.height, toggle.isHidden ? 0 : toggle.intrinsicContentSize.height)
        let center = 14 + headerHeight / 2
        let heading = titleSize
        title.frame = NSRect(x: 12, y: center - heading.height / 2, width: heading.width, height: heading.height)
        let size = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: width - 14 - size.width, y: center - size.height / 2, width: size.width, height: size.height)
        let right = toggle.isHidden ? width - 12 : toggle.frame.minX - 6
        let detailSize = detail.toolFittingSize
        let detailWidth = min(detailSize.width, max(0, right - title.frame.maxX - 8))
        detail.frame = NSRect(x: right - detailWidth, y: title.frame.minY + title.firstBaselineOffsetFromTop - detail.firstBaselineOffsetFromTop,
                              width: detailWidth, height: detailSize.height)
        let top = 14 + headerHeight + 12
        let bottom: CGFloat
        if cards.isEmpty {
            icon.frame = NSRect(x: innerWidth / 2 - 16, y: 12, width: 32, height: 32)
            var next: CGFloat = 52
            for control in [emptyTitle as NSView, message, browse] {
                let size = control.intrinsicContentSize
                control.frame = NSRect(x: (innerWidth - size.width) / 2, y: next, width: size.width, height: size.height)
                next = control.frame.maxY + (control === message ? 6 : 4)
            }
            empty.frame = NSRect(x: 14, y: top, width: innerWidth, height: browse.frame.maxY + 12)
            bottom = empty.frame.maxY
        } else {
            bottom = layoutDashboardGrid(cards, x: 14, y: top, width: innerWidth, minimum: 200,
                                         height: ToolMetrics.Workbench.toolCardHeight)
        }
        frame = NSRect(x: x, y: y, width: width, height: max(ToolMetrics.Workbench.panelMinHeight, bottom + 14))
        return frame.maxY
    }
}
