import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeDevelopmentPageTests {
    private func mount(_ controller: ToolPageController, pasteboard: NSPasteboard) -> NSWindow {
        let bounds = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.pasteboard = pasteboard
        controller.reduceMotion = true
        controller.view.frame = bounds
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.setEntryGeneration(1)
        window.layoutIfNeeded()
        return window
    }

    private func all<T: NSView>(_ type: T.Type, in parent: NSView) -> [T] {
        parent.subviews.compactMap { $0 as? T } + parent.subviews.flatMap { all(type, in: $0) }
    }

    @Test func randomPortGeneratesOncePerWorkspaceAndCopiesLatestCandidate() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var runs = 0
        let workspace = RandomPortToolWorkspaceModel {
            runs += 1
            return runs == 1 ? 1024 : 65535
        }
        let controller = RandomPortPageController(workspace: workspace)
        let page = try #require(controller.view as? ToolPageView)
        #expect(!workspace.hasAttemptedGeneration)
        #expect(all(NSTextField.self, in: page).contains { !$0.isHidden && $0.stringValue == "等待生成" })
        let window = mount(controller, pasteboard: board)
        defer { window.close() }
        #expect(runs == 1 && workspace.output == "1024")
        let scroll = try #require(page.scrollView)
        #expect(!scroll.hasVerticalScroller)
        let deadline = ContinuousClock.now + .seconds(3)
        while !scroll.hasVerticalScroller, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(scroll.hasVerticalScroller && scroll.autohidesScrollers)
        let document = try #require(scroll.documentView)
        #expect(document.frame.height < scroll.contentSize.height)
        let buttons = all(NSButton.self, in: page)
        let refresh = try #require(buttons.first { $0.title == "重新生成" })
        let copy = try #require(buttons.first { $0.title == "复制" })
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "1024")
        #expect(copy.accessibilityLabel() == "已复制")
        #expect(refresh.accessibilityPerformPress())
        #expect(runs == 2 && workspace.output == "65535")
        #expect(copy.accessibilityLabel() == "复制")
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "65535")
        controller.setEntryGeneration(0)
        #expect(!scroll.hasVerticalScroller)
        board.clearContents()
        #expect(!refresh.accessibilityPerformPress())
        #expect(!copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == nil)
        controller.setEntryGeneration(2)
        let rebuilt = RandomPortPageController(workspace: workspace)
        let other = mount(rebuilt, pasteboard: board)
        defer { other.close() }
        #expect(runs == 2)
        #expect(all(NSTextField.self, in: rebuilt.view).contains { $0.isSelectable && $0.stringValue == "65535" })
    }

    @Test func chmodRetainsLastValidModeAndUpdatesEveryPermissionBit() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let workspace = ChmodToolWorkspaceModel()
        let controller = ChmodPageController(workspace: workspace)
        let window = mount(controller, pasteboard: board)
        defer { window.close() }
        let page = try #require(controller.view as? ToolPageView)
        let input = try #require(all(ToolInputView.self, in: page).first)
        let field = input.field
        let scroll = try #require(page.scrollView)
        let document = try #require(scroll.documentView)
        let height = document.frame.height
        #expect(field.stringValue == "644" && field.frame.width == 280)
        #expect(field.alignment == .center)
        #expect(controller.initialFocus == nil)
        let copy = try #require(all(NSButton.self, in: page).first { $0.title == "复制八进制" })
        let switches = all(NSButton.self, in: page).filter { $0.accessibilityRole() == .checkBox }
        try #require(switches.count == 12)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("4755", replacementRange: NSRange(location: 0, length: 3))
        #expect(workspace.mode.octalString == "4755")
        #expect(switches[9].state == .on && switches[2].state == .on)
        #expect(all(NSTextField.self, in: page).contains { $0.stringValue == "chmod 4755  ·  rwsr-xr-x" })
        editor.insertText("684", replacementRange: NSRange(location: 0, length: 4))
        window.layoutIfNeeded()
        #expect(input.error == "Chmod 八进制每一位只能是 0–7。")
        #expect(workspace.mode.octalString == "4755" && workspace.octalDraft == "684")
        #expect(document.frame.height == height + 36)
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "4755")
        controller.setEntryGeneration(0)
        #expect(field.currentEditor() == nil && !field.isEditable)
        #expect(!switches[0].accessibilityPerformPress())
        #expect(switches[9].toolTip == nil)
        controller.setEntryGeneration(2)
        #expect(field.stringValue == "684" && input.error != nil)
        #expect(switches[9].toolTip == "显示所有者 s/S")
        workspace.updateOctalDraft("000")
        for (index, toggle) in switches.enumerated() {
            #expect(toggle.accessibilityPerformPress())
            let mask = [0o400, 0o200, 0o100, 0o040, 0o020, 0o010, 0o004, 0o002, 0o001, 0o4000, 0o2000, 0o1000][index]
            #expect(Int(field.stringValue, radix: 8) == mask)
            #expect(toggle.accessibilityPerformPress())
            #expect(field.stringValue == "000")
        }
        window.layoutIfNeeded()
        #expect(input.error == nil && document.frame.height == height)
        window.setContentSize(NSSize(width: 740, height: 250))
        window.layoutIfNeeded()
        #expect(document.frame.height > scroll.contentSize.height)
        let end = document.frame.height - scroll.contentSize.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        #expect(scroll.contentView.bounds.minY == end)
    }
}
