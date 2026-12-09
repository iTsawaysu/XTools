import AppKit

final class IndexTextAreaScrollView: IndexTextViewportScrollView {
    static func make(for textView: IndexCaretTextView, growsWithContent: Bool) -> IndexTextAreaScrollView {
        let scrollView = IndexTextAreaScrollView(frame: .zero)
        scrollView.contentView = IndexLeadingLockedClipView(frame: .zero)
        scrollView.growsWithContent = growsWithContent
        scrollView.documentView = textView
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = !growsWithContent
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = !growsWithContent
        scrollView.verticalScrollElasticity = growsWithContent ? .none : .automatic
        return scrollView
    }

    static func configure(
        _ textView: NSTextView, lineBreakMode: NSLineBreakMode,
        embedsFlat: Bool = false, lineNumbers: Bool = false
    ) {
        textView.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        AppKitTextEditingConfiguration.configurePlainTextEditor(textView)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(
            width: lineNumbers ? IndexEditorLineNumberGutter.width + 13 : 13,
            height: 12
        )
        if embedsFlat || lineNumbers {
            // Keep the editor's visual line rhythm on the output surface's
            // 6pt line spacing so both workbench panes read consistently.
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 6
            textView.defaultParagraphStyle = paragraphStyle
        }

        if let textContainer = textView.textContainer {
            textContainer.widthTracksTextView = false
            textContainer.lineFragmentPadding = 0
            textContainer.lineBreakMode = lineBreakMode
        }
    }

    weak var lineNumberGutter: IndexEditorLineNumberGutterView?
    var growsWithContent = false

    override func synchronizeDocumentGeometry() {
        synchronizeTextGeometry()
        if let gutter = lineNumberGutter, abs(gutter.frame.height - bounds.height) > 0.5 {
            gutter.frame = NSRect(x: 0, y: 0, width: IndexEditorLineNumberGutter.width, height: bounds.height)
        }
        lineNumberGutter?.setNeedsDisplay(lineNumberGutter?.bounds ?? .zero)
    }

    override func scrollWheel(with event: NSEvent) {
        guard growsWithContent else {
            super.scrollWheel(with: event)
            return
        }

        nextResponder?.scrollWheel(with: event)
    }

    func synchronizeTextGeometry() {
        guard let textView = documentView as? NSTextView else { return }

        IndexTextKitGeometry.synchronizeTextGeometry(
            for: textView,
            visibleWidth: contentSize.width,
            minimumHeight: contentSize.height,
            usesViewportLayout: !growsWithContent
        )
    }
}
