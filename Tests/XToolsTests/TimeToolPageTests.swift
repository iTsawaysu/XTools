import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct TimeToolPageTests {
    private func mount(_ controller: ToolPageController) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.reduceMotion = true
        controller.view.frame = frame
        window.contentViewController = controller
        window.setContentSize(frame.size)
        window.makeKeyAndOrderFront(nil)
        controller.setEntryGeneration(1)
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    @Test func chronometerRetainsElapsedTimeAndScrollsOnlyTheRecords() async throws {
        let workspace = ChronometerToolWorkspaceModel()
        var now: TimeInterval = 10
        let controller = ChronometerPageController(workspace: workspace, now: { now })
        let window = mount(controller)
        defer { window.close() }
        let page = try #require(controller.view as? ToolPageView)
        let outer = try #require(page.scrollView)
        let buttons = descendants(ToolActionButton.self, in: page)
        let toggle = try #require(buttons.first { $0.title == "开始" })
        let lap = try #require(buttons.first { $0.title == "计次" })
        let reset = try #require(buttons.first { $0.title == "重置" })
        let value = try #require(descendants(NSTextField.self, in: page).first { $0.accessibilityLabel() == "已用时间" })
        let empty = try #require(descendants(NSTextField.self, in: page).first { $0.stringValue == IndexEmptyStateCopy.noRecords })
        let table = try #require(descendants(NSTableView.self, in: page).first)
        #expect(value.stringValue == "00:00.00" && !empty.isHidden)
        #expect(!lap.accessibilityPerformPress() && !reset.accessibilityPerformPress())
        #expect(toggle.accessibilityPerformPress())
        #expect(toggle.title == "暂停" && toggle.accessibilityHelp() == "暂停计时" && lap.isEnabled && !reset.isEnabled)
        now = 12.25
        try await waitUntil(timeout: .seconds(3)) { value.stringValue == "00:02.25" }
        #expect(lap.accessibilityPerformPress())
        now = 15
        #expect(lap.accessibilityPerformPress())
        #expect(toggle.accessibilityPerformPress())
        #expect(!lap.isEnabled && reset.isEnabled && toggle.title == "继续")
        #expect(table.numberOfRows == 2 && empty.isHidden)
        let newest = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let labels = descendants(NSTextField.self, in: newest).map(\.stringValue)
        #expect(labels.contains("#2") && labels.contains("本次 00:02.75 · 累计 00:05.00"))
        now = 30
        #expect(toggle.accessibilityPerformPress())
        controller.setEntryGeneration(0)
        now = 3626.25
        try await Task.sleep(for: .milliseconds(80))
        #expect(value.stringValue == "00:05.00" && workspace.chronometer.isRunning)
        #expect(!toggle.accessibilityPerformPress() && !lap.accessibilityPerformPress())
        controller.setEntryGeneration(2)
        #expect(value.stringValue == "1:00:01.25")
        #expect(lap.accessibilityPerformPress())
        #expect(workspace.chronometer.laps.first == ChronometerLap(interval: 3596.25, split: 3601.25))
        #expect(toggle.accessibilityPerformPress())
        let many = (1...150).reversed().map { ChronometerLap(interval: 1, split: Double($0)) }
        workspace.chronometer = ChronometerState(accumulated: 150, laps: many)
        page.layoutSubtreeIfNeeded()
        let inner = try #require(table.enclosingScrollView)
        #expect(inner !== outer && table.numberOfRows == 150)
        #expect(table.rect(ofRow: 149).maxY > inner.contentSize.height)
        table.scrollRowToVisible(149)
        #expect(table.visibleRect.intersects(table.rect(ofRow: 149)))
        #expect(outer.contentView.bounds.origin.y == 0)
        #expect(reset.accessibilityPerformPress())
        #expect(workspace.chronometer == ChronometerState())
        #expect(!reset.isEnabled && !lap.isEnabled && toggle.title == "开始")
        #expect(table.numberOfRows == 0 && !empty.isHidden)
    }

    @Test func timezoneCardsFollowDSTAndPersistFavoritesAndDisclosure() async throws {
        let suite = "TimezonePages.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let formatter = ISO8601DateFormatter()
        var instant = try #require(formatter.date(from: "2026-03-08T06:59:59Z"))
        TimezoneViewerDisclosureExpansionStore(defaults: defaults).toggle("favorites")
        let controller = TimezoneViewerPageController(defaults: defaults, now: { instant })
        let window = mount(controller)
        defer { window.close() }
        let page = try #require(controller.view as? ToolPageView)
        let scroll = try #require(descendants(NSScrollView.self, in: page).first)
        #expect(page.scrollView == nil)
        #expect((scroll.documentView?.frame.height ?? 0) > scroll.contentSize.height)
        func button(_ label: String) -> NSButton? {
            descendants(NSButton.self, in: page).first { $0.accessibilityLabel() == label }
        }
        func city(_ name: String) -> [String] {
            let labels = descendants(NSTextField.self, in: page)
            guard let card = labels.first(where: { $0.stringValue.contains(name) })?.superview else { return [] }
            return descendants(NSTextField.self, in: card).map(\.stringValue)
        }
        #expect(city("纽约").contains("01:59:59") && city("纽约").contains("UTC-5"))
        let originalStar = try #require(button("收藏 UTC+8"))
        instant = instant.addingTimeInterval(1)
        try await waitUntil(timeout: .seconds(4)) { city("纽约").contains("03:00:00") }
        #expect(city("纽约").contains("UTC-4"))
        #expect(!originalStar.accessibilityPerformPress())
        let star = try #require(button("收藏 UTC+8"))
        #expect(star.accessibilityPerformPress())
        let expected: Set<String> = ["Asia/Shanghai", "Asia/Hong_Kong", "Asia/Singapore"]
        #expect(TimezoneViewerFavoriteStore(defaults: defaults).favoriteKeys == expected)
        #expect(TimezoneViewerDisclosureExpansionStore(defaults: defaults).isExpanded("favorites"))
        let remove = try #require(button("取消收藏 UTC+8"))
        #expect(remove.isAccessibilitySelected())
        let tokyo = try #require(button("收藏 UTC+9"))
        #expect(window.exposesToAccessibility(tokyo))
        let fold = try #require(button("折叠亚洲"))
        #expect(fold.accessibilityPerformPress())
        #expect(button("展开亚洲") != nil)
        #expect(!window.exposesToAccessibility(tokyo))
        #expect(!TimezoneViewerDisclosureExpansionStore(defaults: defaults).isExpanded("region.亚洲"))
        controller.setEntryGeneration(0)
        #expect(!remove.accessibilityPerformPress() && !fold.accessibilityPerformPress())
        let parked = city("纽约")
        instant = try #require(formatter.date(from: "2026-03-08T16:00:00Z"))
        try await Task.sleep(for: .milliseconds(1100))
        #expect(city("纽约") == parked)
        controller.setEntryGeneration(2)
        #expect(city("纽约").contains("12:00:00"))
        let expand = try #require(button("展开亚洲"))
        #expect(expand.accessibilityPerformPress())
        #expect(city("东京").contains("2026-03-09 星期一"))
        let restoredTokyo = try #require(button("收藏 UTC+9"))
        #expect(window.exposesToAccessibility(restoredTokyo))
        let restore = try #require(button("取消收藏 UTC+8"))
        #expect(restore.accessibilityPerformPress())
        #expect(TimezoneViewerFavoriteStore(defaults: defaults).favoriteKeys.isEmpty)
        #expect(button("折叠收藏") == nil && button("收藏 UTC+8") != nil)
    }
}
