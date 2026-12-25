import AppKit
import XToolsCore

enum IndexDiffEditorMetrics {
    static let rulerWidth: CGFloat = 44
    static let textInset = NSSize(width: rulerWidth + 13, height: 14)
    static let paneGap: CGFloat = 8
    static let paneCornerRadius: CGFloat = ToolMetrics.CornerRadius.field
    static let trailingReadingGuard: CGFloat = 16
    static let placeholderTrailing: CGFloat = trailingReadingGuard
    static let placeholderTopInset: CGFloat = textInset.height + 1
    static let lineNumberLeadingPadding: CGFloat = 6
    static let lineNumberTrailingPadding: CGFloat = 10
    static let gutterAccentWidth: CGFloat = 2
    static let gutterAccentLeadingPadding: CGFloat = 4
    static let gutterAccentVerticalInset: CGFloat = 3
    static let gutterAccentMinHeight: CGFloat = 8
}

class IndexEditableDiffScrollHostView: NSView {
    let outerScrollView = NSScrollView(frame: .zero)
    let documentView = IndexDiffScrollDocumentView(frame: .zero)
    var onLayout: (() -> Void)?
    var onNavigateDifference: ((Bool) -> Void)?
    var isPageActive = true {
        didSet {
            guard !isPageActive,
                  let responder = window?.firstResponder as? NSView,
                  responder.isDescendant(of: self) else { return }
            window?.makeFirstResponder(nil)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isPageActive else { return false }
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.option, .command] {
            if event.charactersIgnoringModifiers == UnicodeScalar(NSDownArrowFunctionKey).map(String.init) {
                onNavigateDifference?(true)
                return true
            }
            if event.charactersIgnoringModifiers == UnicodeScalar(NSUpArrowFunctionKey).map(String.init) {
                onNavigateDifference?(false)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    var splitView = IndexEditableDiffPanePairView() {
        didSet {
            oldValue.removeFromSuperview()
            installSplitView()
        }
    }

    var contentHeight: CGFloat = 0 {
        didSet {
            guard abs(contentHeight - oldValue) > 0.5 else {
                return
            }

            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        outerScrollView.frame = bounds
        let viewportSize = outerScrollView.contentSize
        let height = max(viewportSize.height, contentHeight)
        documentView.frame = NSRect(origin: .zero, size: NSSize(width: viewportSize.width, height: height))
        splitView.frame = documentView.bounds
        onLayout?()
    }

    private func configure() {
        wantsLayer = true
        layer?.masksToBounds = true

        outerScrollView.borderType = .noBorder
        outerScrollView.drawsBackground = false
        outerScrollView.contentView = IndexLeadingLockedClipView(frame: .zero)
        outerScrollView.hasVerticalScroller = true
        outerScrollView.hasHorizontalScroller = false
        outerScrollView.autohidesScrollers = true
        outerScrollView.horizontalScrollElasticity = .none
        outerScrollView.documentView = documentView

        addSubview(outerScrollView)
        installSplitView()
    }

    private func installSplitView() {
        splitView.autoresizingMask = [.width, .height]
        documentView.addSubview(splitView)
    }
}

final class IndexDiffScrollDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class IndexDiffEditorScrollView: IndexTextViewportScrollView {
    weak var forwardingScrollView: NSScrollView?
    var trailingReadingGuard = IndexDiffEditorMetrics.trailingReadingGuard
    var minimumDocumentHeight: CGFloat = 0

    override func layoutSynchronizeStep() {
        synchronizeTextGeometry()
    }

    override func synchronizeDocumentGeometry() {
        synchronizeTextGeometry()
    }

    override func scrollWheel(with event: NSEvent) {
        forwardingScrollView?.scrollWheel(with: event)
    }

    private func synchronizeTextGeometry() {
        guard let textView = documentView as? NSTextView else {
            return
        }

        IndexDiffTextLayoutGeometry.synchronizeTextGeometry(
            for: textView,
            visibleWidth: contentSize.width,
            minimumHeight: max(contentSize.height, minimumDocumentHeight),
            trailingReadingGuard: trailingReadingGuard
        )
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let tv = documentView as? IndexDiffTextView, tv.onFileDrop != nil, IndexCaretTextView.hasDroppableFile(sender) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let tv = documentView as? IndexDiffTextView, tv.onFileDrop != nil, IndexCaretTextView.hasDroppableFile(sender) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let tv = documentView as? IndexDiffTextView, tv.performFileDrop(from: sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }
}

final class IndexEditableDiffPanePairView: NSView {
    override var isFlipped: Bool { true }
    private weak var leftPane: NSView?
    private weak var rightPane: NSView?

    func installPanes(_ left: NSView, _ right: NSView) {
        leftPane = left
        rightPane = right
        addSubview(left)
        addSubview(right)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let gap = IndexDiffEditorMetrics.paneGap
        let paneWidth = max(0, (bounds.width - gap) / 2)
        leftPane?.frame = NSRect(x: 0, y: 0, width: paneWidth, height: bounds.height)
        rightPane?.frame = NSRect(x: paneWidth + gap, y: 0, width: max(0, bounds.width - paneWidth - gap), height: bounds.height)
    }
}

final class IndexDiffEditorPaneView: NSView {
    override var isFlipped: Bool { true }
    private weak var scrollView: NSView?
    private weak var lineNumberView: NSView?
    private weak var placeholderLabel: NSTextField?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func installContent(scrollView: NSView, lineNumberView: NSView, placeholderLabel: NSTextField) {
        self.scrollView = scrollView
        self.lineNumberView = lineNumberView
        self.placeholderLabel = placeholderLabel
        addSubview(scrollView)
        addSubview(lineNumberView)
        addSubview(placeholderLabel)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scrollView?.frame = bounds
        lineNumberView?.frame = NSRect(x: 0, y: 0, width: IndexDiffEditorMetrics.rulerWidth, height: bounds.height)
        if let placeholderLabel {
            let x = IndexDiffEditorMetrics.textInset.width
            let maxW = max(0, bounds.width - x - IndexDiffEditorMetrics.placeholderTrailing)
            let size = placeholderLabel.toolFittingSize
            placeholderLabel.frame = NSRect(
                x: x,
                y: IndexDiffEditorMetrics.placeholderTopInset,
                width: min(size.width, maxW),
                height: size.height
            )
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = IndexDiffEditorMetrics.paneCornerRadius
        layer?.backgroundColor = IndexDiffNSPalette.editorBackground(for: effectiveAppearance).cgColor
        layer?.borderWidth = 0
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayer()
    }
}
