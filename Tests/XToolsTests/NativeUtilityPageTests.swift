import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeUtilityPageTests {
    private func mount(_ page: ToolPageController, board: NSPasteboard) -> NSWindow {
        page.pasteboard = board
        page.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 560)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.view.layoutSubtreeIfNeeded()
        return window
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    @Test func deviceReadsOnlyAfterActivationAndCopiesOnlyOnRequest() async throws {
        let notifications = NotificationCenter()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let initial = board.changeCount
        var reads = 0
        let page = DeviceInfoPageController(notifications: notifications) {
            reads += 1
            return Self.snapshot(reads)
        }
        let window = mount(page, board: board)
        defer { window.orderOut(nil); window.contentViewController = nil }
        let root = try #require(page.view as? ToolPageView)
        let copy = try #require(all(ToolActionButton.self, in: root).first { $0.title == "复制全部" })
        let refresh = try #require(all(ToolActionButton.self, in: root).first { $0.accessibilityLabel() == "刷新设备信息" })
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await Task.yield()
        #expect(reads == 0 && !copy.isEnabled)
        #expect(all(NSTextField.self, in: root).contains { $0.stringValue == "加载设备信息中…" })
        page.setEntryGeneration(1)
        try await waitUntil { copy.isEnabled }
        root.layoutSubtreeIfNeeded()
        #expect(reads == 1 && board.changeCount == initial)
        let list = try #require(all(NSScrollView.self, in: root).first { $0.documentView is ToolSurface })
        let document = try #require(list.documentView)
        #expect(root.scrollView == nil && document.frame.height > list.contentSize.height)
        let row = try #require(all(ToolActionButton.self, in: root).first { $0.accessibilityIdentifier() == "result.copy.设备名称" })
        try #require(row.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "测试设备 1")
        try #require(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == DeviceInformationProjection.copySummary(from: Self.snapshot(1)))
        try #require(refresh.accessibilityPerformPress())
        try await waitUntil { reads == 2 }
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await waitUntil { reads == 3 }
        try #require(row.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "测试设备 3")
        let previous = board.changeCount
        page.setEntryGeneration(0)
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(!refresh.accessibilityPerformPress() && !copy.accessibilityPerformPress())
        await Task.yield()
        #expect(reads == 3 && board.changeCount == previous)
        page.setEntryGeneration(2)
        try await waitUntil { reads == 4 }
        try #require(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == DeviceInformationProjection.copySummary(from: Self.snapshot(4)))
    }

    private static func snapshot(_ number: Int) -> DeviceInformationSnapshot {
        DeviceInformationSnapshot(
            operatingSystemVersion: "macOS 15.0", architecture: "arm64", machineModel: nil, cpuName: nil,
            deviceName: "测试设备 \(number)", hostName: nil, timeZoneIdentifier: "UTC", processorCount: 4,
            physicalMemory: 1_073_741_824, systemUptime: 120, localNetworkAddress: nil, displays: []
        )
    }

    @Test func emojiFiltersAndCopiesRenderedToneThenRestoresSymbolSections() async throws {
        let suite = "NativeUtilityPageTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: EmojiToolWorkspaceModel.key)
        let tool = try #require(ToolRegistry.default.tool(for: EmojiToolWorkspaceModel.toolID))
        let make = tool.pageFactory
        let page = try #require(make(repository) as? EmojiPageController)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let window = mount(page, board: board)
        defer { window.orderOut(nil); window.contentViewController = nil }
        page.setEntryGeneration(1)
        let root = try #require(page.view as? ToolPageView)
        let search = try #require(all(ToolSearchView.self, in: root).first?.field)
        let grid = try #require(all(IndexEmojiCollectionView.self, in: root).first)
        let canvas = try #require(grid.documentView as? IndexEmojiCollectionDocumentView)
        let special = try #require(all(ToolActionButton.self, in: root).first { $0.title == EmojiCatalog.specialSymbolGroupName })
        let tone = try #require(all(ToolActionButton.self, in: root).first { $0.title == EmojiCatalog.skinTones[3].label })
        let clear = try #require(all(ToolActionButton.self, in: root).first { $0.title == "清空 Emoji 搜索" })
        #expect(page.initialFocus == nil && root.scrollView == nil)
        #expect(search.frame.width == 360 && clear.isHidden)
        #expect(canvas.subviews.isEmpty)
        try #require(special.accessibilityPerformPress())
        root.layoutSubtreeIfNeeded()
        let sectionCount = canvas.sectionCount
        #expect(sectionCount > 1 && special.state == .on && tone.isHiddenOrHasHiddenAncestor)
        #expect(model.category == EmojiCatalog.specialSymbolGroupName)
        let filteredHeight = grid.frame.height
        try #require(window.makeFirstResponder(search))
        let editor = try #require(search.currentEditor() as? NSTextView)
        editor.insertText("e", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { model.query == "e" }
        root.layoutSubtreeIfNeeded()
        #expect(grid.frame.height > filteredHeight && special.isHidden)
        #expect(canvas.sectionCount == 1 && canvas.itemCount(inSection: 0) == 200)
        #expect(canvas.visibleIndexPaths().count < 200)
        #expect(all(NSTextField.self, in: root).contains { !$0.isHidden && $0.stringValue == "仅展示前 200 个结果" })
        model.query = "zzzzzzzzzzz"
        #expect(grid.isHidden && tone.isHiddenOrHasHiddenAncestor)
        #expect(all(NSTextField.self, in: root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == "没有匹配的 Emoji 或符号" })
        model.query = "👋"
        root.layoutSubtreeIfNeeded()
        try #require(tone.accessibilityPerformPress())
        #expect(tone.state == .on && model.toneIndex == 3)
        try await waitUntil(timeout: .seconds(5)) {
            root.layoutSubtreeIfNeeded()
            return (canvas.accessibilityChildren() as? [IndexEmojiCanvasCellAccessibilityElement])?.contains { $0.glyph == "👋🏽" } == true
        }
        let glyph = try #require((canvas.accessibilityChildren() as? [IndexEmojiCanvasCellAccessibilityElement])?.first { $0.glyph == "👋🏽" })
        let cellRect = try #require(canvas.frameForItem(at: glyph.indexPath))
        #expect(!cellRect.isEmpty && canvas.subviews.isEmpty)
        #expect(canvas.helpText(at: glyph.indexPath)?.contains("U+1F3FD") == true)
        try #require(glyph.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "👋🏽")
        let count = board.changeCount
        page.setEntryGeneration(0)
        root.layoutSubtreeIfNeeded()
        #expect(!search.isEditable && clear.toolTip == nil)
        #expect(canvas.helpText(at: glyph.indexPath) == nil)
        #expect(!clear.accessibilityPerformPress())
        #expect(!glyph.accessibilityPerformPress())
        #expect(board.changeCount == count && model.query == "👋")
        page.setEntryGeneration(2)
        root.layoutSubtreeIfNeeded()
        let restoredGlyph = try #require((canvas.accessibilityChildren() as? [IndexEmojiCanvasCellAccessibilityElement])?.first { $0.glyph == "👋🏽" })
        #expect(canvas.helpText(at: restoredGlyph.indexPath)?.contains("U+1F3FD") == true)
        try #require(restoredGlyph.accessibilityPerformPress())
        #expect(board.changeCount > count && board.string(forType: .string) == "👋🏽")
        try #require(clear.accessibilityPerformPress())
        root.layoutSubtreeIfNeeded()
        #expect(search.stringValue.isEmpty && model.query.isEmpty)
        #expect(canvas.sectionCount == sectionCount && !special.isHidden)
        #expect(special.state == .on && tone.isHiddenOrHasHiddenAncestor)
        let restored = ToolWorkspaceRepository(defaults: defaults).model(for: EmojiToolWorkspaceModel.key)
        #expect(restored.toneIndex == 3 && restored.query.isEmpty)
    }
}
