import AppKit
import XToolsCore

/// 编辑器沿用工作区滚动语义、TextKit 布局、查找和撤销策略。
final class ToolTextEditor: ToolSurface, NSTextViewDelegate {
    let textView: IndexCaretTextView
    private let scrollView: IndexTextViewportScrollView
    let growsWithContent: Bool
    let renderingMode: IndexTextAreaRenderingMode
    let diagnosticController = IndexTextAreaDiagnosticController()
    private(set) weak var gutter: IndexEditorLineNumberGutterView?
    var inputPolicy: IndexTextAreaInputPolicy? {
        didSet { undo.configureLevels(inputPolicy?.undoLevels) }
    }
    private var caretPlacement = IndexTextAreaCaretPlacementState()
    private var appliedHighlights: IndexTextAreaTemporaryHighlights?
    private var processedScrollToken: Int?
    private let placeholder: NSTextField
    var onNaturalHeightChange: (() -> Void)?
    private let undo = IndexPrivateUndoStack()
    private let onEdit: (String) -> Void

    init(placeholder: String, semantic: IndexWorkspaceSemantic, renderingMode: IndexTextAreaRenderingMode? = nil,
         lineNumbers: Bool = false, onEdit: @escaping (String) -> Void) {
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.body, color: ToolPalette.textTertiary)
        self.onEdit = onEdit
        let area = semantic.resolvedWorkspace.textArea
        self.renderingMode = renderingMode ?? area.renderingMode
        growsWithContent = self.renderingMode == .measuredContent && area.expandsWithContent
        let lineBreakMode = semantic.behavior.semanticLineBreakMode
        if self.renderingMode == .textKit2Viewport {
            textView = IndexCaretTextView(usingTextLayoutManager: true)
            scrollView = IndexTextKit2ViewportScrollView.make(for: textView)
            IndexTextKit2ViewportScrollView.configure(textView, lineBreakMode: lineBreakMode)
        } else {
            textView = IndexCaretTextView(frame: .zero)
            scrollView = IndexTextAreaScrollView.make(for: textView, growsWithContent: growsWithContent)
            IndexTextAreaScrollView.configure(textView, lineBreakMode: lineBreakMode, lineNumbers: lineNumbers)
        }
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.field
        if lineNumbers, let measured = scrollView as? IndexTextAreaScrollView {
            let column = IndexEditorLineNumberGutterView(scrollView: measured, textView: textView)
            column.autoresizingMask = [.height]
            measured.addSubview(column)
            measured.lineNumberGutter = column
            gutter = column
        }
        textView.delegate = self
        textView.setAccessibilityLabel(placeholder)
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
        let leading = textView.textContainerInset.width
        placeholder.frame = CGRect(x: leading, y: 12, width: max(0, bounds.width - leading - 13),
                                   height: placeholder.intrinsicContentSize.height)
    }

    func naturalHeight(width: CGFloat, minimum: CGFloat) -> CGFloat {
        guard width > 0 else { return minimum }
        IndexTextKitGeometry.synchronizeTextGeometry(
            for: textView, visibleWidth: width, minimumHeight: minimum
        )
        return max(minimum, textView.frame.height)
    }

    func setPlaceholder(_ value: String) {
        placeholder.stringValue = value
        textView.setAccessibilityPlaceholderValue(value)
        needsLayout = true
    }

    /// 明确清空时终止当前组字。普通模型同步仍保留正在编辑的标记文本。
    func clear() {
        if textView.hasMarkedText() { textView.unmarkText() }
        textView.invalidateDroppedFile()
        display("")
        undo.manager.removeAllActions()
    }

    func display(_ value: String) {
        guard !textView.hasMarkedText() else { return }
        placeholder.isHidden = !value.isEmpty
        guard !ExactUTF8Identity.isExactlyEqual(textView.string, value) else { return }
        textView.invalidateDroppedFile()
        clearDecorations()
        let selection = textView.selectedRanges
        textView.setStringWithoutUndoRegistration(value)
        let end = (value as NSString).length
        let valid = selection.filter { $0.rangeValue.upperBound <= end }
        textView.selectedRanges = valid.isEmpty ? [NSValue(range: NSRange(location: end, length: 0))] : valid
        updateGeometry()
    }

    func updateDiagnostic(_ marker: IndexTextAreaDiagnosticMarker?, requestToken: Int) {
        guard renderingMode == .measuredContent else { return }
        diagnosticController.update(marker, requestToken: requestToken, in: textView, gutter: gutter)
    }

    func placeCaretAtEndIfRequested(_ token: Int?) {
        guard let selection = caretPlacement.selectionRange(
            requestToken: token, text: textView.string, hasMarkedText: textView.hasMarkedText()
        ) else { return }
        textView.setSelectedRange(selection)
        IndexTextAreaScrollPositioning.revealInsertionPoint(in: textView, growsWithContent: growsWithContent)
    }

    func refreshTemporaryHighlights(_ highlights: IndexTextAreaTemporaryHighlights?) {
        // 实测高度编辑器首次访问 layoutManager 时才切入 TextKit 1，固定视口须保持 TextKit 2。
        guard renderingMode == .measuredContent, highlights != appliedHighlights else { return }
        appliedHighlights = IndexTextAreaTemporaryHighlightRenderer.apply(highlights, to: textView) ? highlights : nil
    }

    func scrollToVisibleIfRequested(_ request: IndexTextAreaScrollRequest?) {
        guard let request, request.token != processedScrollToken else { return }
        processedScrollToken = request.token
        let range = request.utf16Range
        let length = (textView.string as NSString).length
        guard range.location >= 0, range.location <= length, range.length >= 0,
              range.length <= length - range.location else { return }
        textView.scrollRangeToVisible(range)
        // 布局初次完成后再定位一次，避免旧请求在编辑或连续切换匹配时抢回滚动位置。
        DispatchQueue.main.async { [weak self] in
            guard let self, processedScrollToken == request.token,
                  range.upperBound <= (textView.string as NSString).length else { return }
            textView.scrollRangeToVisible(range)
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard inputPolicy?.allowsChange(in: textView.string, range: range, replacement: replacementString) != false
        else { return false }
        diagnosticController.clear(in: textView, gutter: gutter)
        return true
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo.manager }

    func textDidChange(_ notification: Notification) {
        clearDecorations()
        placeholder.isHidden = !textView.string.isEmpty || textView.hasMarkedText()
        onEdit(textView.string)
        updateGeometry()
    }

    private func clearDecorations() {
        diagnosticController.clear(in: textView, gutter: gutter)
        if appliedHighlights != nil {
            IndexTextAreaTemporaryHighlightRenderer.clear(in: textView)
            appliedHighlights = nil
        }
        processedScrollToken = nil
    }

    private func updateGeometry() {
        gutter?.refresh()
        if growsWithContent {
            onNaturalHeightChange?()
        } else {
            scrollView.synchronizeGeometryIfNeeded()
            IndexTextAreaScrollPositioning.revealInsertionPoint(in: textView, growsWithContent: false)
        }
    }
}
