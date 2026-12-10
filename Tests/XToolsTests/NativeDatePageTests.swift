import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct NativeDatePageTests {
    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { all(type, in: $0) }
    }

    private func mount(_ id: ToolID, repository: ToolWorkspaceRepository, board: NSPasteboard) throws
        -> (NSWindow, ToolPageController) {
        let tool = try #require(ToolRegistry.default.tool(for: id))
        guard case .native(let build) = tool.pageFactory else { throw CocoaError(.featureUnsupported) }
        let controller = build(repository)
        controller.pasteboard = board
        controller.reduceMotion = true
        let bounds = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = bounds
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.setEntryGeneration(1)
        window.layoutIfNeeded()
        return (window, controller)
    }

    private func action(_ label: String, in view: NSView) throws -> ToolActionButton {
        try #require(all(ToolActionButton.self, in: view).first { $0.accessibilityLabel() == label })
    }

    @Test func epochAndHumanTimeShareOneInstantAndClearBothDiagnostics() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: DateTimeToolWorkspaceModel.key)
        let (window, page) = try mount(DateTimeToolWorkspaceModel.toolID, repository: repository, board: board)
        defer { window.close() }
        let input = try #require(all(ToolInputView.self, in: page.view).first)
        let date = try #require(all(IndexControlledSegmentNSTextField.self, in: page.view).first)
        #expect(date.toolTip == "支持粘贴 ISO 8601 或 yyyy-MM-dd HH:mm:ss")
        let copy = try action("全部复制", in: page.view)
        let clear = try action("全部清空", in: page.view)
        #expect(clear.frame.width > 0 && copy.frame.minX > clear.frame.maxX)
        func enter(_ value: String) {
            input.field.stringValue = value
            input.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input.field))
        }
        enter(" -1 ")
        #expect(model.timestamp == "-1")
        #expect(model.rows.count == 6)
        #expect(model.rows.first { $0.label == "Unix 毫秒" }?.value == "-1000")
        #expect(date.stringValue == model.humanTimeInput.displayText)
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == model.allRowsText)
        enter("-")
        #expect(model.timestampError == nil && model.activeDate?.timeIntervalSince1970 == -1)
        enter("1718900000000")
        #expect(input.error == TimestampInterpreter.ValidationIssue.outOfRangePossiblyMilliseconds.errorDescription)
        #expect(!copy.isEnabled && model.rows.isEmpty)
        try #require(window.makeFirstResponder(date))
        board.clearContents()
        try #require(board.setString("bad date", forType: .string))
        date.paste(nil)
        #expect(model.humanError != nil)
        #expect(all(ToolInputDiagnostic.self, in: page.view).count == 2)
        board.clearContents()
        try #require(board.setString("1970-01-01T01:00:00+01:00", forType: .string))
        date.paste(nil)
        #expect(model.timestamp == "0" && input.field.stringValue == "0")
        #expect(model.rows.first { $0.label == "ISO 8601" }?.value == "1970-01-01T00:00:00Z")
        #expect(model.humanError == nil && model.timestampError == nil)
        #expect(all(ToolInputDiagnostic.self, in: page.view).isEmpty)
        page.setEntryGeneration(0)
        #expect(date.currentEditor() == nil && !date.isEditable && !input.field.isEditable)
        #expect(date.toolTip == nil)
        #expect(!clear.accessibilityPerformPress())
        page.setEntryGeneration(2)
        #expect(date.toolTip == "支持粘贴 ISO 8601 或 yyyy-MM-dd HH:mm:ss")
        #expect(model.timestamp == "0" && !date.stringValue.isEmpty)
        #expect(clear.accessibilityPerformPress())
        #expect(date.stringValue.isEmpty && input.field.stringValue.isEmpty)
        #expect(!copy.isEnabled && !clear.isEnabled && model.activeDate == nil)
        let now = try action("使用当前时间", in: page.view)
        let before = Date().timeIntervalSince1970.rounded(.down)
        #expect(now.accessibilityPerformPress())
        let instant = try #require(model.activeDate?.timeIntervalSince1970)
        #expect(before <= instant && instant <= Date().timeIntervalSince1970)
        #expect(model.rows.count == 6 && copy.isEnabled && clear.isEnabled)
    }

    @Test func dateCalendarMovesAcrossLeapDayAndOffsetDraftCommitsOnBlur() async throws {
        let suite = "DateCalendar.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let model = repository.model(for: DateCalcToolWorkspaceModel.key)
        let calendar = Calendar(identifier: .gregorian)
        let january = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 31)))
        model.session = DateCalcWorkspace(referenceDate: january)
        let (window, page) = try mount(DateCalcToolWorkspaceModel.toolID, repository: repository, board: board)
        defer { window.close() }
        let root = try #require(page.view as? ToolPageView)
        let fields = all(ToolDateField.self, in: root)
        try #require(fields.count == 2)
        #expect(fields[0].frame.maxX < fields[1].frame.minX)
        let choose = try action("选择日期", in: fields[1])
        try #require(choose.accessibilityPerformPress())
        let popup = try #require(fields[1].popover)
        let picker = try #require(popup.contentViewController?.view as? IndexCalendarView)
        let deadline = ContinuousClock.now + .seconds(3)
        while picker.window?.isVisible != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(popup.isShown && picker.window?.isVisible == true)
        let next = try action("下一个月", in: picker)
        try #require(next.accessibilityPerformPress())
        let leapDay = try #require(all(NSButton.self, in: picker).first { $0.accessibilityLabel() == "29 日" })
        try #require(leapDay.sendAction(leapDay.action, to: leapDay.target))
        #expect(!popup.isShown && fields[1].popover == nil)
        #expect(model.session.endInput.displayText == "2024-02-29")
        #expect(model.session.totalDaysText == "29 天")
        let include = try #require(all(NSButton.self, in: root).first { $0.title == "包含结束日" })
        #expect(include.toolTip == nil)
        #expect(include.accessibilityHelp() == "把结束日期当天也计入结果（+1 天）")
        let end = try #require(all(IndexControlledSegmentNSTextField.self, in: fields[1]).first)
        #expect(end.toolTip == "支持输入 yyyy-MM-dd 或粘贴 yyyy/MM/dd")
        page.setEntryGeneration(0)
        #expect(end.toolTip == nil && include.toolTip == nil && !include.isEnabled)
        page.setEntryGeneration(2)
        #expect(end.toolTip == "支持输入 yyyy-MM-dd 或粘贴 yyyy/MM/dd")
        try #require(include.accessibilityPerformPress())
        #expect(model.session.totalDaysText == "30 天")
        let copyDays = try action("复制总天数", in: root)
        #expect(copyDays.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "30 天")
        let offset = try action("日期加减", in: root)
        try #require(offset.accessibilityPerformPress())
        root.layoutSubtreeIfNeeded()
        #expect(!choose.accessibilityPerformPress() && !include.isEnabled)
        let amount = try #require(all(IndexCaretTextField.self, in: root).first)
        try #require(window.makeFirstResponder(amount))
        let editor = try #require(amount.currentEditor() as? NSTextView)
        editor.insertText("1", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try #require(window.makeFirstResponder(nil))
        #expect(model.session.amount == 1)
        let month = try action("月", in: root)
        #expect(month.accessibilityPerformPress())
        #expect(model.session.resultDateText == "2024-02-29")
        let subtract = try action("减", in: root)
        #expect(subtract.accessibilityPerformPress())
        #expect(model.session.resultDateText == "2023-12-31")
        let copyResult = try action("复制", in: root)
        #expect(copyResult.accessibilityPerformPress())
        #expect(board.string(forType: .string) == model.session.resultCopyText)
        page.setEntryGeneration(0)
        #expect(!amount.isEditable && !subtract.accessibilityPerformPress())
        page.setEntryGeneration(3)
        #expect(amount.isEditable && model.session.resultDateText == "2023-12-31")
        let interval = try action("日期间隔", in: root)
        #expect(interval.accessibilityPerformPress())
        #expect(model.session.totalDaysText == "30 天")
    }
}
