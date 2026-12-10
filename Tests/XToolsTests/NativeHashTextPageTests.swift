import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeHashTextPageTests {
    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    @Test func viewportManualDigestProgressAndClearFollowTheCurrentInput() async throws {
        let suite = "NativeHash.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = HashTextToolWorkspaceModel(
            preferences: ToolPreferenceStore(defaults: defaults),
            digestOperation: { bytes, cancelled in try? HashDigestPipeline.compute(bytes, shouldCancel: cancelled) },
            debounce: .seconds(10), realtimeUTF8ByteLimit: 4
        )
        let page = HashTextPageController(workspace: model)
        page.pasteboard = board
        page.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        defer {
            page.setEntryGeneration(0)
            window.orderOut(nil)
            window.contentViewController = nil
        }
        page.view.layoutSubtreeIfNeeded()
        func action(_ name: String) throws -> ToolActionButton {
            try #require(all(ToolActionButton.self, in: page.view).first { $0.accessibilityLabel() == name })
        }
        let editor = try #require(all(ToolTextEditor.self, in: page.view).first)
        let root = try #require(page.view as? ToolPageView)
        let scroll = try #require(root.scrollView)
        let copy = try action("全部复制")
        let run = try action("计算摘要")
        let clear = try action("清空")
        #expect(!copy.isEnabled && !clear.isEnabled && run.isHidden)
        #expect(editor.textView.textLayoutManager != nil)
        #expect(editor.textView.enclosingScrollView?.hasVerticalScroller == true)
        #expect((104...148).contains(editor.frame.height))
        try #require(window.makeFirstResponder(editor.textView))
        editor.textView.insertText("abcd", replacementRange: NSRange(location: 0, length: 0))
        #expect(run.isHidden && model.isComputing && !model.usesExplicitComputation)
        let spinners = all(NSProgressIndicator.self, in: page.view)
        #expect(spinners.filter { !$0.isHidden }.count == 1)

        editor.textView.insertText("哈希", replacementRange: NSRange(location: 0, length: 4))
        #expect(model.usesExplicitComputation && !model.isComputing && model.digests.isEmpty)
        #expect(!run.isHidden && run.isEnabled && spinners.allSatisfy(\.isHidden))
        try #require(run.accessibilityPerformPress())
        #expect(model.isComputing && run.title == "计算中" && !run.isEnabled && !copy.isEnabled)
        #expect(spinners.filter { !$0.isHidden }.count == 1)
        try await waitUntil { model.digests.count == 8 && !model.isComputing }
        page.view.layoutSubtreeIfNeeded()
        #expect(run.title == "重新计算" && run.isEnabled && copy.isEnabled)
        #expect(all(ToolResultLabel.self, in: page.view).count == 8)
        #expect(all(NSTextField.self, in: page.view).filter { $0.stringValue == "仅兼容" }.count == 2)
        let document = try #require(scroll.documentView)
        let oldHeight = document.frame.height
        let binary = try action("Binary")
        try #require(binary.accessibilityPerformPress())
        page.view.layoutSubtreeIfNeeded()
        #expect(document.frame.height > oldHeight && document.frame.height > scroll.bounds.height)
        let row = try #require(all(ToolActionButton.self, in: page.view).first {
            $0.accessibilityIdentifier() == "result.copy.sha256"
        })
        try #require(row.accessibilityPerformPress())
        let first = try #require(model.digests.first)
        #expect(board.string(forType: .string) == DigestEncoding.format(first.bytes, mode: .binary))
        page.setEntryGeneration(0)
        #expect(!row.accessibilityPerformPress() && !run.accessibilityPerformPress() && !editor.textView.isEditable)
        page.setEntryGeneration(2)
        #expect(editor.textView.string == "哈希" && editor.textView.textLayoutManager != nil)
        try #require(run.accessibilityPerformPress())
        try #require(clear.accessibilityPerformPress())
        #expect(model.input.isEmpty && model.digests.isEmpty && !model.isComputing)
        #expect(!copy.isEnabled && !clear.isEnabled && run.isHidden && spinners.allSatisfy(\.isHidden))
        #expect(editor.textView.string.isEmpty && all(ToolResultLabel.self, in: page.view).isEmpty)
        #expect(!row.accessibilityPerformPress())
    }
}
