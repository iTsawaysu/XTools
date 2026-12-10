import AppKit
import Testing
@testable import XTools

@MainActor
@Suite(.serialized)
struct DashboardContentTests {
    private final class Actions: DetailActionRouting {
        var selected: [ToolID] = []
        var searches = 0
        func selectTool(_ id: ToolID) { selected.append(id) }
        func openCommandPalette() { searches += 1 }
        func selectCategory(_ id: ToolCategoryID) { Issue.record("分类应该先弹出工具列表") }
    }

    private func buttons(in root: NSView) -> [NSButton] {
        if root.isHidden { return [] }
        if let button = root as? NSButton { return [button] }
        return root.subviews.flatMap { buttons(in: $0) }
    }

    private func awaitUpdate(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    @Test func dashboardExpandsReflowsAndRetainsScrollOnReturn() async throws {
        let domain = "DashboardContentTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let favorites = FavoritesStore(defaults: defaults)
        let history = ToolLaunchHistoryStore(defaults: nil)
        let actions = Actions()
        let registry = ToolRegistry.default
        let ids = Array(registry.categoryGroups().flatMap { $0.tools.map(\.id) }.prefix(7))
        let dashboard = DashboardContentView(store: history, registry: registry, favorites: favorites, routing: actions)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 588),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            defaults.removePersistentDomain(forName: domain)
        }
        dashboard.update(suggestion: nil, onOpen: nil, onDismiss: nil, live: true, reduceMotion: true)
        window.contentView = dashboard
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        func named(_ label: String) -> NSButton? {
            buttons(in: dashboard).first { $0.accessibilityLabel() == label }
        }
        func group(_ key: String) -> [NSButton] {
            buttons(in: dashboard).filter { $0.accessibilityIdentifier().hasPrefix("dashboard.\(key).") }
        }
        let recentEmpty = try #require(named("打开命令面板"))
        let favoriteEmpty = try #require(named("浏览全部工具"))
        let search = try #require(named("搜索工具、命令或操作"))
        #expect(search.accessibilityRole() == .button)
        #expect(search.accessibilityIdentifier() == "dashboard.search")
        #expect(recentEmpty.accessibilityPerformPress())
        #expect(favoriteEmpty.accessibilityPerformPress())
        #expect(search.accessibilityPerformPress())
        #expect(actions.searches == 3)
        let now = Date()
        for (index, id) in ids.enumerated() {
            history.recordLaunch(toolID: id, at: now.addingTimeInterval(-Double(index)))
            favorites.toggle(id)
        }
        try await awaitUpdate { group("recent").count == 4 && group("favorite").count == 4 }
        window.layoutIfNeeded()
        let first = try #require(group("recent").first)
        #expect(first.accessibilityRole() == .button)
        let toggle = try #require(named("查看全部 7 条"))
        #expect(toggle.accessibilityPerformPress())
        window.layoutIfNeeded()
        #expect(group("recent").count == 7 && group("favorite").count == 4)
        #expect(group("recent").first === first)
        #expect(group("recent")[1].frame.minY > first.frame.maxY)
        let scroll = try #require(first.enclosingScrollView)
        let document = try #require(scroll.documentView)
        #expect(document.frame.height > scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 90))
        let offset = scroll.contentView.bounds.minY
        try #require(offset > 0)
        dashboard.setLive(false)
        #expect(!first.accessibilityPerformPress())
        #expect(!search.isEnabled && search.toolTip == nil)
        #expect(dashboard.hitTest(NSPoint(x: 20, y: 20)) == nil)
        #expect(actions.selected.isEmpty)
        dashboard.setLive(true)
        window.layoutIfNeeded()
        #expect(scroll.contentView.bounds.minY == offset)
        #expect(group("recent").count == 7)
        #expect(first.accessibilityPerformPress())
        #expect(actions.selected == [ids[0]])
        window.setContentSize(NSSize(width: 980, height: 748))
        window.layoutIfNeeded()
        #expect(group("recent")[1].frame.minY == first.frame.minY)
        #expect(group("recent")[1].frame.minX > first.frame.maxX)
        let collapse = try #require(named("收起"))
        #expect(collapse.accessibilityPerformPress())
        window.layoutIfNeeded()
        #expect(group("recent").count == 4)
        #expect(group("category").count == registry.categoryGroups().count)
        #expect(group("category").allSatisfy { $0.frame.width >= 150 })
        #expect(favorites.move(ids[1], by: -1))
        try await awaitUpdate {
            window.layoutIfNeeded()
            guard let moved = group("favorite").first else { return false }
            return moved.accessibilityIdentifier() == "dashboard.favorite.\(ids[1].rawValue)"
                && moved.frame.minX == 14 && moved.frame.minY == first.frame.minY
        }
    }

    @Test func categoryOpensAListAndParkingClosesIt() throws {
        let domain = "DashboardCategories.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let actions = Actions()
        let registry = ToolRegistry.default
        let dashboard = DashboardContentView(store: ToolLaunchHistoryStore(defaults: nil), registry: registry,
                                             favorites: FavoritesStore(defaults: defaults), routing: actions)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 748),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            dashboard.setLive(false)
            window.close()
            defaults.removePersistentDomain(forName: domain)
        }
        dashboard.update(suggestion: nil, onOpen: nil, onDismiss: nil, live: true, reduceMotion: true)
        window.contentView = dashboard
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        let group = try #require(registry.categoryGroups().first)
        let button = try #require(buttons(in: dashboard).first {
            $0.accessibilityIdentifier() == "dashboard.category.\(group.category.id.rawValue)"
        })
        try #require(button.accessibilityPerformPress())
        #expect(actions.selected.isEmpty)
        let panel = try #require(dashboard.categoryPopover)
        try #require(panel.isShown)
        let list = try #require(panel.contentViewController?.view)
        let entries = buttons(in: list).compactMap { $0 as? DashboardButton }
        #expect(entries.map(\.title) == group.tools.map(\.title))
        let first = try #require(entries.first)
        #expect(first.accessibilityPerformPress())
        #expect(!panel.isShown)
        #expect(actions.selected == [group.tools[0].id])
        try #require(button.accessibilityPerformPress())
        let second = try #require(dashboard.categoryPopover)
        #expect(second.isShown)
        dashboard.setLive(false)
        #expect(!second.isShown)
        #expect(dashboard.categoryPopover == nil)
        #expect(!button.accessibilityPerformPress())
        #expect(actions.selected.count == 1)
    }

    @Test func overlayPausesAndRetiringAnOldHintCannotDismissANewOne() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let floating = SmartPasteSuggestionView(floating: true, lifetime: .milliseconds(150))
        let inline = SmartPasteSuggestionView(floating: false, lifetime: .milliseconds(150))
        let monitor = SmartPasteMonitor()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try #require(pasteboard.setString("<note><to>a</to></note>", forType: .string))
        monitor.refresh(registry: .default, pasteboard: pasteboard)
        let xml = try #require(monitor.suggestion)
        var dismissed: [String] = []
        for (index, view) in [floating, inline].enumerated() {
            window.contentView?.addSubview(view)
            view.update(xml, onOpen: {}, onDismiss: { dismissed.append(index == 0 ? "floating" : "inline") })
            view.frame = NSRect(x: 0, y: index * 50, width: 600, height: 44)
        }
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        floating.mouseEntered(with: event)
        try await Task.sleep(for: .milliseconds(250))
        #expect(dismissed.isEmpty)
        floating.mouseExited(with: event)
        try await awaitUpdate { dismissed == ["floating"] }
        floating.update(xml, onOpen: {}, onDismiss: { dismissed.append("retired") })
        floating.setLive(false)
        let replacement = SmartPasteSuggestionView(floating: true, lifetime: .milliseconds(150))
        window.contentView?.addSubview(replacement)
        replacement.update(xml, onOpen: {}, onDismiss: { dismissed.append("replacement") })
        replacement.mouseEntered(with: event)
        try await Task.sleep(for: .milliseconds(250))
        #expect(dismissed == ["floating"])
        replacement.mouseExited(with: event)
        try await awaitUpdate { dismissed == ["floating", "replacement"] }
        let dismiss = try #require(buttons(in: inline).first { $0.accessibilityLabel() == "忽略这个建议" })
        #expect(dismiss.sendAction(dismiss.action, to: dismiss.target))
        #expect(dismissed == ["floating", "replacement", "inline"])
    }
}
