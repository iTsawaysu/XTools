import AppKit
import XToolsCore

enum IndexControlledSegmentPasteResult {
    case accepted(Date)
    case rejected
    case rejectedOutOfRange(Date)
    case rejectedNonexistentLocalTime
}

protocol IndexControlledSegmentInputSource<Segment> {
    associatedtype Segment

    var displayText: String { get }
    var activeSegment: Segment { get }
    var isFirstSegment: Bool { get }
    var isLastSegment: Bool { get }
    var lastCommitFailedFromNonexistentLocalTime: Bool { get }

    func displayRange(for segment: Segment) -> Range<Int>?
    func segment(containingDisplayOffset offset: Int) -> Segment
    mutating func pasteOutcome(_ text: String, timeZone: TimeZone) -> IndexControlledSegmentPasteResult
    mutating func select(_ segment: Segment)
    mutating func inputCharacter(_ character: Character, timeZone: TimeZone) -> Date?
    mutating func deleteBackward()
    mutating func commitActiveSegment(timeZone: TimeZone) -> Date?
    mutating func movePrevious()
    mutating func moveNext()
}

extension ControlledDateInput: IndexControlledSegmentInputSource {
    var lastCommitFailedFromNonexistentLocalTime: Bool { false }

    mutating func inputCharacter(_ character: Character, timeZone: TimeZone) -> Date? {
        inputCharacter(character, timeZone: timeZone, editingSeed: Date())
    }

    mutating func commitActiveSegment(timeZone: TimeZone) -> Date? {
        commitActiveSegment(timeZone: timeZone, advance: false)
    }

    mutating func pasteOutcome(_ text: String, timeZone: TimeZone) -> IndexControlledSegmentPasteResult {
        switch paste(text, timeZone: timeZone) {
        case .accepted(let date):
            return .accepted(date)
        case .rejected:
            return .rejected
        }
    }
}

extension ControlledHumanTimeInput: IndexControlledSegmentInputSource {
    var lastCommitFailedFromNonexistentLocalTime: Bool {
        lastCommitFailure == .nonexistentLocalTime
    }

    mutating func inputCharacter(_ character: Character, timeZone: TimeZone) -> Date? {
        inputCharacter(character, timeZone: timeZone, editingSeed: Date())
    }

    mutating func commitActiveSegment(timeZone: TimeZone) -> Date? {
        commitActiveSegment(timeZone: timeZone, advance: false)
    }

    mutating func pasteOutcome(_ text: String, timeZone: TimeZone) -> IndexControlledSegmentPasteResult {
        switch paste(text, timeZone: timeZone) {
        case .accepted(let date):
            return .accepted(date)
        case .rejected:
            return .rejected
        case .rejectedOutOfRange(let date):
            return .rejectedOutOfRange(date)
        case .rejectedNonexistentLocalTime:
            return .rejectedNonexistentLocalTime
        }
    }
}

final class IndexControlledSegmentInput<Source: IndexControlledSegmentInputSource>: ToolSurface,
    NSTextFieldDelegate, IndexControlledSegmentFieldHandling {
    let field = IndexControlledSegmentNSTextField(frame: .zero)
    var pasteboard: NSPasteboard?
    private let helpText: String
    private let read: () -> Source
    private let write: (Source) -> Void
    private let onCommit: (Date) -> Void
    private let onInvalidPaste: () -> Void
    private let onNonexistentLocalTime: () -> Void
    private var input: Source {
        get { read() }
        set { write(newValue) }
    }

    init(
        placeholder: String,
        help: String,
        trailingInset: CGFloat = 11,
        read: @escaping () -> Source,
        write: @escaping (Source) -> Void,
        onCommit: @escaping (Date) -> Void,
        onInvalidPaste: @escaping () -> Void,
        onNonexistentLocalTime: @escaping () -> Void = {}
    ) {
        helpText = help
        self.read = read
        self.write = write
        self.onCommit = onCommit
        self.onInvalidPaste = onInvalidPaste
        self.onNonexistentLocalTime = onNonexistentLocalTime
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: placeholder, alignment: .left, contentInsets: .init(leading: 11, trailing: trailingInset)
        )
        field.setAccessibilityHelp(help)
        field.segmentHandler = self
        field.delegate = self
        addSubview(field)
        display(read())
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        field.frame = bounds
    }

    func setLive(_ live: Bool) {
        if !live, let editor = field.currentEditor(), field.window?.firstResponder === editor {
            field.window?.makeFirstResponder(nil)
        }
        field.isPageActive = live
        field.toolTip = live ? helpText : nil
        field.isEditable = live
        field.isSelectable = live
    }

    func display(_ source: Source) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let text = source.displayText
        if field.stringValue != text { field.stringValue = text }
        guard let editor = field.currentEditor(), !text.isEmpty,
              let range = source.displayRange(for: source.activeSegment) else { return }
        editor.selectedRange = NSRange(location: range.lowerBound, length: range.count)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        stroke = ToolPalette.focusRing
        strokeWidth = 1.5
        display(input)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commit()
        display(input)
        stroke = .clear
        strokeWidth = 0
    }

    func controlTextDidChange(_ notification: Notification) {
        display(input)
    }

    private func commit() {
        if let date = input.commitActiveSegment(timeZone: .current) {
            onCommit(date)
        } else if input.lastCommitFailedFromNonexistentLocalTime {
            onNonexistentLocalTime()
        }
    }

    func handleKeyDown(_ event: NSEvent, in textField: IndexControlledSegmentNSTextField) -> Bool {
        guard field.canHandleSegmentCommands else { return false }
        if (textField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !modifiers.contains(.command) else { return false }
        defer { display(input) }
        switch event.keyCode {
        case 48, 123, 124:
            commit()
            let next = event.keyCode == 124 || (event.keyCode == 48 && !modifiers.contains(.shift))
            if next, !input.isLastSegment { input.moveNext() }
            else if !next, !input.isFirstSegment { input.movePrevious() }
            else { return event.keyCode != 48 }
        case 36, 76:
            commit()
            field.window?.makeFirstResponder(nil)
        case 51, 117:
            input.deleteBackward()
        default:
            guard !modifiers.contains(.control), !modifiers.contains(.option),
                  let character = event.charactersIgnoringModifiers?.first else { return true }
            if let date = input.inputCharacter(character, timeZone: .current) {
                onCommit(date)
            } else if input.lastCommitFailedFromNonexistentLocalTime {
                onNonexistentLocalTime()
            }
        }
        return true
    }

    func handlePaste(in textField: IndexControlledSegmentNSTextField) -> Bool {
        guard field.canHandleSegmentCommands else { return false }
        let text = (pasteboard ?? .general).string(forType: .string) ?? ""
        switch input.pasteOutcome(text, timeZone: .current) {
        case .accepted(let date), .rejectedOutOfRange(let date):
            onCommit(date)
        case .rejected:
            onInvalidPaste()
        case .rejectedNonexistentLocalTime:
            onNonexistentLocalTime()
        }
        display(input)
        return true
    }

    func handleClick(atDisplayOffset offset: Int, in textField: IndexControlledSegmentNSTextField) {
        guard field.canHandleSegmentCommands else { return }
        commit()
        let segment = input.segment(containingDisplayOffset: offset)
        input.select(segment)
        display(input)
    }
}

@MainActor
protocol IndexControlledSegmentFieldHandling: AnyObject {
    func handleKeyDown(_ event: NSEvent, in textField: IndexControlledSegmentNSTextField) -> Bool
    func handlePaste(in textField: IndexControlledSegmentNSTextField) -> Bool
    func handleClick(atDisplayOffset offset: Int, in textField: IndexControlledSegmentNSTextField)
}

final class IndexControlledSegmentNSTextField: IndexPaddedTextField {
    var isPageActive = true

    fileprivate var canHandleSegmentCommands: Bool {
        guard isPageActive, let window else { return false }
        if window.firstResponder === self { return true }
        guard let editor = currentEditor() else { return false }
        return window.firstResponder === editor
    }

    override class var cellClass: AnyClass? {
        get { IndexControlledSegmentTextFieldCell.self }
        set {}
    }

    weak var segmentHandler: (any IndexControlledSegmentFieldHandling)? {
        didSet {
            (cell as? IndexControlledSegmentTextFieldCell)?.segmentHandler = segmentHandler
        }
    }

    override func keyDown(with event: NSEvent) {
        guard canHandleSegmentCommands else { return }
        if (currentEditor() as? NSTextView)?.hasMarkedText() == true {
            super.keyDown(with: event)
            return
        }
        if segmentHandler?.handleKeyDown(event, in: self) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard canHandleSegmentCommands else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "v",
           segmentHandler?.handlePaste(in: self) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func paste(_ sender: Any?) {
        guard canHandleSegmentCommands else { return }
        if segmentHandler?.handlePaste(in: self) == true {
            return
        }
    }

    override func mouseDown(with event: NSEvent) {
        let wasEditing = currentEditor() != nil
        super.mouseDown(with: event)
        let offset = displayOffset(for: event)

        if wasEditing {
            segmentHandler?.handleClick(atDisplayOffset: offset, in: self)
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.segmentHandler?.handleClick(atDisplayOffset: offset, in: self)
        }
    }

    private func displayOffset(for event: NSEvent) -> Int {
        guard let editor = currentEditor() as? NSTextView else { return 0 }
        let editorPoint = editor.convert(event.locationInWindow, from: nil)
        let singleLinePoint = NSPoint(x: editorPoint.x, y: editor.bounds.midY)
        let nativeOffset = editor.characterIndexForInsertion(at: singleLinePoint)
        guard nativeOffset != NSNotFound else {
            return editor.selectedRange.location
        }
        return min(nativeOffset, stringValue.utf16.count)
    }
}

final class IndexControlledSegmentTextFieldCell: IndexPaddedTextFieldCell {
    weak var segmentHandler: (any IndexControlledSegmentFieldHandling)? {
        didSet {
            segmentEditor?.segmentHandler = segmentHandler
        }
    }

    private weak var textField: IndexControlledSegmentNSTextField?
    private var segmentEditor: IndexControlledSegmentFieldEditor?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        if let textField = controlView as? IndexControlledSegmentNSTextField {
            self.textField = textField
            segmentHandler = textField.segmentHandler
        }

        if let segmentEditor {
            segmentEditor.textField = textField
            segmentEditor.segmentHandler = segmentHandler
            return segmentEditor
        }

        let editor = IndexControlledSegmentFieldEditor(frame: .zero)
        editor.isFieldEditor = true
        editor.textField = textField
        editor.segmentHandler = segmentHandler
        segmentEditor = editor
        return editor
    }
}

final class IndexControlledSegmentFieldEditor: IndexCaretWideningTextView {
    weak var textField: IndexControlledSegmentNSTextField?
    weak var segmentHandler: (any IndexControlledSegmentFieldHandling)?

    private let boundedUndoManager = UndoManager()
    override var undoManager: UndoManager? { boundedUndoManager }

    override func keyDown(with event: NSEvent) {
        guard let textField, textField.canHandleSegmentCommands, textField.currentEditor() === self else { return }
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        if segmentHandler?.handleKeyDown(event, in: textField) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let textField, textField.canHandleSegmentCommands,
              textField.currentEditor() === self else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "v",
           segmentHandler?.handlePaste(in: textField) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc override func paste(_ sender: Any?) {
        guard let textField, textField.canHandleSegmentCommands,
              textField.currentEditor() === self else { return }
        if segmentHandler?.handlePaste(in: textField) == true {
            return
        }
        super.paste(sender)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        routeClick()
    }

    func routeClick() {
        guard let textField else { return }
        let offset = selectedRange.location
        segmentHandler?.handleClick(atDisplayOffset: offset, in: textField)
    }
}
