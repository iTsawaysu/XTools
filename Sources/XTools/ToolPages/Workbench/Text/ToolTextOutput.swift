import AppKit
import XToolsCore

/// 固定工作区按可视范围排版，页面滚动的结果按内容测量。复制始终使用完整原文。
final class ToolTextOutput: ToolSurface {
    let textView: IndexCaretTextView
    private let scroll: IndexTextViewportScrollView
    private let placeholder: NSTextField
    private let highlighting: IndexViewportHighlighting?
    var onNaturalHeightChange: (() -> Void)?

    init(placeholder: String, semantic: IndexWorkspaceSemantic, json: Bool = false) {
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.body, color: ToolPalette.textTertiary)
        let behavior = semantic.behavior
        if behavior.outputScrollsInternally {
            textView = IndexCaretTextView(usingTextLayoutManager: true)
            scroll = IndexTextKit2ViewportScrollView.make(for: textView)
            IndexTextKit2ViewportScrollView.configure(textView, lineBreakMode: behavior.semanticLineBreakMode)
            scroll.autohidesScrollers = true
        } else {
            textView = IndexCaretTextView(frame: .zero)
            scroll = IndexTextAreaScrollView.make(for: textView, growsWithContent: true)
            IndexTextAreaScrollView.configure(textView, lineBreakMode: behavior.semanticLineBreakMode, lineNumbers: json)
        }
        highlighting = json ? IndexViewportHighlighting() : nil
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.field
        textView.isEditable = false
        textView.isSelectable = false
        textView.allowsUndo = false
        textView.textColor = .secondaryLabelColor
        textView.setAccessibilityLabel(placeholder)
        textView.setAccessibilityPlaceholderValue(placeholder)
        addSubview(self.placeholder)
        addSubview(scroll)
        if let highlighting, let scroll = scroll as? IndexTextAreaScrollView {
            let gutter = IndexEditorLineNumberGutterView(scrollView: scroll, textView: textView)
            gutter.autoresizingMask = [.height]
            gutter.isHidden = true
            scroll.addSubview(gutter)
            scroll.lineNumberGutter = gutter
            highlighting.install(scrollView: scroll, textView: textView, syntax: .json,
                                 baseAttributes: [.font: ToolFonts.codeBody, .foregroundColor: NSColor.labelColor,
                                                  .paragraphStyle: textView.defaultParagraphStyle ?? NSParagraphStyle.default])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) { textView.isSelectable = live }

    func setPlaceholder(_ value: String) {
        placeholder.stringValue = value
        textView.setAccessibilityPlaceholderValue(value)
        needsLayout = true
    }

    func display(_ text: String) {
        placeholder.isHidden = !text.isEmpty
        (scroll as? IndexTextAreaScrollView)?.lineNumberGutter?.isHidden = text.isEmpty
        textView.setAccessibilityHidden(text.isEmpty)
        guard !ExactUTF8Identity.isExactlyEqual(textView.string, text) else { return }
        let selected = textView.selectedRange()
        textView.string = text
        if selected.location != NSNotFound, selected.upperBound <= (text as NSString).length {
            textView.setSelectedRange(selected)
        } else {
            textView.setSelectedRange(.init(location: 0, length: 0))
        }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        if let highlighting {
            let utf8Count = text.utf8.count
            let withinHighlightLimit = utf8Count <= 200_000
                || (utf8Count <= 800_000 && text.count <= 200_000)
            highlighting.contentChanged(text: text, syntax: withinHighlightLimit ? .json : nil)
            (scroll as? IndexTextAreaScrollView)?.lineNumberGutter?.refresh()
        }
        needsLayout = true
        onNaturalHeightChange?()
    }

    func naturalHeight(width: CGFloat, minimum: CGFloat) -> CGFloat {
        guard width > 0, scroll is IndexTextAreaScrollView else { return minimum }
        IndexTextKitGeometry.synchronizeTextGeometry(for: textView, visibleWidth: width, minimumHeight: minimum)
        return max(minimum, textView.frame.height)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        placeholder.frame = NSRect(x: 12, y: 12, width: max(0, bounds.width - 24), height: placeholder.intrinsicContentSize.height)
        highlighting?.highlightVisibleIfNeeded()
    }
}
