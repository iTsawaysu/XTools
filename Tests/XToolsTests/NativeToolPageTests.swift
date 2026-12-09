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
}
