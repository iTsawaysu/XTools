import AppKit

final class IndexTextAreaScrollView: IndexTextViewportScrollView {
    static func make(for textView: IndexCaretTextView, growsWithContent: Bool) -> IndexTextAreaScrollView {
        let scrollView = IndexTextAreaScrollView(frame: .zero)
        scrollView.growsWithContent = growsWithContent
        scrollView.install(textView, growsWithContent: growsWithContent)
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

fileprivate extension IndexTextViewportScrollView {
    func install(_ textView: IndexCaretTextView, growsWithContent: Bool) {
        contentView = IndexLeadingLockedClipView(frame: .zero)
        documentView = textView
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false

        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = !growsWithContent
        hasHorizontalScroller = false
        autohidesScrollers = !growsWithContent
        verticalScrollElasticity = growsWithContent ? .none : .automatic
    }
}

final class IndexTextKit2ViewportScrollView: IndexTextViewportScrollView {
    static func make(for textView: IndexCaretTextView) -> IndexTextKit2ViewportScrollView {
        let scrollView = IndexTextKit2ViewportScrollView(frame: .zero)
        scrollView.install(textView, growsWithContent: false)
        scrollView.autohidesScrollers = false
        return scrollView
    }

    static func configure(_ textView: NSTextView, lineBreakMode: NSLineBreakMode) {
        IndexTextAreaScrollView.configure(textView, lineBreakMode: lineBreakMode)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: max(1, textView.bounds.width), height: .greatestFiniteMagnitude)
    }

    override func synchronizeDocumentGeometry() {
        guard let textView = documentView as? NSTextView else { return }

        let viewportSize = contentSize
        textView.minSize = NSSize(width: 0, height: viewportSize.height)
        if textView.frame.width <= 0
            || abs(textView.frame.width - viewportSize.width) > 0.5
            || textView.frame.height < viewportSize.height
        {
            textView.setFrameSize(NSSize(
                width: viewportSize.width,
                height: max(viewportSize.height, textView.frame.height)
            ))
        }
    }
}
