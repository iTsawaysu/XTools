import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct NativeMathPageTests {
    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { find(type, in: $0) }
    }

    @Test func mathSeparatesPartialInputFromErrorsAndRestoresFocusAfterInsertingSnippets() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        let model = MathToolWorkspaceModel()
        let controller = MathPageController(workspace: model)
        controller.pasteboard = pasteboard
        controller.reduceMotion = true
        let bounds = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = bounds
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            pasteboard.releaseGlobally()
        }
        controller.setEntryGeneration(1)
        window.layoutIfNeeded()
        let page = try #require(controller.view as? ToolPageView)
        let input = try #require(find(ToolInputView.self, in: page).first)
        func action(_ label: String) throws -> ToolActionButton {
            try #require(find(ToolActionButton.self, in: page).first { $0.accessibilityLabel() == label })
        }
        let clear = try action("清空")
        let copy = try action("复制结果")
        let squareRoot = try action("插入 sqrt(")
        #expect(copy.isHidden && !clear.isEnabled)
        #expect(squareRoot.accessibilityPerformPress())
        #expect(model.expression == "sqrt(")
        #expect(model.evaluation == .incomplete)
        #expect(input.error == nil)
        let fieldEditor = try #require(input.field.currentEditor())
        #expect(window.firstResponder === fieldEditor)
        #expect(fieldEditor.selectedRange == NSRange(location: 5, length: 0))
        input.field.stringValue = "sqrt(16)"
        input.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input.field))
        #expect(model.evaluation == .valid("4"))
        #expect(!copy.isHidden)
        #expect(copy.accessibilityPerformPress())
        #expect(pasteboard.string(forType: .string) == "4")
        let height = input.height(forWidth: 680)
        model.expression = "1 / 0"
        window.layoutIfNeeded()
        #expect(model.evaluation == .invalid(.divisionByZero))
        #expect(input.error != nil)
        #expect(input.height(forWidth: 680) == height + 36)
        #expect(copy.isHidden)
        let detail = try action("查看诊断详情")
        #expect(detail.isEnabled && !detail.isHiddenOrHasHiddenAncestor)
        model.expression = "1+"
        #expect(input.error == nil && input.height(forWidth: 680) == height)
        model.expression = "2^3^2"
        #expect(model.evaluation == .valid("512"))
        controller.setEntryGeneration(0)
        #expect(!copy.accessibilityPerformPress())
        #expect(!clear.accessibilityPerformPress())
        #expect(!squareRoot.accessibilityPerformPress())
        #expect(model.expression == "2^3^2")
        #expect(pasteboard.string(forType: .string) == "4")
        controller.setEntryGeneration(2)
        #expect(clear.accessibilityPerformPress())
        #expect(input.field.stringValue.isEmpty && model.expression.isEmpty)
        #expect(copy.isHidden && !clear.isEnabled)
    }
}
