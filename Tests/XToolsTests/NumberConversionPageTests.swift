import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NumberConversionPageTests {
    private func mount(_ id: ToolID, in repository: ToolWorkspaceRepository) throws -> (NSWindow, ToolPageController) {
        let tool = try #require(ToolRegistry.default.tool(for: id))
        guard case .native(let make) = tool.pageFactory else {
            Issue.record("数值转换工具必须注册原生页面")
            throw CocoaError(.featureUnsupported)
        }
        let controller = make(repository)
        controller.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = frame
        window.contentViewController = controller
        window.setContentSize(frame.size)
        window.makeKeyAndOrderFront(nil)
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

    @Test func integerRowsWrapLongValuesCopyAndInvalidateParkedActions() async throws {
        let suite = "NumbersBase.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: IntegerBaseToolWorkspaceModel.key)
        model.base = "16"
        let (window, controller) = try mount(IntegerBaseToolWorkspaceModel.toolID, in: repository)
        controller.pasteboard = board
        defer { window.close() }
        let page = try #require(controller.view as? ToolPageView)
        let scroll = try #require(page.scrollView)
        let input = try #require(controller.initialFocus as? NSTextField)
        try await waitUntil { input.currentEditor() != nil && scroll.hasVerticalScroller }
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.insertText("-FF", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { model.conversions?.decimal == "-255" }
        let rows = all(NumberConversionValue.self, in: page)
        try #require(rows.count == 4)
        #expect(rows.map { $0.value.stringValue } == ["-11111111", "-377", "-255", "-FF"])
        let copy = try #require(all(ToolActionButton.self, in: rows[2]).first)
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "-255")
        #expect(copy.accessibilityLabel() == "已复制")
        model.input = "非法"
        page.layoutSubtreeIfNeeded()
        #expect(model.error == IntegerBaseConverter.ValidationIssue.invalidDigit(base: 16).errorDescription)
        #expect(rows.allSatisfy { $0.isHidden })
        #expect(!copy.accessibilityPerformPress())
        model.input = String(repeating: "F", count: 128)
        page.layoutSubtreeIfNeeded()
        #expect(rows[0].value.stringValue == String(repeating: "1", count: 512))
        let height = rows[0].frame.height
        #expect(height > 80)
        window.setContentSize(NSSize(width: 1200, height: 588))
        page.layoutSubtreeIfNeeded()
        #expect(rows[0].frame.height < height)
        let clear = try #require(all(ToolActionButton.self, in: page).first { $0.title == "清空" })
        board.clearContents()
        controller.setEntryGeneration(0)
        #expect(rows.allSatisfy { !$0.value.isSelectable })
        #expect(!scroll.hasVerticalScroller && !input.isEditable)
        #expect(!copy.accessibilityPerformPress() && !clear.accessibilityPerformPress())
        #expect(board.string(forType: .string) == nil && model.input.count == 128)
        controller.setEntryGeneration(2)
        #expect(rows.allSatisfy { $0.value.isSelectable })
        try await waitUntil { input.currentEditor() != nil && scroll.hasVerticalScroller }
        #expect(input.currentEditor()?.selectedRange == NSRange(location: 128, length: 0))
        #expect(clear.accessibilityPerformPress())
        #expect(model.input.isEmpty && model.error == nil && model.conversions == nil)
        #expect(!clear.isEnabled)
    }

    @Test func romanBackfillsOnlyValidOutputsAndUppercasesRetainedInput() async throws {
        let suite = "NumbersRoman.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: RomanNumeralToolWorkspaceModel.key)
        let (window, controller) = try mount(RomanNumeralToolWorkspaceModel.toolID, in: repository)
        controller.pasteboard = board
        defer { window.close() }
        let field = try #require(controller.initialFocus as? NSTextField)
        try await waitUntil { field.currentEditor() != nil }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("2024", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { model.output == "MMXXIV" }
        let value = try #require(all(NumberConversionValue.self, in: controller.view).first)
        let copy = try #require(all(ToolActionButton.self, in: value).first)
        #expect(value.value.stringValue == "MMXXIV")
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "MMXXIV")
        let buttons = all(ToolActionButton.self, in: controller.view)
        let toArabic = try #require(buttons.first { $0.title == "罗马 → 数字" })
        let toRoman = try #require(buttons.first { $0.title == "数字 → 罗马" })
        #expect(toArabic.accessibilityPerformPress())
        #expect(model.mode == "toNum" && model.input == "MMXXIV")
        #expect(field.stringValue == "MMXXIV" && model.output == "2024")
        model.input = "xiv"
        #expect(model.input == "XIV" && field.stringValue == "XIV")
        #expect(model.output == "14" && model.error == nil)
        model.input = "iiii"
        #expect(model.error == RomanNumeralConverter.ValidationIssue.nonCanonicalRoman.errorDescription)
        #expect(model.output == nil && value.isHidden)
        #expect(toRoman.accessibilityPerformPress())
        #expect(model.input == "IIII" && field.stringValue == "IIII")
        #expect(model.error == RomanNumeralConverter.ValidationIssue.invalidArabicCharacter.errorDescription)
        model.input = "3999"
        controller.setEntryGeneration(0)
        #expect(!field.isEditable && field.currentEditor() == nil)
        #expect(!toArabic.accessibilityPerformPress())
        controller.setEntryGeneration(2)
        try await waitUntil { field.currentEditor() != nil }
        #expect(model.input == "3999" && value.value.stringValue == "MMMCMXCIX")
        let clear = try #require(buttons.first { $0.title == "清空" })
        #expect(clear.accessibilityPerformPress())
        #expect(model.input.isEmpty && model.output == nil && model.error == nil && !clear.isEnabled)
    }
}
