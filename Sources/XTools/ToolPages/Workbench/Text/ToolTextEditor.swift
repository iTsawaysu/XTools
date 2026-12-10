import AppKit
import XToolsCore

/// 编辑器沿用工作区滚动语义、TextKit 布局、查找和撤销策略。
final class ToolTextEditor: ToolSurface, NSTextViewDelegate {
    let textView = IndexCaretTextView(frame: .zero)
    private let scrollView: IndexTextAreaScrollView
    private let placeholder: NSTextField
    var onNaturalHeightChange: (() -> Void)?
    private let undo = IndexPrivateUndoStack()
    private let onEdit: (String) -> Void

    init(placeholder: String, semantic: IndexWorkspaceSemantic, onEdit: @escaping (String) -> Void) {
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.body, color: ToolPalette.textTertiary)
        self.onEdit = onEdit
        scrollView = IndexTextAreaScrollView.make(
            for: textView, growsWithContent: semantic.resolvedWorkspace.textArea.expandsWithContent
        )
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.field
        IndexTextAreaScrollView.configure(textView, lineBreakMode: semantic.behavior.semanticLineBreakMode)
        textView.delegate = self
        textView.setAccessibilityPlaceholderValue(placeholder)
        textView.onCompositionChange = { [weak self] composing in
            guard let self else { return }
            self.placeholder.isHidden = composing || !self.textView.string.isEmpty
        }
        addSubview(self.placeholder)
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        placeholder.frame = CGRect(x: 11, y: 12, width: max(0, bounds.width - 26),
                                   height: placeholder.intrinsicContentSize.height)
    }

    func naturalHeight(width: CGFloat, minimum: CGFloat) -> CGFloat {
        guard width > 0 else { return minimum }
        IndexTextKitGeometry.synchronizeTextGeometry(
            for: textView, visibleWidth: width, minimumHeight: minimum
        )
        return max(minimum, textView.frame.height)
    }

    func display(_ value: String) {
        guard !textView.hasMarkedText() else { return }
        placeholder.isHidden = !value.isEmpty
        guard !ExactUTF8Identity.isExactlyEqual(textView.string, value) else { return }
        let selection = textView.selectedRanges
        textView.setStringWithoutUndoRegistration(value)
        let end = (value as NSString).length
        let valid = selection.filter { $0.rangeValue.upperBound <= end }
        textView.selectedRanges = valid.isEmpty ? [NSValue(range: NSRange(location: end, length: 0))] : valid
        updateGeometry()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo.manager }

    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = !textView.string.isEmpty || textView.hasMarkedText()
        onEdit(textView.string)
        updateGeometry()
    }

    private func updateGeometry() {
        if scrollView.growsWithContent {
            onNaturalHeightChange?()
        } else {
            scrollView.synchronizeTextGeometry()
            IndexTextAreaScrollPositioning.revealInsertionPoint(in: textView, growsWithContent: false)
        }
    }
}
