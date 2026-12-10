import AppKit
import Testing
import XToolsCore
@testable import XTools

@MainActor
@Suite(.serialized)
struct NativeEncodingPageTests {
    private func all<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { all(type, in: $0) }
    }

    private func mount(
        _ id: ToolID, exercise: @MainActor (ToolPageController, ToolWorkspaceRepository, NSPasteboard) async throws -> Void
    ) async throws {
        let suite = "NativeEncoding.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let tool = try #require(ToolRegistry.default.tool(for: id))
        guard case .native(let build) = tool.pageFactory else { throw CocoaError(.featureUnsupported) }
        let page = build(repository)
        let board = NSPasteboard.withUniqueName()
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
            board.releaseGlobally()
        }
        try await waitUntil {
            guard let focus = page.initialFocus as? NSTextView else { return false }
            return window.firstResponder === focus
        }
        page.view.layoutSubtreeIfNeeded()
        try await exercise(page, repository, board)
    }

    private func button(_ title: String, in root: NSView) throws -> ToolActionButton {
        try #require(all(ToolActionButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor })
    }

    private func workbench(_ page: ToolPageController, selecting label: String? = nil) throws -> ToolTextConversionView {
        if let label {
            let segment = try button(label, in: page.view)
            try #require(segment.accessibilityPerformPress())
            page.view.layoutSubtreeIfNeeded()
        }
        let view = try #require(all(ToolTextConversionView.self, in: page.view).first {
            $0.editor.textView.isEditable && !$0.isHiddenOrHasHiddenAncestor
        })
        #expect(view.editor.frame.width == view.outputView.enclosingScrollView?.superview?.frame.width)
        #expect(view.editor.frame.width > 100 && view.editor.frame.height > 100)
        #expect(!view.outputView.isEditable)
        try #require(page.view.window?.makeFirstResponder(view.editor.textView) == true)
        return view
    }

    private func enter(_ text: String, in workbench: ToolTextConversionView) {
        let editor = workbench.editor.textView
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    }

    @Test func encodingSegmentsRoundTripIndependentlyAndBackfillOnlyPairedModes() async throws {
        try await mount(EncodingHubWorkspaceModel.toolID) { page, repository, board in
            let base = try workbench(page)
            let editor = base.editor.textView
            let encoded = try button("编码", in: base)
            let copy = try button("复制", in: base)
            #expect(!copy.isEnabled && copy.keyEquivalent == "c")
            #expect(copy.keyEquivalentModifierMask == [.command, .shift])
            let text = "👋e\u{301}"
            let payload = Base64Conversion.encode(text)
            enter(payload, in: base)
            #expect(base.outputView.string.utf8.elementsEqual(text.utf8))
            #expect(base.outputView.isSelectable && base.outputView.usesFindBar)
            #expect(editor.undoManager !== editor.window?.undoManager)
            try #require(copy.accessibilityPerformPress())
            let copied = try #require(board.string(forType: .string))
            #expect(copied.utf8.elementsEqual(text.utf8))
            try #require(encoded.accessibilityPerformPress())
            #expect(copy.accessibilityHelp() == "复制全部 (⇧⌘C)")
            #expect(copy.toolTip == "复制全部 (⇧⌘C)")
            #expect(editor.string.utf8.elementsEqual(text.utf8))
            #expect(editor.selectedRange() == NSRange(location: (text as NSString).length, length: 0))
            #expect(editor.undoManager?.canUndo == false)
            #expect(base.outputView.string == payload)
            let url = try workbench(page, selecting: "URL")
            #expect(!editor.isEditable && !copy.accessibilityPerformPress())
            enter("x /?", in: url)
            #expect(url.outputView.string == "x%20%2F%3F")
            let decode = try button("解码", in: url)
            try #require(decode.accessibilityPerformPress())
            #expect(url.outputView.string == "x /?")
            enter("%", in: url)
            let diagnostic = try #require(all(ToolInputDiagnostic.self, in: url).first)
            #expect(all(NSTextField.self, in: diagnostic).contains {
                $0.stringValue == URLPercentCoding.CodingError.incompletePercentEscape.errorDescription
            })
            let encode = try button("编码", in: url)
            try #require(encode.accessibilityPerformPress())
            #expect(url.editor.textView.string == "%" && url.outputView.string == "%25")
            #expect(all(ToolInputDiagnostic.self, in: url).isEmpty)
            let ascii = try workbench(page, selecting: "ASCII/二进制")
            enter("A", in: ascii)
            #expect(ascii.outputView.string == "01000001")
            for (title, input, output) in [
                ("二进制→文本", "01000001", "A"), ("文本→二进制", "A", "01000001"),
                ("文本→ASCII", "A", "65"), ("ASCII→文本", "65", "A")
            ] {
                let action = try button(title, in: ascii)
                try #require(action.accessibilityPerformPress())
                #expect(ascii.editor.textView.string == input && ascii.outputView.string == output)
            }
            let unicode = try workbench(page, selecting: "Unicode")
            enter(text, in: unicode)
            #expect(unicode.outputView.string == UnicodeEscaping.encode(text))
            let reverse = try button("Unicode→文本", in: unicode)
            try #require(reverse.accessibilityPerformPress())
            #expect(unicode.outputView.string.utf8.elementsEqual(text.utf8))
            let restored = try workbench(page, selecting: "Base64")
            #expect(restored.editor.textView.string.utf8.elementsEqual(text.utf8))
            #expect(restored.outputView.string == payload)
            #expect(repository.model(for: EncodingHubWorkspaceModel.key).segment == .base64)
        }
    }

    @Test func importRejectionPreservesTextAndParkingDisablesDropCopyAndEditor() async throws {
        try await mount(EncodingHubWorkspaceModel.toolID) { page, _, board in
            let view = try workbench(page, selecting: "URL")
            let editor = view.editor.textView
            enter("abc", in: view)
            let urls = ["one.txt", "two.txt"].map { FileManager.default.temporaryDirectory.appendingPathComponent($0) as NSURL }
            try #require(board.writeObjects(urls))
            try #require(editor.performFileDrop(from: board))
            #expect(editor.string == "abc" && view.outputView.string == "abc")
            let close = try button("关闭导入提示", in: view)
            try #require(close.accessibilityPerformPress())
            #expect(all(ToolInputDiagnostic.self, in: view).isEmpty)
            let file = TestMarkdownCaseSupport.repositoryRoot().appendingPathComponent("Package.swift")
            let source = try String(contentsOf: file, encoding: .utf8)
            board.clearContents()
            try #require(board.writeObjects([file as NSURL]))
            try #require(editor.performFileDrop(from: board))
            try await waitUntil { editor.string == source && view.outputView.string == URLPercentCoding.encodeComponent(source) }
            let copy = try button("复制", in: view)
            let clear = try button("清空", in: view)
            let count = board.changeCount
            page.setEntryGeneration(0)
            #expect(!editor.isEditable && !view.outputView.isSelectable && copy.keyEquivalent.isEmpty)
            #expect(!copy.accessibilityPerformPress() && !clear.accessibilityPerformPress())
            #expect(!editor.performFileDrop(from: board))
            #expect(board.changeCount == count && editor.string == source)
            page.setEntryGeneration(2)
            #expect(copy.keyEquivalent == "c")
            try #require(clear.accessibilityPerformPress())
            #expect(editor.string.isEmpty && view.outputView.string.isEmpty && !copy.isEnabled)
        }
    }

    @Test func encodingPaneHoverTracksBothColumnsAcrossResizingAndParking() async throws {
        try await mount(EncodingHubWorkspaceModel.toolID) { page, _, _ in
            let window = try #require(page.view.window)
            let event = try #require(NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            ))
            for (index, segment) in EncodingHubWorkspaceModel.Segment.allCases.enumerated() {
                let view = try workbench(page, selecting: segment.label)
                let output = try #require(all(ToolTextOutput.self, in: view).first)
                let panes: [ToolSurface] = [view.editor, output]
                for width: CGFloat in [976, 740] {
                    window.setContentSize(NSSize(width: width, height: 588))
                    window.layoutIfNeeded()
                    for pane in panes {
                        let hover = try #require(pane.trackingAreas.compactMap { $0.owner as? ToolSurface }.first)
                        #expect(hover.frame == pane.frame)
                        #expect(hover.hitTest(.zero) == nil)
                        hover.mouseEntered(with: event)
                        #expect(hover.alphaValue == 1)
                        #expect(pane.shadow?.shadowBlurRadius == ToolTheme.Shadow.paneHoverLifted.radius)
                        page.setEntryGeneration(0)
                        #expect(hover.alphaValue == 0)
                        hover.mouseEntered(with: event)
                        #expect(hover.alphaValue == 0)
                        page.setEntryGeneration(index + 2)
                    }
                }
            }
        }
    }

    @Test func explicitClearEndsMarkedTextAndClearsPrivateUndo() async throws {
        for id in [EncodingHubWorkspaceModel.toolID, StringObfuscatorToolWorkspaceModel.toolID] {
            try await mount(id) { page, _, _ in
                let view = try workbench(page)
                let editor = view.editor.textView
                enter("draft", in: view)
                editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                                     replacementRange: NSRange(location: 5, length: 0))
                try #require(editor.hasMarkedText())
                let clear = try button("清空", in: view)
                try #require(clear.accessibilityPerformPress())
                #expect(!editor.hasMarkedText() && editor.string.isEmpty)
                #expect(view.outputView.string.isEmpty)
                #expect(editor.undoManager?.canUndo == false && editor.undoManager?.canRedo == false)
            }
        }
    }

    @Test func parkedHubDefersItsHintAndNeverConsumesAnotherToolsRequest() async throws {
        let suite = "NativeHubRouting." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: EncodingHubWorkspaceModel.key)
        let hint = HubSegmentEntryHint()
        let tool = try #require(ToolRegistry.default.tool(for: EncodingHubWorkspaceModel.toolID))
        let page = try #require(tool.makePage(in: repository, hint: hint) as? EncodingHubPageController)
        page.setEntryGeneration(1)
        page.setEntryGeneration(0)
        hint.request = .init(toolID: tool.id, segment: "url")
        await Task.yield()
        #expect(workspace.segment == .base64 && hint.request?.segment == "url")
        page.setEntryGeneration(2)
        #expect(workspace.segment == .url && hint.request == nil)
        hint.request = .init(toolID: GeneratorHubWorkspaceModel.toolID, segment: "uuid")
        await Task.yield()
        #expect(hint.request?.segment == "uuid" && workspace.segment == .url)
        hint.request = .init(toolID: tool.id, segment: "invalid")
        try await waitUntil { hint.request == nil }
        #expect(workspace.segment == .url)
    }

    @Test func obfuscationRespectsCompositionGraphemesAndLargeTextCancellation() async throws {
        try await mount(StringObfuscatorToolWorkspaceModel.toolID) { page, repository, board in
            let model = repository.model(for: StringObfuscatorToolWorkspaceModel.key)
            model.keepFirst = 1
            model.keepLast = 1
            model.keepSpaces = true
            let view = try workbench(page)
            let editor = view.editor.textView
            #expect(editor.textLayoutManager != nil)
            editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: NSRange(location: 0, length: 0))
            try #require(editor.hasMarkedText())
            model.input = "外部更新"
            #expect(editor.hasMarkedText() && editor.string == "pin")
            editor.unmarkText()
            enter("a中 文z", in: view)
            #expect(view.outputView.string == "a* *z")
            let replacement = try #require(all(IndexCaretTextField.self, in: page.view).first { $0.placeholderString == "*" })
            let family = "👨‍👩‍👦"
            replacement.stringValue = family + "去掉"
            replacement.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: replacement))
            #expect(model.replacementChar == family && replacement.stringValue == family)
            #expect(view.outputView.string == "a\(family) \(family)z")
            let spaces = try #require(all(NSSwitch.self, in: page.view).first)
            spaces.state = .off
            try #require(spaces.sendAction(spaces.action, to: spaces.target))
            let expected = "a" + String(repeating: family, count: 3) + "z"
            #expect(view.outputView.string == expected)
            let copy = try button("复制", in: view)
            try #require(copy.accessibilityPerformPress())
            #expect(board.string(forType: .string) == expected)
            model.input = String(repeating: "x", count: StringObfuscatorToolWorkspaceModel.synchronousInputByteLimit + 1)
            #expect(model.isProcessing && !copy.isEnabled)
            #expect(all(NSTextField.self, in: view).contains { $0.stringValue.hasSuffix(" UTF-8") })
            #expect(editor.textLayoutManager != nil)
            let clear = try button("清空", in: view)
            try #require(clear.accessibilityPerformPress())
            #expect(!model.isProcessing && model.output.isEmpty && editor.string.isEmpty)
            #expect(editor.undoManager?.canUndo == false)
            page.setEntryGeneration(0)
            #expect(!spaces.isEnabled && !replacement.isEditable && !editor.isEditable)
            #expect(!view.outputView.isSelectable)
        }
    }
}
