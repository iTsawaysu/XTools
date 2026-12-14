import AppKit
import Testing
@testable import XTools
import XToolsCore

@MainActor
@Suite(.serialized)
struct NativeTextBridgeRegressionTests {
    @Test func singleLineBridgePreservesCanonicalEquivalentBytesInBothDirections() async throws {
        var text = "é"
        let host = ToolInputView("") { text = $0 }
        host.display(text)
        let window = makeWindow(host)
        defer { window.close() }
        await settle(host)
        let field = try #require(descendant(NSTextField.self, in: host))
        text = "e\u{301}"
        host.display(text)
        await settle(host)
        #expect(descendant(NSTextField.self, in: host) === field)
        #expect(field.stringValue.utf8.elementsEqual(text.utf8))

        field.stringValue = "é"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(text.utf8.elementsEqual("é".utf8))
    }

    @Test func workspaceScrollRequestReachesNativeViewportWithoutChangingSelection() async throws {
        let text = (0..<250).map { "line \($0)" }.joined(separator: "\n")
        let host = ToolTextEditor(placeholder: "", semantic: .fixedInputWorkspace) { _ in }
        host.display(text)
        let window = makeWindow(host)
        defer { window.close() }
        await settle(host)
        let editor = try #require(descendant(NSTextView.self, in: host))
        let scrollView = try #require(editor.enclosingScrollView)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        scrollView.contentView.scroll(to: .zero)
        let before = scrollView.contentView.bounds.origin.y
        host.scrollToVisibleIfRequested(IndexTextAreaScrollRequest(
            token: 1, utf16Range: NSRange(location: (text as NSString).length - 8, length: 8)
        ))
        await settle(host)
        #expect(scrollView.contentView.bounds.origin.y > before + 100)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        #expect(editor.string.utf8.elementsEqual(text.utf8))
    }

    @Test func singleLineAutoFocusPlacesCaretAtUTF16End() async throws {
        let text = "👩🏽‍💻e\u{301}"
        let host = ToolInputView("") { _ in }
        host.display(text)
        let controller = EntryFocusTestController(view: host, focus: host.field)
        let window = makeWindow(controller.view)
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        defer { window.close() }
        await settle(host)
        let field = try #require(descendant(NSTextField.self, in: host))
        let editor = try #require(field.currentEditor())
        #expect(editor.selectedRange == NSRange(location: (text as NSString).length, length: 0))
    }

    @Test func dateSegmentRefreshPreservesMarkedTextAndSelection() async throws {
        let original = DateOnlyComponents(year: 2026, month: 10, day: 11)
        var input = ControlledDateInput(components: original)
        var commits = 0
        let host = IndexControlledSegmentInput(
            placeholder: "", help: "", read: { input }, write: { input = $0 },
            onCommit: { _ in commits += 1 }, onInvalidPaste: {}
        )
        host.setLive(true)
        let window = makeWindow(host)
        defer { window.close() }
        await settle(host)
        try #require(window.makeFirstResponder(host.field))
        let editor = try #require(host.field.currentEditor() as? IndexControlledSegmentFieldEditor)
        let segment = input.activeSegment
        editor.setMarkedText("pin", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        let marked = editor.markedRange()
        let selection = editor.selectedRange()
        let draft = editor.string
        host.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: host.field))
        host.display(input)
        #expect(editor.hasMarkedText())
        #expect(editor.markedRange() == marked)
        #expect(editor.selectedRange() == selection)
        #expect(editor.string == draft)
        #expect(input.activeSegment == segment)
        #expect(input.components == original)
        #expect(commits == 0)

        editor.unmarkText()
        host.display(input)
        #expect(editor.string == input.displayText)
        #expect(!editor.hasMarkedText())
    }

    @Test func manuallyFocusedDateInputReleasesEditorWhenParked() async throws {
        var input = ControlledDateInput(components: DateOnlyComponents(year: 2026, month: 10, day: 11))
        let host = IndexControlledSegmentInput(
            placeholder: "", help: "", read: { input }, write: { input = $0 }, onCommit: { _ in }, onInvalidPaste: {}
        )
        host.setLive(true)
        let window = makeWindow(host)
        defer { window.close() }
        await settle(host)
        let field = try #require(descendant(IndexControlledSegmentNSTextField.self, in: host))
        try #require(window.makeFirstResponder(field))
        try #require(field.currentEditor() != nil)
        host.setLive(false)
        await settle(host)
        #expect(field.currentEditor() == nil)
        #expect(input.components == DateOnlyComponents(year: 2026, month: 10, day: 11))
    }

    @Test func dateInputPasteRequiresAnActivePageAndItsOwnFocusedEditor() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var input = ControlledDateInput(components: DateOnlyComponents(year: 2026, month: 10, day: 11))
        var otherText = "other editor"
        var committedDates: [Date] = []
        let date = IndexControlledSegmentInput(
            placeholder: "", help: "", read: { input }, write: { input = $0 },
            onCommit: { committedDates.append($0) }, onInvalidPaste: {}
        )
        date.pasteboard = pasteboard
        date.setLive(true)
        let other = ToolInputView("") { otherText = $0 }
        other.display(otherText)
        let host = ToolSurface()
        date.frame = NSRect(x: 0, y: 0, width: 440, height: 38)
        other.frame = NSRect(x: 0, y: 48, width: 440, height: 38)
        host.addSubview(date)
        host.addSubview(other)
        let window = makeWindow(host)
        defer { window.close() }
        await settle(host)
        let field = try #require(descendant(IndexControlledSegmentNSTextField.self, in: host))
        let otherField = try #require(descendants(NSTextField.self, in: host).first { !($0 is IndexControlledSegmentNSTextField) })
        try #require(window.makeFirstResponder(field))
        let previousEditor = try #require(field.currentEditor() as? IndexControlledSegmentFieldEditor)
        let commandV = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9
        ))
        pasteboard.clearContents()
        pasteboard.setString("2025/09/08", forType: .string)
        #expect(field.performKeyEquivalent(with: commandV))
        #expect(input.components == DateOnlyComponents(year: 2025, month: 9, day: 8))
        let acceptedCommitCount = committedDates.count
        #expect(acceptedCommitCount > 0)

        try #require(window.makeFirstResponder(otherField))
        let otherEditor = try #require(otherField.currentEditor())
        pasteboard.clearContents()
        pasteboard.setString("2024/01/02", forType: .string)
        // An active but unfocused field must also decline the window's shortcut traversal.
        #expect(!field.performKeyEquivalent(with: commandV))
        field.paste(nil)
        #expect(!previousEditor.performKeyEquivalent(with: commandV))
        previousEditor.paste(nil)
        #expect(input.components == DateOnlyComponents(year: 2025, month: 9, day: 8))

        date.setLive(false)
        await settle(host)
        #expect(descendant(IndexControlledSegmentNSTextField.self, in: host) === field)
        #expect(window.firstResponder === otherEditor)
        let commitsBeforeHiddenPaste = committedDates.count
        #expect(!field.performKeyEquivalent(with: commandV))
        field.paste(nil)
        #expect(!previousEditor.performKeyEquivalent(with: commandV))
        previousEditor.paste(nil)
        #expect(input.components == DateOnlyComponents(year: 2025, month: 9, day: 8))
        #expect(committedDates.count == commitsBeforeHiddenPaste)
        #expect(window.firstResponder === otherEditor)
        #expect(otherText == "other editor")
    }

    @Test func outOfRangeHumanTimePasteKeepsTheResultAndUsesTheTimestampDiagnostic() async throws {
        let suite = "NativeTimePaste.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DateTimeToolWorkspaceModel.key)
        let before = workspace.humanTimeInput.displayText
        let previousTimestamp = workspace.timestamp
        let controller = DateTimePageController(workspace: workspace)
        controller.pasteboard = pasteboard
        let host = controller.view
        let window = makeWindow(host)
        controller.setEntryGeneration(1)
        defer { controller.setEntryGeneration(0) }
        defer { window.close() }
        await settle(host)
        let field = try #require(descendant(IndexControlledSegmentNSTextField.self, in: host))
        try #require(window.makeFirstResponder(field))
        #expect(pasteboard.setString("9999-12-31T24:00:00Z", forType: .string))

        field.paste(nil)

        #expect(workspace.timestampError == TimestampInterpreter.ValidationIssue.outOfRange.errorDescription)
        #expect(workspace.humanError == nil)
        #expect(workspace.timestamp == previousTimestamp)
        #expect(workspace.humanTimeInput.displayText == before)
    }

    private func makeWindow(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func settle(_ view: NSView) async {
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { descendant(type, in: $0) }.first
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
    }
}
