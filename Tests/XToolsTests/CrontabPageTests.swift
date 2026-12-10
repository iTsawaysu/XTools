import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct CrontabPageTests {
    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func presetsRefreshLocalAndUTCPreviewAndCopyTrimmedInput() async throws {
        let suite = "CrontabPage.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: CrontabToolWorkspaceModel.key)
        let tool = try #require(ToolRegistry.default.tool(for: CrontabToolWorkspaceModel.toolID))
        guard case .native(let make) = tool.pageFactory else {
            Issue.record("Crontab 必须使用原生控制器")
            return
        }
        let controller = make(repository)
        controller.pasteboard = board
        controller.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 640, height: 460)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = frame
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.setEntryGeneration(1)
        defer { window.close() }
        let page = try #require(controller.view as? ToolPageView)
        let field = try #require(controller.initialFocus as? NSTextField)
        let buttons = descendants(ToolActionButton.self, in: page)
        let preset = try #require(buttons.first { $0.title == "工作日9点" })
        let refresh = try #require(buttons.first { $0.title == "刷新下次运行时间" })
        let copy = try #require(buttons.first { $0.title == "复制" })
        let clear = try #require(buttons.first { $0.title == "清空 Cron 表达式" })
        try await waitUntil { workspace.generatedAt != nil && field.currentEditor() != nil }
        let initial = try #require(workspace.generatedAt)
        #expect(workspace.nextRuns.count == 5)
        #expect(preset.accessibilityPerformPress())
        try await waitUntil { (workspace.generatedAt ?? initial) > initial }
        #expect(field.stringValue == "0 9 * * 1-5" && preset.state == .on)
        let reference = try #require(workspace.generatedAt)
        #expect(workspace.nextRuns == CronScheduler.nextRuns("0 9 * * 1-5", count: 5, after: reference, calendar: .current))
        #expect(workspace.previewTimeZoneIdentifier == TimeZone.current.identifier)
        page.layoutSubtreeIfNeeded()
        let labels = descendants(NSTextField.self, in: page).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(labels.filter { $0.stringValue.hasPrefix("UTC ") }.count == 4)
        #expect(labels.contains { $0.stringValue == "时区 \(TimeZone.current.identifier)" })
        #expect(labels.contains { $0.stringValue == CronScheduler.expressionSummary("0 9 * * 1-5") })
        let tokens = labels.filter { $0.isSelectable && $0.stringValue == "1-5" }
        let token = try #require(tokens.first)
        let hint = try #require(token.superview?.toolTip)
        let utc = try #require(labels.first { $0.stringValue.hasPrefix("UTC ") })
        controller.setEntryGeneration(0)
        #expect(!token.isSelectable && !utc.isSelectable && token.superview?.toolTip == nil)
        controller.setEntryGeneration(2)
        #expect(token.isSelectable && utc.isSelectable && token.superview?.toolTip == hint)
        #expect(refresh.accessibilityPerformPress())
        try await waitUntil { (workspace.generatedAt ?? reference) > reference }
        workspace.expression = "  0 9 1 * 1-5  "
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "0 9 1 * 1-5")
        let note = try #require(CronScheduler.dayMatchingExplanation(workspace.expression))
        #expect(descendants(NSTextField.self, in: page).contains { $0.stringValue == note && !$0.isHiddenOrHasHiddenAncestor })
        workspace.expression = "*/0 * * * *"
        try await waitUntil { workspace.error != nil }
        #expect(workspace.error == CronScheduler.validationMessage(workspace.expression))
        #expect(workspace.generatedAt == nil && workspace.nextRuns.isEmpty && workspace.previewTimeZoneIdentifier == nil)
        #expect(descendants(ToolInputView.self, in: page).first?.error == workspace.error)
        workspace.expression = "@REBOOT"
        try await waitUntil { workspace.error == nil }
        #expect(workspace.generatedAt == nil && workspace.nextRuns.isEmpty)
        #expect(descendants(NSTextField.self, in: page).contains {
            $0.stringValue == "@reboot 会在系统启动时执行，没有固定日历预览" && !$0.isHiddenOrHasHiddenAncestor
        })
        #expect(preset.accessibilityPerformPress())
        #expect(clear.accessibilityPerformPress())
        try await Task.sleep(for: IndexDebouncer.keystrokeDebounce + .milliseconds(40))
        #expect(!workspace.hasAnyContent && !copy.isEnabled && !clear.isEnabled)
        #expect(workspace.generatedAt == nil && workspace.previewTimeZoneIdentifier == nil)
        workspace.expression = "*/0 * * * *"
        controller.setEntryGeneration(0)
        #expect(!refresh.accessibilityPerformPress() && !preset.accessibilityPerformPress())
        try await Task.sleep(for: IndexDebouncer.keystrokeDebounce + .milliseconds(40))
        #expect(workspace.error == nil && workspace.generatedAt == nil)
        controller.setEntryGeneration(3)
        try await waitUntil { field.currentEditor() != nil && workspace.error != nil }
        #expect(field.stringValue == "*/0 * * * *")
        #expect(clear.accessibilityPerformPress())
        #expect(workspace.error == nil && !workspace.hasAnyContent)
    }
}
