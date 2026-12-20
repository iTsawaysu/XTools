import AppKit
import XToolsCore

/// Native text, empty placeholders and status footers share one reading edge.
private enum IndexCodeViewerLayout {
    static let horizontalInset: CGFloat = 13

    static func leadingInset(lineNumbers: Bool) -> CGFloat {
        horizontalInset + (lineNumbers ? IndexEditorLineNumberGutter.width : 0)
    }
}

/// 编辑器随内容更新而复用。巨型段落默认只排版安全前缀，复制和导出仍取完整原文。
final class IndexCodeViewerSurface: ToolSurface {
    private let textView = IndexCodeViewerTextViewInternal(frame: .zero)
    private let scrollView = IndexCodeViewerScrollView(frame: .zero)
    private let highlighting = IndexViewportHighlighting()
    private let placeholder: NSTextField
    private let lineNumbers: Bool
    private let minimum: CGFloat
    let lineBreakMode: NSLineBreakMode
    weak var owner: ToolPageController?
    private var source = ""
    private var syntax: IndexSyntaxKind?
    private var previewCount: Int?
    private var limited = false
    private let footer = ToolSurface()
    private let glass = NSVisualEffectView()
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        didSet {
            glass.isHidden = reduceTransparency
            footer.fill = reduceTransparency ? ToolPalette.editorBackground : .clear
        }
    }
    private let rule = ToolSurface()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private lazy var copy: ToolActionButton = ToolActionButton("复制全文", style: .secondary) { [weak self] in
        guard let self else { return }
        if let owner = self.owner {
            owner.copyText(self.source, from: self.copy)
        } else if IndexPasteboard.copyString(self.source, to: nil) {
            self.copy.confirmCopy()
        }
    }
    private lazy var load = ToolActionButton("载入全文", style: .secondary) { [weak self] in
        self?.installSource(permitsFullText: true)
    }

    init(text: String, placeholder: String = IndexEmptyStateCopy.outputWillShowHere,
         lineNumbers: Bool = true, syntax: IndexSyntaxKind? = nil, fillsHeight: Bool = true,
         minHeight: CGFloat = 220, lineBreakMode: NSLineBreakMode = .byCharWrapping, embedsFlat: Bool = false) {
        self.lineNumbers = lineNumbers
        self.lineBreakMode = lineBreakMode
        self.minimum = fillsHeight ? 60 : minHeight
        self.placeholder = .toolLabel(placeholder, font: ToolFonts.codeBody, color: ToolPalette.textTertiary)
        super.init(frame: .zero)
        if !embedsFlat {
            radius = ToolMetrics.CornerRadius.field
            fill = ToolPalette.editorBackground
            stroke = .clear
            strokeWidth = 0
        }
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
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
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear

        configure(textView)
        textView.onEffectiveAppearanceChange = { [weak highlighting] in
            highlighting?.resetAppliedTokens()
        }

        if lineNumbers {
            let gutter = IndexEditorLineNumberGutterView(scrollView: scrollView, textView: textView)
            gutter.autoresizingMask = [.height]
            scrollView.addSubview(gutter)
            scrollView.lineNumberGutter = gutter
        }

        highlighting.onDegradationChange = { [weak self] limited in
            self?.limited = limited
            self?.updateFooter()
        }
        highlighting.install(scrollView: scrollView, textView: textView, syntax: syntax,
                             baseAttributes: Self.baseAttributes(lineSpacing: 6))
        scrollView.onViewportSizeChange = { [weak highlighting] in
            Task { @MainActor in highlighting?.highlightVisibleIfNeeded() }
        }
        glass.isHidden = reduceTransparency
        footer.fill = reduceTransparency ? ToolPalette.editorBackground : .clear
        glass.blendingMode = .withinWindow
        glass.material = .underWindowBackground
        glass.state = .active
        glass.setAccessibilityElement(false)
        rule.fill = ToolPalette.border
        rule.strokeWidth = 0
        rule.setAccessibilityElement(false)
        notice.font = ToolFonts.caption()
        notice.textColor = ToolPalette.textSecondary
        load.setAccessibilityHelp("全文排版可能需要较长时间")
        addSubview(footer)
        for view in [glass, rule, notice, copy, load] as [NSView] { footer.addSubview(view) }
        source = text
        self.syntax = syntax
        installSource(permitsFullText: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: minimum) }

    func setLive(_ live: Bool) {
        textView.isSelectable = live
        copy.isEnabled = live
        load.isEnabled = live
    }

    func display(_ text: String, syntax: IndexSyntaxKind?) {
        let changed = !ExactUTF8Identity.isExactlyEqual(text, source)
        guard changed || syntax != self.syntax else { return }
        source = text
        self.syntax = syntax
        installSource(permitsFullText: !changed && previewCount == nil)
    }

    private func installSource(permitsFullText: Bool) {
        let plan = IndexCodePreviewPlan.make(text: source, permitsFullText: permitsFullText)
        let selection = textView.selectedRanges
        previewCount = plan.previewCharacterCount
        copy.resetCopyFeedback()
        placeholder.isHidden = !source.isEmpty
        textView.setAccessibilityHidden(source.isEmpty)
        applyContent(plan.displayedText, to: textView)
        let length = (plan.displayedText as NSString).length
        let ranges = selection.filter { $0.rangeValue.location != NSNotFound && $0.rangeValue.upperBound <= length }
        if !ranges.isEmpty { textView.selectedRanges = ranges }
        scrollView.synchronizeGeometryIfNeeded()
        // applyContent 已整篇写入 baseAttributes，此处跳过冗余的全文档二次 setAttributes。
        highlighting.contentChanged(text: plan.displayedText, syntax: syntax, alreadyHasBaseAttributes: true)
        scrollView.lineNumberGutter?.refresh()
        updateFooter()
    }

    private func updateFooter() {
        let preview = previewCount != nil
        footer.isHidden = !preview && (!limited || source.isEmpty)
        copy.isHidden = !preview
        load.isHidden = !preview
        defer { needsLayout = true }
        guard !footer.isHidden else { return }
        let message = previewCount.map { "预览前 \($0) 个字符；选择与查找仅限预览" }
            ?? "部分内容已简化着色；仍可选择和复制全文"
        let content = NSMutableAttributedString()
        let config = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.small, weight: .medium)
            .applying(.init(paletteColors: [ToolPalette.textSecondary]))
        if let icon = NSImage(systemSymbolName: preview ? "eye" : "paintpalette", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let attachment = NSTextAttachment()
            attachment.image = icon
            attachment.bounds = NSRect(origin: NSPoint(x: 0, y: -2), size: icon.size)
            content.append(NSAttributedString(attachment: attachment))
            content.append(NSAttributedString(string: "  "))
        }
        content.append(NSAttributedString(string: message, attributes: [
            .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textSecondary
        ]))
        notice.attributedStringValue = content
        notice.setAccessibilityLabel(message)
    }

    override func layout() {
        super.layout()
        let x = IndexCodeViewerLayout.leadingInset(lineNumbers: lineNumbers)
        let width = max(0, bounds.width - x - IndexCodeViewerLayout.horizontalInset)
        placeholder.frame = NSRect(x: x, y: 12, width: width, height: placeholder.intrinsicContentSize.height)
        scrollView.frame = bounds
        var height: CGFloat = 0
        if !footer.isHidden {
            let measured = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: 1000))
            let padding = ToolMetrics.Spacing.sm
            notice.frame = NSRect(x: x, y: padding, width: width, height: ceil(measured?.height ?? 20))
            height = notice.frame.maxY + padding
            if !copy.isHidden {
                // 原生标签的文字边界内收 1pt，按钮的可操作边界外扩 1pt，按实际阅读边缘对齐。
                let actionX = notice.frame.minX + 2
                copy.frame = NSRect(origin: NSPoint(x: actionX, y: notice.frame.maxY + 4), size: copy.intrinsicContentSize)
                load.frame = NSRect(origin: NSPoint(x: copy.frame.maxX + 8, y: copy.frame.minY), size: load.intrinsicContentSize)
                height = max(copy.frame.maxY, load.frame.maxY) + padding
            }
            footer.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
            glass.frame = footer.bounds
            rule.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 0.5)
        }
        if scrollView.bottomInset != height {
            scrollView.bottomInset = height
            scrollView.synchronizeTextGeometry()
        }
        highlighting.highlightVisibleIfNeeded()
    }

    private func configure(_ textView: NSTextView) {
        IndexNativeViewportLayout.configure(textView)
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        AppKitTextEditingConfiguration.configurePlainTextEditor(textView, allowsUndo: false)

        let font = ToolFonts.codeBody
        if textView.font != font { textView.font = font }
        // The attributed document owns its colors. Setting textColor again
        // would erase token colors during an unrelated layout update.
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 6
        if textView.defaultParagraphStyle != paragraphStyle {
            textView.defaultParagraphStyle = paragraphStyle
        }

        textView.textContainerInset = NSSize(
            width: IndexCodeViewerLayout.leadingInset(lineNumbers: lineNumbers),
            height: 12
        )

        if let textContainer = textView.textContainer {
            textContainer.widthTracksTextView = false
            textContainer.lineFragmentPadding = 0
            textContainer.lineBreakMode = lineBreakMode
        }
    }

    /// The explicit preview policy owns the displayed document. Toolbar copy
    /// and export continue to use the complete formatter result.
    private func applyContent(_ displayedText: String, to textView: NSTextView) {
        let attributed = NSAttributedString(string: displayedText, attributes: Self.baseAttributes(lineSpacing: 6))
        textView.textStorage?.setAttributedString(attributed)
    }

    private static func baseAttributes(lineSpacing: CGFloat) -> [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        return [
            .font: ToolFonts.codeBody,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: ToolPalette.textSecondary
        ]
    }
}

private final class IndexCodeViewerTextViewInternal: NSTextView, IndexAsymmetricTextContainerSurface {
    var leadingTextContainerInset: CGFloat {
        textContainerInset.width
    }

    /// Read-only viewer: keep selection, drop the I-beam so the cursor only
    /// signals editable surfaces.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    var onEffectiveAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?()
    }
}

private final class IndexCodeViewerScrollView: NSScrollView {
    weak var lineNumberGutter: IndexEditorLineNumberGutterView?
    var onViewportSizeChange: (() -> Void)?
    /// Tail space appended to the scroll document while the glass footer
    /// floats over the viewport, keeping the last line reachable above it.
    var bottomInset: CGFloat = 0
    private var isSynchronizing = false
    private var lastViewportSize: NSSize = .zero

    override func tile() {
        super.tile()
        synchronizeGeometryIfNeeded()
    }

    override func layout() {
        super.layout()
        synchronizeGeometryIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        synchronizeGeometryIfNeeded()
    }

    func synchronizeGeometryIfNeeded() {
        guard !isSynchronizing else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        synchronizeTextGeometry()
        if let gutter = lineNumberGutter, abs(gutter.frame.height - bounds.height) > 0.5 {
            gutter.frame = NSRect(x: 0, y: 0, width: IndexEditorLineNumberGutter.width, height: bounds.height)
        }
        lineNumberGutter?.setNeedsDisplay(lineNumberGutter?.bounds ?? .zero)
        let viewportSize = contentView.bounds.size
        if viewportSize.width > 0, viewportSize.height > 0,
           viewportSize != lastViewportSize,
           let onViewportSizeChange {
            lastViewportSize = viewportSize
            onViewportSizeChange()
        }
    }

    func synchronizeTextGeometry() {
        guard let textView = documentView as? NSTextView else { return }
        IndexTextKitGeometry.synchronizeTextGeometry(
            for: textView,
            visibleWidth: contentSize.width,
            minimumHeight: contentSize.height,
            bottomPadding: bottomInset,
            usesViewportLayout: true
        )
    }
}

/// Colors only the logical lines inside (and near) the current scroll
/// viewport. Per-line tokenizing is stateless, so a partially highlighted
/// document is always visually consistent; lines outside the viewport keep
/// the plain base color until they scroll into view.
@MainActor
final class IndexViewportHighlighting {
    /// Extra fully-colored lines kept above and below the viewport so fast
    /// scrolls reveal pre-highlighted content instead of plain flashes.
    private static let viewportLineMargin = 12

    private weak var scrollView: NSScrollView?
    private weak var textView: NSTextView?
    private var syntax: IndexSyntaxKind?
    private var baseAttributes: [NSAttributedString.Key: Any] = [:]

    /// UTF-16 ranges of each logical line including its trailing newline.
    private var lineRanges: [NSRange] = []
    private var highlightedLines: [Bool] = []
    private var isApplyingAttributes = false
    private var continuationScheduled = false
    private var unhighlightedLineCount = 0
    private var degradationReported = false
    var onDegradationChange: ((Bool) -> Void)?
    private(set) var lastPassUTF16Count = 0
    private(set) var lastPassTokenCount = 0
    private nonisolated(unsafe) var boundsObserver: (any NSObjectProtocol)?

    func install(
        scrollView: NSScrollView,
        textView: NSTextView,
        syntax: IndexSyntaxKind?,
        baseAttributes: [NSAttributedString.Key: Any]
    ) {
        self.scrollView = scrollView
        self.textView = textView
        self.baseAttributes = baseAttributes

        let contentView = scrollView.contentView
        contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                (self?.scrollView as? IndexCodeViewerScrollView)?.synchronizeGeometryIfNeeded()
                self?.highlightVisibleIfNeeded()
            }
        }
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }

    func contentChanged(text: String, syntax: IndexSyntaxKind?, alreadyHasBaseAttributes: Bool = false) {
        self.syntax = syntax
        rebuildLineRanges(for: text)
        resetAppliedTokens(skipBaseAttributeReset: alreadyHasBaseAttributes)
    }

    /// Wipes token colors (appearance flip, syntax change) and re-colors the
    /// visible window from the plain base attributes.
    func resetAppliedTokens(skipBaseAttributeReset: Bool = false) {
        guard let textView else { return }
        if !skipBaseAttributeReset {
            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            textView.textStorage?.setAttributes(baseAttributes, range: fullRange)
        }
        highlightedLines = lineRanges.map { $0.length > IndexSyntaxHighlightBudget.maximumLineUTF16 }
        unhighlightedLineCount = highlightedLines.filter { !$0 }.count
        reportDegradation(syntax != nil && highlightedLines.contains(true))
        highlightVisibleIfNeeded()
    }

    private func rebuildLineRanges(for text: String) {
        guard !text.isEmpty else {
            lineRanges = []
            return
        }
        var ranges: [NSRange] = []
        ranges.reserveCapacity(text.utf8.count / 32 + 1)

        var lineStart = 0
        var offset = 0
        let scannedUTF8: Bool = text.utf8.withContiguousStorageIfAvailable { bytes in
            var i = 0
            let count = bytes.count
            while i < count {
                let b = bytes[i]
                if b < 0x80 {
                    if b == 0x0A {
                        ranges.append(NSRange(location: lineStart, length: offset - lineStart + 1))
                        lineStart = offset + 1
                    }
                    offset += 1
                    i += 1
                } else if (b & 0xE0) == 0xC0 {
                    offset += 1
                    i += 2
                } else if (b & 0xF0) == 0xE0 {
                    offset += 1
                    i += 3
                } else {
                    // 4-byte UTF-8 标量对应 UTF-16 代理对（2 code units）
                    offset += 2
                    i += 4
                }
            }
            return true
        } ?? false

        if !scannedUTF8 {
            for unit in text.utf16 {
                if unit == 0x000A {
                    ranges.append(NSRange(location: lineStart, length: offset - lineStart + 1))
                    lineStart = offset + 1
                }
                offset += 1
            }
        }
        let totalLength = offset
        if lineStart <= totalLength {
            ranges.append(NSRange(location: lineStart, length: totalLength - lineStart))
        }
        lineRanges = ranges
    }

    func highlightVisibleIfNeeded() {
        guard !isApplyingAttributes, unhighlightedLineCount > 0 else { return }
        guard let scrollView, let textView, let syntax,
              !lineRanges.isEmpty,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let textStorage = textView.textStorage else {
            return
        }

        let visibleRect = scrollView.contentView.bounds
        guard visibleRect.height > 0 else { return }
        let origin = textView.textContainerOrigin
        let containerRect = NSRect(
            x: visibleRect.minX - origin.x,
            y: visibleRect.minY - origin.y,
            width: visibleRect.width,
            height: visibleRect.height
        )
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard characterRange.length > 0 || characterRange.location == 0 else { return }

        let span = IndexViewportHighlightMath.lineSpan(
            covering: characterRange,
            lineRanges: lineRanges,
            margin: Self.viewportLineMargin
        )
        guard !span.isEmpty else { return }
        guard span.contains(where: { !highlightedLines[$0] }) else { return }

        let nsText = textView.string as NSString
        // Geometry is resolved above. TextKit coalesces the token edits and
        // notifies observers after every line has been marked as highlighted.
        isApplyingAttributes = true
        lastPassUTF16Count = 0
        lastPassTokenCount = 0
        textStorage.beginEditing()
        defer {
            textStorage.endEditing()
            isApplyingAttributes = false
        }
        for lineIndex in span where !highlightedLines[lineIndex] {
            let fullRange = lineRanges[lineIndex]
            if lastPassUTF16Count + fullRange.length > IndexSyntaxHighlightBudget.maximumPassUTF16
                || lastPassTokenCount >= IndexSyntaxHighlightBudget.maximumPassTokens {
                scheduleContinuation()
                break
            }
            highlightedLines[lineIndex] = true
            unhighlightedLineCount -= 1
            let hasNewline = NSMaxRange(fullRange) > fullRange.location
                && nsText.character(at: NSMaxRange(fullRange) - 1) == unichar(10)
            let contentLength = max(0, fullRange.length - (hasNewline ? 1 : 0))
            guard contentLength > 0 else { continue }

            let contentRange = NSRange(location: fullRange.location, length: contentLength)
            lastPassUTF16Count += contentLength
            let line = nsText.substring(with: contentRange)
            let tokens = syntax.tokens(line: line)
            guard tokens.count <= IndexSyntaxHighlightBudget.maximumLineTokens else {
                reportDegradation(true)
                continue
            }
            if lastPassTokenCount + tokens.count > IndexSyntaxHighlightBudget.maximumPassTokens {
                highlightedLines[lineIndex] = false
                unhighlightedLineCount += 1
                scheduleContinuation()
                break
            }
            lastPassTokenCount += tokens.count
            guard !tokens.isEmpty else { continue }
            let utf16Ranges = IndexSyntaxUTF16RangeMap(line: line)
            for token in tokens {
                guard let tokenRange = utf16Ranges.range(for: token, in: contentRange) else {
                    continue
                }
                textStorage.addAttribute(
                    .foregroundColor,
                    value: token.kind.nsColor,
                    range: tokenRange
                )
            }
        }
    }

    private func reportDegradation(_ limited: Bool) {
        guard limited != degradationReported else { return }
        degradationReported = limited
        onDegradationChange?(limited)
    }

    private func scheduleContinuation() {
        guard !continuationScheduled else { return }
        continuationScheduled = true
        Task { @MainActor [weak self] in
            // Every continuation re-reads the current content/syntax/viewport;
            // it never applies a captured range to a newer text revision.
            await Task.yield()
            guard let self else { return }
            self.continuationScheduled = false
            self.highlightVisibleIfNeeded()
        }
    }

}
