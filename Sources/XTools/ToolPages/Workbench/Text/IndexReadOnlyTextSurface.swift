import AppKit
import XToolsCore

/// Markdown 源码使用 TextKit 2 的视口排版，不做截断或样式变换。
final class IndexReadOnlyTextSurface: ToolSurface {
    private let scrollView = IndexReadOnlyTextScrollView(frame: .zero)
    let textView: NSTextView = IndexReadOnlyArrowTextView(usingTextLayoutManager: true)
    private let placeholder: NSTextField
    private let fillsHeight: Bool

    init(text: String, placeholder: String, fillsHeight: Bool = false) {
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.body, color: ToolPalette.textTertiary)
        self.fillsHeight = fillsHeight
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.field
        addSubview(self.placeholder)
        addSubview(scrollView)
        scrollView.contentView = IndexLeadingLockedClipView(frame: .zero)
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: max(1, scrollView.contentSize.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        configure(textView)
        display(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fillsHeight ? 60 : 220)
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        placeholder.frame = NSRect(x: 12, y: 12, width: max(0, bounds.width - 24), height: placeholder.intrinsicContentSize.height)
    }

    func setLive(_ live: Bool) { textView.isSelectable = live }

    func display(_ text: String) {
        placeholder.isHidden = !text.isEmpty
        textView.setAccessibilityHidden(text.isEmpty)
        guard !ExactUTF8Identity.isExactlyEqual(textView.string, text) else { return }

        let selectedRange = textView.selectedRange()
        textView.string = text
        let textLength = (text as NSString).length
        if selectedRange.location != NSNotFound,
           selectedRange.upperBound <= textLength {
            textView.setSelectedRange(selectedRange)
        } else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func configure(_ textView: NSTextView) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.font = ToolFonts.codeBody
        textView.textColor = .secondaryLabelColor
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.lineBreakMode = .byCharWrapping
        textView.insertionPointColor = .controlAccentColor
        AppKitTextEditingConfiguration.configurePlainTextEditor(textView, allowsUndo: false)
    }
}

/// Read-only output: text stays selectable but the pointer stays an arrow.
/// Only editable fields/editors present a text-insertion cursor.
private final class IndexReadOnlyArrowTextView: NSTextView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

private final class IndexReadOnlyTextScrollView: IndexTextViewportScrollView {
    override func synchronizeDocumentGeometry() {
        guard let textView = documentView as? NSTextView else { return }
        let viewportWidth = contentSize.width
        if viewportWidth > 0 && abs(textView.frame.width - viewportWidth) > 0.5 {
            textView.setFrameSize(NSSize(width: viewportWidth, height: textView.frame.height))
        }
    }
}
