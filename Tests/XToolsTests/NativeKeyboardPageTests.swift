import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct NativeKeyboardPageTests {
    @Test func captureFollowsFocusAndKeepsLastEventAcrossReentry() async throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: KeycodeToolWorkspaceModel.key)
        let tool = try #require(ToolRegistry.default.tool(for: KeycodeToolWorkspaceModel.toolID))
        guard case .native(let build) = tool.pageFactory else {
            Issue.record("键盘事件应使用 AppKit 控制器")
            return
        }
        let page = build(repository)
        let board = NSPasteboard.withUniqueName()
        page.pasteboard = board
        page.reduceMotion = true
        let frame = NSRect(x: 0, y: 0, width: 740, height: 588)
        // 使用非激活面板，让后台测试也能收到真实的键窗口通知。
        let window = NSPanel(contentRect: frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = frame
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
        defer {
            page.setEntryGeneration(0)
            window.close()
            board.releaseGlobally()
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        try await waitUntil(timeout: .seconds(3)) { window.isKeyWindow }
        try #require(window.isKeyWindow)
        page.setEntryGeneration(1)
        let capture = try #require(descendants(page.view).compactMap { $0 as? KeyCaptureNSView }.first)
        try await waitUntil(timeout: .seconds(3)) { window.firstResponder === capture }
        #expect(capture.isListening)
        #expect(capture.frame.height == 152)
        let shift = try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: [.shift], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56
        ))
        capture.flagsChanged(with: shift)
        #expect(model.snapshot?.kind == .modifierFlagsChanged)
        #expect(model.snapshot?.modifiers.shift == true)
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "A",
            charactersIgnoringModifiers: "a", isARepeat: true, keyCode: 0
        ))
        window.sendEvent(key)
        window.layoutIfNeeded()
        #expect(model.snapshot?.webKey == "A")
        #expect(model.snapshot?.webCode == "KeyA")
        #expect(model.snapshot?.isRepeat == true)
        #expect((capture.accessibilityValue() as? String)?.contains("event.code KeyA") == true)
        let buttons = descendants(page.view).compactMap { $0 as? ToolActionButton }
        #expect(buttons.count == 7)
        let root = try #require(page.view as? ToolPageView)
        #expect(root.scrollView == nil)
        let list = try #require(descendants(root).compactMap { $0 as? ToolKeyValueScroll }.first)
        let document = try #require(list.documentView)
        let cardFrame = capture.convert(capture.bounds, to: nil)
        let last = try #require(buttons.last)
        last.scrollToVisible(last.bounds)
        #expect(document.visibleRect.contains(last.convert(last.bounds, to: document)))
        #expect(capture.convert(capture.bounds, to: nil) == cardFrame)
        let copy = try #require(buttons.first { $0.accessibilityIdentifier() == "result.copy.event.code" })
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "KeyA")
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ))
        window.sendEvent(escape)
        #expect(!capture.isListening)
        #expect(window.firstResponder !== capture)
        #expect(model.snapshot?.webCode == "Escape")
        #expect(capture.accessibilityPerformPress())
        #expect(capture.isListening)
        page.setEntryGeneration(0)
        capture.keyDown(with: key)
        #expect(!capture.isListening)
        #expect(!copy.accessibilityPerformPress())
        #expect(model.snapshot?.webCode == "Escape")
        page.setEntryGeneration(2)
        try await waitUntil(timeout: .seconds(3)) { window.firstResponder === capture }
        #expect((capture.accessibilityValue() as? String)?.contains("event.code Escape") == true)
        #expect(copy.accessibilityPerformPress())
        #expect(board.string(forType: .string) == "Escape")
    }
}
