import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeToolPageTests {
    private func mount(
        _ id: ToolID, repository: ToolWorkspaceRepository, width: CGFloat = 740
    ) throws -> (NSWindow, ToolPageController) {
        let tool = try #require(ToolRegistry.default.tool(for: id))
        guard case .native(let make) = tool.pageFactory else {
            Issue.record("页面必须由原生控制器创建")
            throw CocoaError(.featureUnsupported)
        }
        let controller = make(repository)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 588),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 588)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 588))
        window.makeKeyAndOrderFront(nil)
        controller.reduceMotion = true
        controller.setEntryGeneration(1)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func textEditingRetainsExactBytesAndPrivateUndoThroughPageVisits() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: TextStatisticsWorkspaceModel.key)
        let (window, controller) = try mount(TextStatisticsWorkspaceModel.toolID, repository: repository)
        defer { window.orderOut(nil); window.contentViewController = nil }
        let editor = try #require(all(NSTextView.self, in: controller.view).first)
        let clear = try #require(all(NSButton.self, in: controller.view).first { $0.title == "清空" })
        try await waitUntil { window.firstResponder === editor }
        #expect(!clear.isEnabled)
        #expect(editor.usesFindBar)
        #expect(editor.undoManager !== window.undoManager)
        editor.insertText("é", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { model.stats.bytes == 2 && clear.isEnabled }
        editor.insertText("e\u{301}", replacementRange: NSRange(location: 0, length: 1))
        try await waitUntil { model.stats.bytes == 3 }
        #expect(model.text.utf8.elementsEqual("e\u{301}".utf8))
        #expect(all(NSTextField.self, in: controller.view).contains { $0.stringValue == "3" })
        controller.setEntryGeneration(0)
        try await waitUntil { window.firstResponder !== editor }
        #expect(!editor.isEditable)
        #expect(clear.toolTip == nil)
        #expect(clear.sendAction(clear.action, to: clear.target))
        #expect(model.text.utf8.elementsEqual("e\u{301}".utf8))
        controller.setEntryGeneration(2)
        try await waitUntil { window.firstResponder === editor }
        #expect(editor.isEditable)
        #expect(editor.string.utf8.elementsEqual(model.text.utf8))
        let (other, next) = try mount(TextStatisticsWorkspaceModel.toolID, repository: repository, width: 980)
        defer { other.orderOut(nil); other.contentViewController = nil }
        let second = try #require(all(NSTextView.self, in: next.view).first)
        #expect(second.string.utf8.elementsEqual("e\u{301}".utf8))
        #expect(second.undoManager !== editor.undoManager)
        #expect(clear.sendAction(clear.action, to: clear.target))
        #expect(editor.string.isEmpty && second.string.isEmpty)
        #expect(!clear.isEnabled)
        #expect(model.stats == .zero)
        #expect(editor.undoManager?.canUndo == false)
    }

    @Test func textEditorLeavesMarkedCompositionIntactDuringExternalUpdate() throws {
        let repository = ToolWorkspaceRepository()
        let (window, controller) = try mount(TextStatisticsWorkspaceModel.toolID, repository: repository)
        defer { window.orderOut(nil); window.contentViewController = nil }
        let editor = try #require(all(NSTextView.self, in: controller.view).first)
        window.makeFirstResponder(editor)
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: 0, length: 0))
        try #require(editor.hasMarkedText())
        repository.model(for: TextStatisticsWorkspaceModel.key).text = "外部更新"
        #expect(editor.hasMarkedText())
        #expect(editor.string == "pin")
        editor.unmarkText()
    }

    @Test func statusSearchFiltersCopiesAndRestoresWithoutTouchingGlobalClipboard() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: HTTPStatusToolWorkspaceModel.key)
        let (window, controller) = try mount(HTTPStatusToolWorkspaceModel.toolID, repository: repository)
        defer { window.orderOut(nil); window.contentViewController = nil }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.pasteboard = pasteboard
        let search = try #require(controller.initialFocus as? NSTextField)
        try await waitUntil { search.currentEditor() != nil }
        let table = try #require(all(NSTableView.self, in: controller.view).first)
        #expect(table.numberOfRows == HTTPStatusCatalog.entries.count)
        #expect(table.enclosingScrollView?.hasVerticalScroller == true)
        #expect(table.frame.height > table.visibleRect.height)
        let category = try #require(all(NSButton.self, in: controller.view).first { $0.title == "4xx 客户端错误" })
        #expect(category.sendAction(category.action, to: category.target))
        #expect(model.category == category.title)
        #expect(table.numberOfRows == HTTPStatusCatalog.entries.filter { $0.family == 4 }.count)
        window.makeFirstResponder(search)
        let editor = try #require(search.currentEditor() as? NSTextView)
        #expect(editor.allowsUndo)
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
        #expect(!editor.isAutomaticTextReplacementEnabled)
        #expect(!editor.isAutomaticDashSubstitutionEnabled)
        editor.insertText("404", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { model.query == "404" }
        // 410 Gone 的说明同样提到了 404，搜索按完整描述匹配。
        try #require(table.numberOfRows == 2)
        let matches = try (0..<2).map { row in
            let view = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
            return try #require(all(NSButton.self, in: view).first?.accessibilityLabel())
        }
        #expect(matches == ["复制 404 状态码", "复制 410 状态码"])
        let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let button = try #require(all(NSButton.self, in: cell).first { $0.accessibilityLabel() == "复制 404 状态码" })
        let entry = try #require(HTTPStatusCatalog.entries.first { $0.code == 404 })
        #expect(button.sendAction(button.action, to: button.target))
        #expect(pasteboard.string(forType: .string) == "404 \(entry.name) \(entry.meaning)\n\(entry.detail)")
        #expect(button.accessibilityLabel() == "已复制")
        let clear = try #require(all(NSButton.self, in: controller.view).first { $0.title == "清空状态码搜索" })
        let allCodes = try #require(all(NSButton.self, in: controller.view).first { $0.title == "全部" })
        #expect(clear.toolTip == "清空状态码搜索")
        #expect(category.toolTip == nil)
        controller.setEntryGeneration(0)
        #expect(search.currentEditor() == nil)
        #expect(!search.isEditable)
        #expect(clear.toolTip == nil && button.toolTip == nil)
        pasteboard.clearContents()
        #expect(button.sendAction(button.action, to: button.target))
        #expect(pasteboard.string(forType: .string) == nil)
        #expect(allCodes.sendAction(allCodes.action, to: allCodes.target))
        #expect(clear.sendAction(clear.action, to: clear.target))
        #expect(model.category == category.title && model.query == "404")
        #expect(search.currentEditor() == nil)
        controller.setEntryGeneration(2)
        try await waitUntil { search.currentEditor() != nil }
        #expect(search.stringValue == "404")
        #expect(search.currentEditor()?.selectedRange == NSRange(location: 3, length: 0))
        #expect(clear.toolTip == "清空状态码搜索")
        search.currentEditor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(search.currentEditor() == nil)
        model.query = "不存在的状态码"
        #expect(table.numberOfRows == 0)
        #expect(all(NSTextField.self, in: controller.view).contains {
            $0.stringValue == "没有匹配的状态码" && !$0.isHiddenOrHasHiddenAncestor
        })
        #expect(clear.sendAction(clear.action, to: clear.target))
        #expect(search.stringValue.isEmpty && model.query.isEmpty)
        #expect(model.category == category.title)
        #expect(table.numberOfRows > 0)
    }
}
