import AppKit
import Testing
import XToolsCore
@testable import XTools

@Suite(.serialized)
@MainActor
struct NativeJWTPageTests {
    private func all<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { all(type, in: $0) }
    }

    private func action(_ label: String, in root: NSView) throws -> ToolActionButton {
        try #require(all(ToolActionButton.self, in: root).first {
            $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    @Test func signingTransferDisclosureAndClearingUseLiveNativeControls() throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: JWTToolWorkspaceModel.key)
        let tool = try #require(ToolRegistry.default.tool(for: JWTToolWorkspaceModel.toolID))
        let page = try #require(tool.makePage(in: repository, hint: HubSegmentEntryHint()) as? JWTPageController)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        page.pasteboard = board
        page.reduceMotion = true
        let bounds = NSRect(x: 0, y: 0, width: 740, height: 588)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = page.view
        root.frame = bounds
        window.contentViewController = page
        window.makeKeyAndOrderFront(nil)
        page.setEntryGeneration(1)
        defer { page.setEntryGeneration(0); window.close() }
        func press(_ name: String) throws {
            let button = try action(name, in: root)
            try #require(button.accessibilityPerformPress())
            window.layoutIfNeeded()
        }

        window.layoutIfNeeded()
        let gutters = all(IndexEditorLineNumberGutterView.self, in: root)
        #expect(gutters.count == 2 && gutters.allSatisfy { $0.isHidden })
        try press("生成")
        let payload = try #require(page.initialFocus as? NSTextView)
        let marker = "native-subject"
        try #require(window.makeFirstResponder(payload))
        payload.insertText(#"{"sub":"native-subject"}"#, replacementRange: NSRange(location: 0, length: payload.string.utf16.count))
        let secret = try #require(all(ToolSecureInput.self, in: root).first)
        try #require(window.makeFirstResponder(secret.field))
        let editor = try #require(secret.field.currentEditor() as? NSTextView)
        editor.insertText(String(repeating: "x", count: 32), replacementRange: NSRange(location: 0, length: 0))
        try #require(!model.session.generatedToken.isEmpty)
        try press("显示Secret")
        #expect(secret.showsSecret)
        try press("复制 JWT")
        #expect(board.string(forType: .string) == model.session.generatedToken)
        let oldCopy = try action("在解析中检查", in: root)
        try press("在解析中检查")
        #expect(!oldCopy.accessibilityPerformPress())
        #expect(!secret.showsSecret && secret.window == nil)
        #expect(model.session.mode == .parse && model.session.localCheckPresentation?.signature.status == .passed)
        let parseSecret = try #require(all(ToolSecureInput.self, in: root).first)
        #expect(!parseSecret.showsSecret && parseSecret.field.isEditable)
        #expect(all(IndexEditorLineNumberGutterView.self, in: root).allSatisfy { !$0.isHidden })
        try press("声明（Claims）")
        #expect(all(NSTextField.self, in: root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == marker })
        try press("本地检查（可选）")
        #expect(!parseSecret.field.isEditable)
        try press("本地检查（可选）")
        try press("显示Secret")
        page.setEntryGeneration(0)
        #expect(!parseSecret.showsSecret)
        #expect(!parseSecret.field.isEditable)
        #expect(!all(ToolTextOutput.self, in: root).contains { $0.textView.isSelectable })
        page.setEntryGeneration(2)
        try press("用于生成")
        #expect(model.session.mode == .generate && model.session.generatePayload.contains(marker))
        try press("在解析中检查")
        try press("清空所有内容")
        #expect(!model.session.hasAnyContent)
        #expect(all(IndexEditorLineNumberGutterView.self, in: root).allSatisfy { $0.isHidden })
        #expect(!all(NSTextField.self, in: root).contains { $0.stringValue.contains(marker) })
        #expect(!all(NSTextView.self, in: root).contains { $0.string.contains(marker) })
        #expect(try !action("清空所有内容", in: root).isEnabled)
    }

    @Test func jwtPairsStackAtMinimumWidthAndAlignWhenWidened() throws {
        let repository = ToolWorkspaceRepository()
        let model = repository.model(for: JWTToolWorkspaceModel.key)
        let tool = try #require(ToolRegistry.default.tool(for: JWTToolWorkspaceModel.toolID))
        let page = tool.pageFactory(repository)
        page.reduceMotion = true
        let root = try #require(page.view as? ToolPageView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 588),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = page
        page.setEntryGeneration(1)
        defer { page.setEntryGeneration(0); window.close() }
        for mode in [JWTWorkspaceSession.Mode.parse, .generate] {
            model.session.mode = mode
            // 中间宽度足以并排放两个生成面板，但解码面板内还要扣除两侧内边距。
            for width: CGFloat in [740, 944, 980, 740] {
                window.setContentSize(NSSize(width: width, height: 588))
                window.layoutIfNeeded()
                root.layoutSubtreeIfNeeded()
                let labels = all(NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
                let header = try #require(labels.first { $0.stringValue == "Header" })
                let payload = try #require(labels.first { $0.stringValue == "Payload" })
                let left = header.convert(header.bounds, to: root)
                let right = payload.convert(payload.bounds, to: root)
                if width == 740 || (width == 944 && mode == .parse) {
                    #expect(left.maxY < right.minY)
                    #expect(abs(left.minX - right.minX) < 1)
                } else {
                    #expect(left.maxX < right.minX)
                    #expect(abs(left.midY - right.midY) < 1)
                }
            }
        }
    }

    @Test func invalidInputRemovesPreviousResultsAndLargePayloadExpandsPage() throws {
        let model = JWTToolWorkspaceModel()
        let page = JWTPageController(workspace: model)
        page.reduceMotion = true
        let root = try #require(page.view as? ToolPageView)
        root.frame = NSRect(x: 0, y: 0, width: 760, height: 590)
        let window = NSWindow(contentViewController: page)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        page.setEntryGeneration(1)
        defer { page.setEntryGeneration(0); window.close() }
        model.session.mode = .generate
        model.session.generateSecret = String(repeating: "z", count: 32)
        model.session.generatePayload = "{\"sub\":\"" + String(repeating: "e\u{301}", count: 1200) + "\"}"
        let token = model.session.generatedToken
        try #require(!token.isEmpty)
        window.layoutIfNeeded()
        let document = try #require(root.scrollView?.documentView)
        #expect(document.frame.height > root.bounds.height)
        model.session.mode = .parse
        model.session.parseInput = token
        try #require(!model.session.parsedPayload.isEmpty)
        model.session.parseInput = "invalid"
        window.layoutIfNeeded()
        #expect(model.session.parseError != nil)
        #expect(model.session.parsedPayload.isEmpty && model.session.parsedHeader.isEmpty)
        #expect(all(ToolTextOutput.self, in: root).allSatisfy { $0.textView.string.isEmpty })
        #expect(try !action("用于生成", in: root).isEnabled)
    }
}
