import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeTextResultPageTests {
    private func mount(
        _ id: ToolID, repository: ToolWorkspaceRepository, board: NSPasteboard
    ) throws -> (NSWindow, ToolPageController, ToolPageView, NSTextView) {
        let tool = try #require(ToolRegistry.default.tool(for: id))
        guard case .native(let build) = tool.pageFactory else {
            Issue.record("工具应使用 AppKit 控制器")
            throw CocoaError(.featureUnsupported)
        }
        let page = build(repository)
        page.pasteboard = board
        page.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        page.view.layoutSubtreeIfNeeded()
        let root = try #require(page.view as? ToolPageView)
        let editor = try #require(all(ToolTextEditor.self, in: root).first?.textView)
        return (window, page, root, editor)
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    private func press(_ button: NSButton) {
        #expect(button.sendAction(button.action, to: button.target))
    }

    @Test func caseResultsUseExactInputAndOnlyThePageScrolls() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: CaseConverterToolWorkspaceModel.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let (window, page, root, editor) = try mount(
            CaseConverterToolWorkspaceModel.toolID, repository: repository, board: board
        )
        defer { window.orderOut(nil); window.contentViewController = nil }
        let deadline = ContinuousClock.now + .seconds(3)
        while window.firstResponder !== editor, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(window.firstResponder === editor)
        let copy = try #require(all(NSButton.self, in: root).first { $0.title == "全部复制" })
        let clear = try #require(all(NSButton.self, in: root).first { $0.title == "清空" })
        #expect(!copy.isEnabled && !clear.isEnabled)
        let sample = "e\u{301} HTTPServer_123 中文"
        try #require(board.setString(sample, forType: .string))
        try #require(editor.readSelection(from: board, type: .string))
        #expect(model.text.utf8.elementsEqual(sample.utf8))
        try #require(model.styles.count == 8)
        let expected = CaseConversion.styles(sample).map(\.value).joined(separator: "\n")
        press(copy)
        let combined = try #require(board.string(forType: .string))
        #expect(combined.utf8.elementsEqual(expected.utf8))
        let snake = try #require(all(NSButton.self, in: root).first { $0.accessibilityIdentifier() == "result.copy.snake_case" })
        press(snake)
        #expect(board.string(forType: .string) == model.styles[2].value)
        let count = board.changeCount
        page.setEntryGeneration(0)
        press(copy)
        press(clear)
        #expect(!editor.isEditable && board.changeCount == count)
        #expect(model.text.utf8.elementsEqual(sample.utf8))
        page.setEntryGeneration(2)
        let document = try #require(root.scrollView?.documentView)
        root.layoutSubtreeIfNeeded()
        let previousHeight = document.frame.height
        model.text = String(repeating: "Ab", count: 800)
        root.layoutSubtreeIfNeeded()
        #expect(document.frame.height > previousHeight + 500)
        #expect(document.frame.height > root.bounds.height)
        #expect(editor.enclosingScrollView?.hasVerticalScroller == false)
        let value = try #require(all(NSTextField.self, in: root).first { $0.stringValue == model.styles[0].value })
        #expect(value.isSelectable && value.frame.height > 36)
        press(clear)
        #expect(model.styles.isEmpty && editor.string.isEmpty)
        #expect(!copy.isEnabled && !clear.isEnabled)
    }

    @Test func userAgentInvalidInputUnknownProductsAndRevisitStayConsistent() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: UserAgentToolWorkspaceModel.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let (window, page, root, editor) = try mount(
            UserAgentToolWorkspaceModel.toolID, repository: repository, board: board
        )
        defer { window.orderOut(nil); window.contentViewController = nil }
        let clear = try #require(all(NSButton.self, in: root).first { $0.title == "清空" })
        #expect(page.initialFocus == nil && !clear.isEnabled)
        let input = try #require(all(ToolPanelView.self, in: root).first { $0.titleLabel.stringValue == "输入" })
        let normalHeight = input.frame.height
        #expect(all(ToolInputDiagnostic.self, in: input).isEmpty)
        try #require(window.makeFirstResponder(editor))
        editor.insertText("Tool/1.0\nOther/2.0", replacementRange: NSRange(location: 0, length: 0))
        #expect(model.result == nil)
        #expect(model.error == UserAgentParser.ValidationIssue.containsControlCharacter.errorDescription)
        #expect(all(NSTextField.self, in: root).contains { $0.stringValue == "无法解析此 User-Agent" })
        root.layoutSubtreeIfNeeded()
        let banner = try #require(all(ToolInputDiagnostic.self, in: input).first)
        let box = try #require(all(ToolTextEditor.self, in: input).first)
        #expect(input.frame.height == normalHeight + ToolInputDiagnostic.height)
        #expect(input.strokeWidth == 1 && input.stroke == ToolPalette.error.withAlphaComponent(0.55))
        #expect(banner.frame.maxY == box.frame.minY)
        #expect(all(NSTextField.self, in: banner).contains { $0.stringValue == model.error })
        let detail = try #require(all(ToolActionButton.self, in: banner).first {
            $0.accessibilityLabel() == "查看诊断详情"
        })
        let existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        try #require(detail.accessibilityPerformPress())
        func diagnosticCopy() -> ToolActionButton? {
            for popup in NSApp.windows where popup.isVisible && !existing.contains(ObjectIdentifier(popup)) {
                guard let content = popup.contentView else { continue }
                if let copy = all(ToolActionButton.self, in: content).first(where: { $0.title == "复制诊断" }) {
                    return copy
                }
            }
            return nil
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while diagnosticCopy() == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let copyDiagnostic = try #require(diagnosticCopy())
        try #require(copyDiagnostic.accessibilityPerformPress())
        let copied = try #require(board.string(forType: .string))
        #expect(copied == UserAgentParser.ValidationIssue.containsControlCharacter.errorDescription)
        model.input = "Unrecognized/1"
        root.layoutSubtreeIfNeeded()
        #expect(all(ToolInputDiagnostic.self, in: input).isEmpty)
        #expect(input.strokeWidth == 0.5 && input.stroke == .clear)
        #expect(input.frame.height == normalHeight)
        #expect(!detail.accessibilityPerformPress())
        #expect(model.error == nil && model.browser == "(未知)")
        model.input = "Mozilla/5.0 (Windows NT 10.0) Chrome/123.4"
        let rows = all(NSButton.self, in: root).filter { $0.accessibilityIdentifier().hasPrefix("result.copy.") }
        try #require(rows.count == 5)
        let browser = try #require(rows.first { $0.accessibilityIdentifier() == "result.copy.浏览器" })
        press(browser)
        #expect(board.string(forType: .string) == "Google Chrome")
        #expect(model.result?.osVersion == "10")
        page.setEntryGeneration(0)
        #expect(!editor.isEditable && window.firstResponder !== editor)
        let count = board.changeCount
        press(browser)
        press(clear)
        #expect(board.changeCount == count && model.browser == "Google Chrome")
        page.setEntryGeneration(2)
        #expect(editor.isEditable && editor.string == model.input)
        press(clear)
        #expect(!model.hasAnyContent && editor.string.isEmpty && !clear.isEnabled)
        #expect(all(NSTextField.self, in: root).contains { $0.stringValue == IndexEmptyStateCopy.noParsedResult })
    }
}
