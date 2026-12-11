import AppKit
import Testing
@testable import XTools
@testable import XToolsCore

@MainActor
struct FormatterDiagnosticInteractionTests {
    @Test func markerProjectsUTF16AndFallsBackToLineWithoutGuessingColumns() throws {
        let input = "👩‍💻e\u{301}\r\nlast"
        let lineOnly = try #require(IndexTextAreaDiagnosticMarker(
            diagnostic: FormatDiagnostic(formatName: "XML", message: "invalid", line: 2, column: 99),
            sourceText: input
        ))
        #expect(lineOnly.selectionRange == NSRange(location: 9, length: 0))
        #expect(lineOnly.decorationRange == nil)
        #expect(IndexTextAreaDiagnosticMarker(
            diagnostic: FormatDiagnostic(formatName: "XML", message: "invalid", line: 3),
            sourceText: input
        ) == nil)
        let sql = "\r\nSELECT '👩‍💻e\u{301}', (1"
        let failure = FormatRunner.run(sql) { try SQLFormatting.format($0) }
        guard case .failed(let diagnostic) = failure else {
            Issue.record("Expected SQL error"); return
        }
        let marker = try #require(IndexTextAreaDiagnosticMarker(diagnostic: diagnostic, sourceText: sql))
        #expect(marker.selectionRange == (sql as NSString).range(of: "("))
        #expect(marker.line == 2)
    }

    @Test func decorationAndExplicitNavigationPreserveUndoAndNeverMutateText() throws {
        let (window, editor, gutter) = editorFixture()
        editor.string = "first\n👩‍💻 wrong"
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.testUndo.registerUndo(withTarget: editor) { _ in }
        let controller = IndexTextAreaDiagnosticController()
        let range = (editor.string as NSString).range(of: "wrong")
        let marker = try #require(IndexTextAreaDiagnosticMarker(
            diagnostic: FormatDiagnostic(formatName: "JSON", message: "invalid", line: 2, sourceUTF16Range: range),
            sourceText: editor.string
        ))
        let original = editor.string
        controller.update(marker, requestToken: 0, in: editor, gutter: gutter)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        #expect(gutter.diagnosticLine == 2)
        #expect(editor.layoutManager?.temporaryAttribute(.underlineStyle, atCharacterIndex: range.location, effectiveRange: nil) != nil)
        #expect(editor.textStorage?.attribute(.underlineStyle, at: range.location, effectiveRange: nil) == nil)
        controller.update(marker, requestToken: 1, in: editor, gutter: gutter)
        #expect(editor.selectedRange() == range)
        #expect(window.firstResponder === editor)
        #expect(editor.testUndo.canUndo)
        #expect(editor.string.utf8.elementsEqual(original.utf8))
    }

    @Test func staleCanonicalEquivalentSourceAndIMECannotDecorateOrNavigate() throws {
        let (_, editor, gutter) = editorFixture()
        editor.string = "café"
        let controller = IndexTextAreaDiagnosticController()
        let marker = try #require(IndexTextAreaDiagnosticMarker(
            diagnostic: FormatDiagnostic(formatName: "JSON", message: "invalid", line: 1, sourceUTF16Range: NSRange(location: 0, length: 1)),
            sourceText: editor.string
        ))
        controller.update(marker, requestToken: 0, in: editor, gutter: gutter)
        editor.reportsMarkedText = true
        controller.update(marker, requestToken: 1, in: editor, gutter: gutter)
        #expect(gutter.diagnosticLine == nil)
        #expect(editor.layoutManager?.temporaryAttribute(.underlineStyle, atCharacterIndex: 0, effectiveRange: nil) == nil)
        editor.reportsMarkedText = false
        editor.string = "cafe\u{301}"
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        controller.update(marker, requestToken: 1, in: editor, gutter: gutter)
        #expect(editor.selectedRange() == NSRange(location: 5, length: 0))
        #expect(gutter.diagnosticLine == nil)
    }

    @Test func terminalEmptyLineUsesNativeGeometryAndKeepsEOFNavigationExact() throws {
        for newline in ["\n", "\r\n", "\r"] {
            let (_, editor, gutter) = editorFixture()
            editor.string = "first" + newline + "👩‍💻" + newline
            editor.layoutManager?.ensureLayout(for: try #require(editor.textContainer))
            let terminal = try #require(gutter.terminalLineNumberFragment())
            #expect(terminal.line == 3)
            let manager = try #require(editor.layoutManager)
            #expect(terminal.rect.minY == manager.extraLineFragmentRect.minY + editor.textContainerOrigin.y)
            let marker = try #require(IndexTextAreaDiagnosticMarker(
                diagnostic: FormatDiagnostic(formatName: "JSON", message: "invalid", line: 3),
                sourceText: editor.string
            ))
            let original = editor.string
            let controller = IndexTextAreaDiagnosticController()
            controller.update(marker, requestToken: 1, in: editor, gutter: gutter)
            #expect(gutter.diagnosticLine == terminal.line)
            #expect(editor.selectedRange() == NSRange(location: (original as NSString).length, length: 0))
            #expect(editor.string.utf8.elementsEqual(original.utf8))
        }
    }

    @Test func rejectedNavigationIsNotDeferredOntoANewDiagnostic() throws {
        let (_, editor, gutter) = editorFixture()
        editor.string = "abc"
        let controller = IndexTextAreaDiagnosticController()
        let diagnostic = FormatDiagnostic(formatName: "JSON", message: "invalid", line: 1,
                                          sourceUTF16Range: NSRange(location: 0, length: 1))
        let marker = try #require(IndexTextAreaDiagnosticMarker(diagnostic: diagnostic, sourceText: editor.string))
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        editor.reportsMarkedText = true
        controller.update(marker, requestToken: 1, in: editor, gutter: gutter)
        editor.reportsMarkedText = false
        let newer = try #require(IndexTextAreaDiagnosticMarker(diagnostic: diagnostic, sourceText: editor.string))
        controller.update(newer, requestToken: 1, in: editor, gutter: gutter)
        #expect(editor.selectedRange() == NSRange(location: 3, length: 0))
        controller.update(newer, requestToken: 2, in: editor, gutter: gutter)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 1))
    }

    @Test func realCoordinatorEditClearsMarkerBeforePublishingNewInput() throws {
        weak var coordinator: ToolTextEditor?
        var published = false
        let surface = ToolTextEditor(placeholder: "", semantic: .structuredEditorTransform, lineNumbers: true) { value in
            published = value == "abcd"
            #expect(coordinator?.gutter?.diagnosticLine == nil)
            #expect(coordinator?.textView.layoutManager?.temporaryAttribute(.underlineStyle, atCharacterIndex: 0, effectiveRange: nil) == nil)
        }
        coordinator = surface
        let editor = surface.textView
        editor.string = "abc"
        let gutter = try #require(surface.gutter)
        let marker = try #require(IndexTextAreaDiagnosticMarker(
            diagnostic: FormatDiagnostic(formatName: "JSON", message: "invalid", line: 1, sourceUTF16Range: NSRange(location: 0, length: 1)), sourceText: editor.string
        ))
        surface.updateDiagnostic(marker, requestToken: 0)
        #expect(gutter.diagnosticLine == 1)
        editor.string = "abcd"
        surface.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        #expect(published)
        #expect(gutter.diagnosticLine == nil)
    }

    @Test func sourceRevisionClearsMarkerAndUnmappedDecodedJSONNeverGetsOne() async throws {
        let session = IndexFormatExecutionSession()
        session.schedule(snapshot: "{", sourceText: "{", delay: .zero) { input in
            FormatRunner.run(input) { try JSONFormatting.minify($0) }.binding(text: { $0 })
        }
        try await waitUntil { !session.isRunning }
        #expect(session.diagnosticMarker != nil)
        session.sourceDidChange()
        #expect(session.diagnosticMarker == nil)
        session.schedule(snapshot: "\n{", delay: .zero) { input in
            FormatRunner.run(input) { try JSONFormatting.minify($0) }.binding(text: { $0 })
        }
        try await waitUntil { !session.isRunning }
        #expect(session.diagnostic != nil)
        #expect(session.diagnosticMarker == nil)
    }

    @Test func safeDetailsAreBoundedCopyableAndExcludeSourceExcerpt() {
        let diagnostic = FormatDiagnostic(formatName: "JSON", message: "错误", line: 1,
            excerpt: "PRIVATE_SENTINEL", details: (0..<257).map { "安全提示\($0)" })
        let presentation = IndexDiagnosticPresentation(diagnostic: diagnostic, message: diagnostic.message)
        #expect(presentation.details.count == 257)
        #expect(presentation.copyPayload.contains("安全提示256"))
        #expect(!presentation.copyPayload.contains("PRIVATE_SENTINEL"))
        let overflowing = IndexDiagnosticPresentation(diagnostic: .init(formatName: "", message: "",
            details: Array(repeating: String(repeating: "x", count: 2_000), count: 300)), message: "warning")
        #expect(overflowing.details.count == 257)
        #expect(overflowing.details.allSatisfy { $0.count == 513 })
        #expect(overflowing.omittedCount == 43)
    }

    @Test func errorBorderDelaysEntryAndCancelsOnClearOrDeparture() throws {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        let workbench = IndexFormatWorkbench(owner: controller, onEdit: { _ in }, onClear: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = workbench
        defer { window.contentView = nil; window.close() }
        workbench.setLive(true)
        let layer = try #require(workbench.layer)
        // 固定本地时钟，让清空一定发生在延迟期内，不依赖机器负载。
        layer.speed = 0
        layer.timeOffset = 10
        func show(_ error: Bool) {
            workbench.display(input: "{", output: "", diagnostic: error ? "格式错误" : nil)
        }
        func transition() -> CABasicAnimation? {
            layer.animation(forKey: "borderColor") as? CABasicAnimation
        }

        show(true)
        if !workbench.reduceMotion {
            let fade = try #require(transition())
            #expect(fade.beginTime == 10 + ToolMotion.Duration.errorTintDelay)
            #expect(fade.duration == ToolMotion.Duration.errorTintIn)
            #expect(fade.fillMode == .backwards)
            layer.timeOffset = 10.04
            show(true)
            #expect(transition()?.beginTime == fade.beginTime)
        }
        show(false)
        #expect(transition() == nil)
        #expect(layer.borderColor?.alpha == 0)
        controller.reduceMotion = true
        show(true)
        #expect(transition() == nil)
        #expect(layer.borderWidth == 1)
        #expect(layer.borderColor?.alpha == 0.55)
        let light = layer.borderColor
        window.appearance = NSAppearance(named: .darkAqua)
        #expect(layer.borderColor != light)
        #expect(layer.borderColor?.alpha == 0.55)
        controller.reduceMotion = false
        show(false)
        if !workbench.reduceMotion {
            #expect(transition()?.duration == ToolMotion.Duration.errorTintOut)
        }
        workbench.setLive(false)
        #expect(transition() == nil)
        show(true)
        #expect(transition() == nil)
        workbench.setLive(true)
        show(false)
        window.contentView = nil
        #expect(transition() == nil)
    }

    @Test func hostedWorkbenchCollapsesAbsentDiagnosticAndKeepsEditorIdentity() async throws {
        let controller = ToolPageController(nibName: nil, bundle: nil)
        controller.reduceMotion = true
        let hosting = IndexFormatWorkbench(owner: controller, onEdit: { _ in }, onClear: {})
        hosting.setLive(true)
        hosting.display(input: "draft", output: "result")
        hosting.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
        hosting.layoutSubtreeIfNeeded()
        let editor = try #require(findEditor(hosting))
        let viewport = try #require(editor.enclosingScrollView)
        let originalFrame = viewport.convert(viewport.bounds, to: hosting)
        let originalText = editor.string
        let originalUndoManager = editor.undoManager
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        // The toolbar is 44pt; only the normal 8pt pane inset may follow it.
        let topInset = hosting.isFlipped ? originalFrame.minY : hosting.bounds.maxY - originalFrame.maxY
        #expect(abs(topInset - 52) < 0.5, "No diagnostic must leave no reserved status row")
        for message in ["输入有误", String(repeating: "很长的错误消息", count: 100), ""] {
            hosting.display(input: "draft", output: "result", diagnostic: message.isEmpty ? nil : message)
            try await Task.sleep(for: .milliseconds(60))
            hosting.layoutSubtreeIfNeeded()
            #expect(findEditor(hosting) === editor)
            let frame = viewport.convert(viewport.bounds, to: hosting)
            let expectedHeight = originalFrame.height - (message.isEmpty ? 0 : 36)
            #expect(abs(frame.height - expectedHeight) < 0.5)
            #expect(frame.minX == originalFrame.minX && frame.width == originalFrame.width)
            if message.isEmpty { #expect(frame == originalFrame) }
            #expect(editor.string == originalText)
            #expect(editor.selectedRange() == NSRange(location: 1, length: 2))
            #expect(editor.undoManager === originalUndoManager)
        }
    }

    private func editorFixture() -> (NSWindow, DiagnosticTestTextView, IndexEditorLineNumberGutterView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        let editor = DiagnosticTestTextView(frame: scroll.bounds)
        scroll.documentView = editor
        window.contentView = scroll
        return (window, editor, IndexEditorLineNumberGutterView(scrollView: scroll, textView: editor))
    }

    private func findEditor(_ view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView, editor.isEditable { return editor }
        return view.subviews.lazy.compactMap { findEditor($0) }.first
    }
}

@MainActor private final class DiagnosticTestTextView: NSTextView {
    let testUndo = UndoManager()
    var reportsMarkedText = false
    override var undoManager: UndoManager? { testUndo }
    override func hasMarkedText() -> Bool { reportsMarkedText }
}
