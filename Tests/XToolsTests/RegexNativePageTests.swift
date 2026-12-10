import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct RegexNativePageTests {
    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    @Test func presetsFlagsAndCopyUseTheLiveReportAndRestoreAfterEviction() async throws {
        let workspace = RegexToolWorkspaceModel()
        let page = RegexPageController(workspace: workspace)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        page.pasteboard = board
        page.reduceMotion = true
        let rect = NSRect(x: 0, y: 0, width: 1030, height: 660)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = rect
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        defer {
            page.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
        }
        page.view.layoutSubtreeIfNeeded()
        let menus = all(RegexOptionsMenu.self, in: page.view)
        let presets = try #require(menus.first { $0.accessibilityLabel()?.hasPrefix("正则预设") == true })
        let flags = try #require(menus.first { $0.accessibilityLabel()?.hasPrefix("正则标志") == true })
        let buttons = all(ToolActionButton.self, in: page.view)
        let clear = try #require(buttons.first { $0.title == "清空工作区" })
        let copy = try #require(buttons.first { $0.title == "复制匹配结果" })
        let editor = try #require(all(ToolTextEditor.self, in: page.view).first?.textView)
        let pattern = try #require(all(ToolInputView.self, in: page.view).first?.field)
        #expect(!copy.isEnabled && !clear.isEnabled)
        #expect(presets.itemArray.dropFirst().map(\.title) == RegexMatcher.presets.map(\.title))
        let preset = try #require(RegexMatcher.presets.first)
        try #require(presets.menu).performActionForItem(at: 1)
        try await waitUntil(timeout: .seconds(4)) {
            workspace.execution.state.result?.report != nil && copy.isEnabled
        }
        #expect(RegexWorkspaceInput(workspace: workspace) == RegexWorkspaceInput(preset: preset))
        #expect(editor.string == preset.exampleText)
        #expect(pattern.stringValue == preset.pattern)
        #expect(presets.itemArray[1].state == .on)
        try #require(copy.accessibilityPerformPress())
        let report = try #require(workspace.execution.state.result?.report)
        let summary = RegexMatcher.summaryText(for: report)
        try await waitUntil(timeout: .seconds(3)) { board.string(forType: .string) == summary }
        try #require(clear.accessibilityPerformPress())
        #expect(editor.string.isEmpty && pattern.stringValue.isEmpty && workspace.flags == "g")
        #expect(!clear.isEnabled && !copy.isEnabled)

        try #require(window.makeFirstResponder(pattern))
        let fieldEditor = try #require(pattern.currentEditor() as? NSTextView)
        fieldEditor.insertText("abc", replacementRange: fieldEditor.selectedRange())
        try #require(window.makeFirstResponder(editor))
        editor.insertText("AbC abc", replacementRange: editor.selectedRange())
        try await waitUntil(timeout: .seconds(4)) {
            workspace.execution.state.result?.report.matches.map(\.value) == ["abc"] && copy.isEnabled
        }
        try #require(flags.menu).performActionForItem(at: 2)
        try await waitUntil(timeout: .seconds(4)) {
            workspace.flags == "gi" && workspace.execution.state.result?.report.matches.count == 2 && copy.isEnabled
        }
        #expect(flags.itemArray[1].state == .on && flags.itemArray[2].state == .on)
        #expect(flags.itemArray[3].state == .off)
        page.setEntryGeneration(0)
        #expect(!copy.accessibilityPerformPress() && !clear.accessibilityPerformPress())
        #expect(!pattern.isEditable && !editor.isEditable && !presets.isEnabled && !flags.isEnabled)
        workspace.evictHeavyPayloads()
        #expect(workspace.execution.state == .idle)
        page.setEntryGeneration(2)
        try await waitUntil(timeout: .seconds(4)) {
            workspace.execution.state.result?.report.matches.count == 2 && copy.isEnabled
        }
        #expect(editor.string == "AbC abc")
        #expect(pattern.stringValue == "abc")
        let panels = all(ToolPanelView.self, in: page.view)
        try #require(panels.count == 2)
        #expect(panels[0].frame.maxX < panels[1].frame.minX)
        window.setContentSize(NSSize(width: 650, height: 640))
        page.view.layoutSubtreeIfNeeded()
        #expect(panels[0].frame.maxY < panels[1].frame.minY)
        #expect(editor.enclosingScrollView?.hasVerticalScroller == true)
        #expect(all(ToolTextEditor.self, in: page.view).first?.textView === editor)
    }

    @Test func editingWhileSummaryIsPendingCannotCopyASupersededReport() async throws {
        let workspace = RegexToolWorkspaceModel()
        workspace.pattern = "(?<word>abc)"
        workspace.text = "abc"
        let page = RegexPageController(workspace: workspace)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("未触发复制", forType: .string)
        page.pasteboard = board
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        window.orderFront(nil)
        page.setEntryGeneration(1)
        defer { page.setEntryGeneration(0); window.close() }
        let copy = try #require(all(ToolActionButton.self, in: page.view).first { $0.title == "复制匹配结果" })
        try await waitUntil(timeout: .seconds(4)) { copy.isEnabled }
        try #require(copy.accessibilityPerformPress())
        workspace.pattern = "("
        try await waitUntil(timeout: .seconds(4)) {
            workspace.execution.state.error != nil && !copy.isEnabled
        }
        let banner = try #require(all(IndexDiagnosticBanner.self, in: page.view).first)
        #expect(!banner.isHidden && !copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "未触发复制")
        #expect(copy.accessibilityLabel() == "复制匹配结果")
        workspace.pattern = "abc"
        try await waitUntil(timeout: .seconds(4)) { copy.isEnabled && banner.isHidden }
        #expect(workspace.execution.state.result?.report.matches.count == 1)
    }
}
