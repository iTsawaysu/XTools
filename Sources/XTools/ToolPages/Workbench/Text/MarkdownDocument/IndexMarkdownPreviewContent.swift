// Adapted from MarkdownUI (https://github.com/gonzalezreal/swift-markdown-ui),
// The MIT License, Copyright (c) 2020 Guillermo Gonzalez.
import AppKit
import os
import XToolsCore

/// 单个原生文档负责文字、表格和图片，选择、查找和复制能跨越段落及列表边界。
final class IndexMarkdownPreviewContent: ToolSurface, NSTextViewDelegate, NSLayoutManagerDelegate {
    /// 超过该 UTF-16 长度的文档启用首屏增量排版 + AppKit 后台渐进收敛，
    /// 避免首屏呈现被整篇同步 `ensureLayout(for:)` 冻结主线程。
    private static let incrementalLayoutThreshold = 16_384

    let textView = MarkdownDocumentTextView(frame: .zero)
    let hasAuthorizedImages: Bool
    var onHeightChange: (() -> Void)?
    private let imageProvider: MarkdownPreviewImageProvider
    private let inlineImageProvider: MarkdownPreviewInlineImageProvider
    private var images: [MarkdownRemoteImageView] = []
    private var imageRanges: [ObjectIdentifier: NSRange] = [:]
    private let activeJobs = OSAllocatedUnfairLock(initialState: [Task<Void, Never>]())
    private var pendingHeightNotify = false
    private var usesIncrementalLayout = false
    private var isLayoutComplete = false
    private var isMeasuringHeight = false
    private var isCancelled = false
    private var measuredWidth: CGFloat = 0
    private var measuredHeight: CGFloat = 0
    private var imageWidth: CGFloat { max(0, bounds.width - 28) }

    init(blocks: [MarkdownBlock], imageProvider: MarkdownPreviewImageProvider = .unavailable,
         inlineImageProvider: MarkdownPreviewInlineImageProvider = .unavailable) {
        self.imageProvider = imageProvider
        self.inlineImageProvider = inlineImageProvider
        hasAuthorizedImages = imageProvider.authorized || inlineImageProvider.authorized
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.delegate = self
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.linkTextAttributes = [.foregroundColor: ToolPalette.accent, .underlineStyle: NSUnderlineStyle.single.rawValue]
        addSubview(textView)
        if let storage = textView.textStorage {
            storage.beginEditing()
            append(blocks, to: storage)
            storage.endEditing()
            indexImageAttachmentRanges(in: storage)
            if storage.length > Self.incrementalLayoutThreshold,
               let manager = textView.layoutManager {
                usesIncrementalLayout = true
                // 挂载到 NSScrollView 前保持非连续布局，避免 `scroll.documentView = self`
                // 在 0 宽下触发 AppKit 整文档同步排版；待 `layout()` 设定 `textView.frame` 后
                // 再切回连续布局并开启 `backgroundLayoutEnabled` 渐进收敛。
                manager.allowsNonContiguousLayout = true
                manager.backgroundLayoutEnabled = false
                manager.delegate = self
            }
        }
        loadImages()
    }

    deinit {
        let jobs = activeJobs.withLock { list -> [Task<Void, Never>] in
            let current = list
            list.removeAll()
            return current
        }
        jobs.forEach { $0.cancel() }
    }

    private func indexImageAttachmentRanges(in document: NSAttributedString) {
        guard !images.isEmpty else { return }
        var map: [ObjectIdentifier: NSRange] = [:]
        map.reserveCapacity(images.count)
        let fullRange = NSRange(location: 0, length: document.length)
        document.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            if let attachment = value as? NSTextAttachment {
                map[ObjectIdentifier(attachment)] = range
            }
        }
        imageRanges = map
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 仅显式点击时交给系统，不把文件或自定义 URL 当作预览资源打开。
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard usesIncrementalLayout, let manager = textView.layoutManager else { return }
        if window == nil {
            manager.backgroundLayoutEnabled = false
        } else if !isCancelled, !isLayoutComplete {
            let viewportHeight = enclosingScrollView?.contentSize.height ?? max(bounds.height, 600)
            if measuredWidth > 28, textView.frame.width == measuredWidth {
                activateBackgroundConvergenceIfNeeded(viewportHeight: viewportHeight)
            } else if !manager.allowsNonContiguousLayout {
                manager.delegate = self
                manager.backgroundLayoutEnabled = true
            }
        }
    }

    func cancelImages() {
        isCancelled = true
        let jobs = activeJobs.withLock { list -> [Task<Void, Never>] in
            let current = list
            list.removeAll()
            return current
        }
        jobs.forEach { $0.cancel() }
        if usesIncrementalLayout, let manager = textView.layoutManager {
            manager.backgroundLayoutEnabled = false
            manager.delegate = nil
        }
    }

    private func loadImages() {
        let queue = images.filter(\.requiresLoad)
        let limit = MarkdownRemoteImageBudget().maximumConcurrentLoads
        var spawned: [Task<Void, Never>] = []
        for start in 0..<min(limit, queue.count) {
            spawned.append(Task { @MainActor [weak self] in
                for index in stride(from: start, to: queue.count, by: limit) {
                    guard !Task.isCancelled, self != nil else { return }
                    await queue[index].resolve()
                    guard !Task.isCancelled, let self else { return }
                    queue[index].fit(width: imageWidth)
                    invalidateImageAttachment(queue[index])
                }
            })
        }
        if !spawned.isEmpty {
            let newJobs = spawned
            activeJobs.withLock { $0.append(contentsOf: newJobs) }
        }
    }

    /// 仅对单个图片附件字符位置做局部布局与显示失效，并合批同帧高度变更通知，
    /// 彻底避免 K 张远程图触发 K 次整文档 `ensureLayout` 冻结主线程。
    private func invalidateImageAttachment(_ imageView: MarkdownRemoteImageView) {
        if !usesIncrementalLayout {
            measuredHeight = 0
        }
        isLayoutComplete = false
        if let manager = textView.layoutManager {
            let totalLength = textView.textStorage?.length ?? 0
            let range = imageRanges[ObjectIdentifier(imageView.attachment)]
                .flatMap { $0.location < totalLength ? NSIntersectionRange($0, NSRange(location: 0, length: totalLength)) : nil }
                ?? NSRange(location: 0, length: totalLength)
            if range.length > 0 {
                manager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                manager.invalidateDisplay(forCharacterRange: range)
            }
            if usesIncrementalLayout, !isCancelled, window != nil, !manager.allowsNonContiguousLayout {
                manager.delegate = self
                manager.backgroundLayoutEnabled = true
            }
        }
        needsLayout = true
        scheduleHeightNotify()
    }

    private func scheduleHeightNotify() {
        guard !pendingHeightNotify else { return }
        pendingHeightNotify = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingHeightNotify = false
            self.onHeightChange?()
        }
    }

    override var fittingSize: NSSize {
        NSSize(width: bounds.width, height: height(for: bounds.width, forceExact: true))
    }

    private func height(
        for width: CGFloat,
        viewportHeight: CGFloat? = nil,
        forceExact: Bool = false
    ) -> CGFloat {
        guard width > 28, let container = textView.textContainer, let manager = textView.layoutManager else { return 0 }
        let widthChanged = measuredWidth != width
        if !widthChanged, measuredHeight > 0, (!forceExact || !usesIncrementalLayout || isLayoutComplete) {
            return measuredHeight
        }
        let contentWidth = width - 28
        if widthChanged {
            measuredWidth = width
            measuredHeight = 0
            isLayoutComplete = false
            if usesIncrementalLayout {
                // 宽变前切回非连续布局，避免随后 `textView.frame` 调整在连续模式下触发整文档同步重排。
                manager.backgroundLayoutEnabled = false
                manager.allowsNonContiguousLayout = true
            }
            for image in images { image.fit(width: contentWidth) }
            container.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        }

        isMeasuringHeight = true
        defer { isMeasuringHeight = false }

        guard usesIncrementalLayout, !forceExact, !isLayoutComplete else {
            if usesIncrementalLayout {
                manager.backgroundLayoutEnabled = false
                manager.allowsNonContiguousLayout = false
            }
            manager.ensureLayout(for: container)
            isLayoutComplete = true
            measuredHeight = ceil(manager.usedRect(for: container).height) + 28
            return measuredHeight
        }

        // 大文档增量视口排版：优先同步排版当前可见视口（或顶部首屏）+ 缓冲高度，
        // 随后由 AppKit 连续后台排版自动收敛至精确文档高度。
        let targetHeight = max((viewportHeight ?? 600) * 1.5, 900)
        let visibleMinY = max(0, enclosingScrollView?.documentVisibleRect.minY ?? 0)
        manager.ensureLayout(
            forBoundingRect: NSRect(x: 0, y: visibleMinY, width: contentWidth, height: targetHeight),
            in: container
        )
        let usedHeight = manager.usedRect(for: container).height
        let totalLength = textView.textStorage?.length ?? 0
        let firstUnlaid = manager.firstUnlaidCharacterIndex()
        if firstUnlaid >= totalLength || totalLength == 0 {
            isLayoutComplete = true
            measuredHeight = ceil(usedHeight) + 28
            return measuredHeight
        }

        var estimatedHeight = usedHeight
        if firstUnlaid > 0 {
            let laidGlyphRange = manager.glyphRange(
                forCharacterRange: NSRange(location: 0, length: firstUnlaid),
                actualCharacterRange: nil
            )
            if laidGlyphRange.length > 0 {
                let lastGlyphIndex = NSMaxRange(laidGlyphRange) - 1
                let laidHeight = manager.lineFragmentRect(forGlyphAt: lastGlyphIndex, effectiveRange: nil).maxY
                if laidHeight > 0 {
                    // 给每字符密度加安全上界：防止文档首行是大图（firstUnlaid 极小、laidHeight 极大）
                    // 时把整篇纯文本按图片高度外推至数百万 pt 撑爆滚动条。
                    let remainingChars = CGFloat(totalLength - firstUnlaid)
                    let charsPerLine = max(1.0, contentWidth / 7.5)
                    let maxRemainingPerChar = max(1.5, 36.0 / charsPerLine)
                    let observedPerChar = laidHeight / CGFloat(firstUnlaid)
                    let clampedPerChar = min(observedPerChar, maxRemainingPerChar)
                    let extrapolated = laidHeight + remainingChars * clampedPerChar
                    estimatedHeight = max(usedHeight, extrapolated)
                }
            }
        }
        measuredHeight = ceil(max(estimatedHeight, targetHeight)) + 28
        return measuredHeight
    }

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager,
        didCompleteLayoutFor textContainer: NSTextContainer?,
        atEnd layoutFinishedFlag: Bool
    ) {
        let hasContainer = textContainer != nil
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleLayoutCompletion(hasContainer: hasContainer, atEnd: layoutFinishedFlag)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleLayoutCompletion(hasContainer: hasContainer, atEnd: layoutFinishedFlag)
            }
        }
    }

    private func activateBackgroundConvergenceIfNeeded(viewportHeight: CGFloat) {
        guard usesIncrementalLayout,
              !isCancelled,
              !isLayoutComplete,
              measuredWidth > 28,
              let manager = textView.layoutManager,
              let container = textView.textContainer else {
            return
        }
        if manager.allowsNonContiguousLayout {
            isMeasuringHeight = true
            defer { isMeasuringHeight = false }
            manager.allowsNonContiguousLayout = false
            // 切回连续布局会重置非连续字形缓存，仅同步排版当前可见视口确保首帧即刻可见且不卡顿。
            let contentWidth = measuredWidth - 28
            let targetHeight = max(viewportHeight * 1.5, 900)
            let visibleMinY = max(0, enclosingScrollView?.documentVisibleRect.minY ?? 0)
            manager.ensureLayout(
                forBoundingRect: NSRect(x: 0, y: visibleMinY, width: contentWidth, height: targetHeight),
                in: container
            )
            let totalLength = textView.textStorage?.length ?? 0
            if manager.firstUnlaidCharacterIndex() >= totalLength {
                isLayoutComplete = true
                manager.backgroundLayoutEnabled = false
                let exactHeight = ceil(manager.usedRect(for: container).height) + 28
                if abs(exactHeight - measuredHeight) > 1 {
                    measuredHeight = exactHeight
                    scheduleHeightNotify()
                }
                return
            }
        }
        manager.delegate = self
        manager.backgroundLayoutEnabled = (window != nil)
    }

    private func handleLayoutCompletion(hasContainer: Bool, atEnd layoutFinishedFlag: Bool) {
        guard usesIncrementalLayout,
              !isCancelled,
              !isMeasuringHeight,
              hasContainer,
              measuredWidth > 28,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            return
        }
        let usedHeight = ceil(layoutManager.usedRect(for: container).height) + 28
        if layoutFinishedFlag {
            isLayoutComplete = true
            layoutManager.backgroundLayoutEnabled = false
            if abs(usedHeight - measuredHeight) > 1 {
                measuredHeight = usedHeight
                needsLayout = true
                scheduleHeightNotify()
            }
        } else if usedHeight > measuredHeight + 1 {
            measuredHeight = usedHeight
            needsLayout = true
            scheduleHeightNotify()
        }
    }

    func fit(to viewport: NSSize) {
        let resolvedHeight = height(for: viewport.width, viewportHeight: viewport.height)
        frame.size = NSSize(width: viewport.width, height: max(viewport.height, resolvedHeight))
    }

    override func layout() {
        super.layout()
        let viewportHeight = enclosingScrollView?.contentSize.height ?? bounds.height
        let resolvedHeight = height(for: bounds.width, viewportHeight: viewportHeight)
        textView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, resolvedHeight))
        activateBackgroundConvergenceIfNeeded(viewportHeight: viewportHeight)
    }

    private func append(_ blocks: [MarkdownBlock], to text: NSMutableAttributedString, level: Int = 0) {
        let baseIndent = CGFloat(level) * IndexClayMarkdownStyle.markerMinWidth
        for (index, block) in blocks.enumerated() {
            let before = index == 0 ? 0 : max(block.viewMargins.top ?? 0, blocks[index - 1].viewMargins.bottom ?? 0)
            switch block {
            case .blockquote(let children):
                append(children, to: text, level: level)
            case .bulletedList(_, let items):
                let marker = level < 1 ? "•" : (level == 1 ? "◦" : "▪")
                for item in items { appendItem(item.children, marker: marker, level: level, to: text) }
            case .numberedList(_, let start, let items):
                for (index, item) in items.enumerated() {
                    appendItem(item.children, marker: "\(start + index).", level: level, to: text)
                }
            case .taskList(_, let items):
                for item in items { appendItem(item.children, marker: item.isCompleted ? "☑" : "☐", level: level, to: text) }
            case .heading(let headingLevel, let content):
                let style = IndexClayMarkdownStyle.cachedParagraphStyle(before: before, firstLineIndent: baseIndent, headIndent: baseIndent)
                appendParagraph(content, to: text, style: style, headingLevel: headingLevel)
            case .paragraph(let content):
                let style = IndexClayMarkdownStyle.cachedParagraphStyle(before: before, firstLineIndent: baseIndent, headIndent: baseIndent)
                appendParagraph(content, to: text, style: style)
            case .codeBlock(_, let source):
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = before
                paragraph.firstLineHeadIndent = baseIndent
                paragraph.headIndent = baseIndent
                let field = NSTextBlock()
                field.backgroundColor = IndexClayMarkdownStyle.fieldColor
                field.setWidth(12, type: .absoluteValueType, for: .padding)
                paragraph.textBlocks = [field]
                paragraph.lineBreakMode = .byCharWrapping
                appendParagraph([.text(Self.plain(source))], to: text, style: paragraph, isCodeBlock: true)
            case .htmlBlock(let source):
                let style = IndexClayMarkdownStyle.cachedParagraphStyle(before: before, firstLineIndent: baseIndent, headIndent: baseIndent)
                appendParagraph([.text(Self.plain(source))], to: text, style: style)
            case .table(let alignments, let rows):
                appendTable(rows: rows, alignments: alignments, to: text, spacing: before)
            case .thematicBreak:
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = before
                paragraph.firstLineHeadIndent = baseIndent
                paragraph.headIndent = baseIndent
                paragraph.paragraphSpacing = 4
                let rule = NSTextBlock()
                rule.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                rule.setBorderColor(IndexClayMarkdownStyle.borderColor)
                paragraph.textBlocks = [rule]
                appendParagraph([.text(" ")], to: text, style: paragraph, base: .init(size: 1))
            }
        }
    }

    private static func plain(_ text: String) -> String {
        text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private func appendItem(_ children: [MarkdownBlock], marker: String, level: Int, to text: NSMutableAttributedString) {
        // 直接写入主缓冲区并仅重写首段段落样式，避免为每个列表项分配临时 NSMutableAttributedString
        // 与 insert(at: 0) 搬移。
        let markerStart = text.length
        let markerPrefix = marker + "\t"
        text.replaceCharacters(in: NSRange(location: markerStart, length: 0), with: markerPrefix)
        let contentStart = text.length
        text.setAttributes(
            IndexClayMarkdownStyle.markerAttributes,
            range: NSRange(location: markerStart, length: contentStart - markerStart)
        )

        append(children, to: text, level: level + 1)
        if text.length == contentStart {
            text.replaceCharacters(in: NSRange(location: contentStart, length: 0), with: "\n")
            text.setAttributes([:], range: NSRange(location: contentStart, length: 1))
        }

        let firstLineIndent = CGFloat(level) * IndexClayMarkdownStyle.markerMinWidth
        let headIndent = max(
            firstLineIndent + IndexClayMarkdownStyle.markerMinWidth,
            firstLineIndent + IndexClayMarkdownStyle.markerWidth(for: marker) + 5
        )
        let existingStyle = text.attribute(.paragraphStyle, at: contentStart, effectiveRange: nil) as? NSParagraphStyle
        let resolvedStyle: NSParagraphStyle
        if let existingStyle,
           !existingStyle.textBlocks.isEmpty
            || existingStyle.paragraphSpacing != 0
            || existingStyle.alignment != .natural
            || existingStyle.lineBreakMode != .byWordWrapping {
            let mutable = existingStyle.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            mutable.firstLineHeadIndent = firstLineIndent
            mutable.headIndent = headIndent
            mutable.tabStops = [NSTextTab(textAlignment: .left, location: headIndent)]
            resolvedStyle = mutable
        } else {
            resolvedStyle = IndexClayMarkdownStyle.cachedParagraphStyle(
                before: existingStyle?.paragraphSpacingBefore ?? 0,
                firstLineIndent: firstLineIndent,
                headIndent: headIndent,
                tabStop: headIndent
            )
        }
        let firstParagraphRange = text.mutableString.paragraphRange(for: NSRange(location: markerStart, length: 0))
        text.addAttribute(.paragraphStyle, value: resolvedStyle, range: firstParagraphRange)
    }

    private func appendTable(rows: [MarkdownTableRow], alignments: [MarkdownTableColumnAlignment],
                             to text: NSMutableAttributedString, spacing: CGFloat) {
        let table = NSTextTable()
        table.numberOfColumns = max(1, alignments.count, rows.map(\.cells.count).max() ?? 1)
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        for (rowIndex, row) in rows.enumerated() {
            for (column, cell) in row.cells.enumerated() {
                let field = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1,
                                             startingColumn: column, columnSpan: 1)
                field.setWidth(1, type: .absoluteValueType, for: .border)
                field.setBorderColor(IndexClayMarkdownStyle.borderColor)
                field.backgroundColor = IndexClayMarkdownStyle.fieldColor
                let style = NSMutableParagraphStyle()
                style.textBlocks = [field]
                style.paragraphSpacingBefore = rowIndex == 0 ? spacing : 0
                switch alignments.indices.contains(column) ? alignments[column] : .left {
                case .left, .none: style.alignment = .left
                case .right: style.alignment = .right
                case .center: style.alignment = .center
                }
                appendParagraph(cell.content, to: text, style: style)
            }
        }
    }

    private func appendParagraph(
        _ inlines: [MarkdownInline],
        to text: NSMutableAttributedString,
        style: NSParagraphStyle,
        base: MarkdownFontProperties? = nil,
        headingLevel: Int? = nil,
        isCodeBlock: Bool = false
    ) {
        let start = text.length
        if let items = inlines.imageFlowItems {
            for item in items {
                switch item {
                case .lineBreak:
                    let pos = text.length
                    text.replaceCharacters(in: NSRange(location: pos, length: 0), with: "\n")
                    text.setAttributes([:], range: NSRange(location: pos, length: 1))
                case .image(let data):
                    let image = imageProvider.makeImage(url: URL(string: data.source))
                    image.alt = data.alt
                    images.append(image)
                    let link = data.destination.flatMap(URL.init(string:))
                    if let link { text.append(NSAttributedString(string: "\u{fffc}", attributes: [.attachment: image.attachment, .link: link])) }
                    else { text.append(NSAttributedString(attachment: image.attachment)) }
                }
            }
        } else if inlines.count == 1, case .text(let plainText) = inlines[0] {
            // 高频快路径（代码块、标题、纯文本段落/列表项）：单次写入正文 + 换行并合并 paragraphStyle，
            // 省去构造内联渲染器以及二次 `setAttributes` / `addAttribute` 桥接调用。
            let preset = IndexClayMarkdownStyle.preset(base: base, headingLevel: headingLevel, isCodeBlock: isCodeBlock)
            var combined = preset.baseAttributes
            combined[.paragraphStyle] = style
            let fullText = plainText.isEmpty ? "\n" : (plainText + "\n")
            text.replaceCharacters(in: NSRange(location: start, length: 0), with: fullText)
            let addedLength = text.length - start
            text.setAttributes(combined, range: NSRange(location: start, length: addedLength))
            return
        } else {
            let preset = IndexClayMarkdownStyle.preset(base: base, headingLevel: headingLevel, isCodeBlock: isCodeBlock)
            var renderer = MarkdownAttributedStringInlineRenderer(
                styleSet: preset.styleSet,
                target: text,
                baseAttributes: preset.baseAttributes
            )
            renderer.image = { [self] source, alt in
                guard let url = URL(string: source) else { return NSAttributedString(string: "") }
                let image = MarkdownRemoteImageView(url: url, label: alt, provider: inlineImageProvider)
                images.append(image)
                return NSAttributedString(attachment: image.attachment)
            }
            for inline in inlines { renderer.render(inline) }
        }
        let newlinePos = text.length
        text.replaceCharacters(in: NSRange(location: newlinePos, length: 0), with: "\n")
        let newlineAttrs = IndexClayMarkdownStyle.newlineAttributes(base: base, headingLevel: headingLevel, isCodeBlock: isCodeBlock)
        text.setAttributes(newlineAttrs, range: NSRange(location: newlinePos, length: 1))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: text.length - start))
    }
}

final class MarkdownDocumentTextView: NSTextView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

private extension MarkdownBlock {
    /// Clay 边距表：indexClay 只覆盖 h1-h3、代码块与表格，其余块 0。
    var viewMargins: (top: CGFloat?, bottom: CGFloat?) {
        switch self {
        case .heading(1, _):
            return (20, 10)
        case .heading(2, _):
            return (16, 8)
        case .heading(3, _):
            return (12, 6)
        case .codeBlock:
            return (8, 8)
        case .table:
            return (8, 8)
        default:
            return (nil, nil)
        }
    }
}

private extension Array where Element == MarkdownInline {
    /// 段落/表格单元格只含图片与换行（可能多张）→ 流式排列；混入其他内容则
    /// 返回 nil，回退行内渲染。
    var imageFlowItems: [IndexMarkdownImageFlowItem]? {
        var items: [IndexMarkdownImageFlowItem] = []
        for inline in self {
            switch inline {
            case .text(let text) where text.isEmpty:
                continue
            case .softBreak:
                continue
            case .lineBreak:
                items.append(.lineBreak)
            case .image(let source, let children):
                items.append(.image(.init(source: source, alt: children.renderPlainText(), destination: nil)))
            case .link(let destination, let children) where children.count == 1:
                guard var imageData = children.first?.imageData else { return nil }
                imageData.destination = destination
                items.append(.image(imageData))
            default:
                return nil
            }
        }
        guard items.contains(where: \.isImage) else { return nil }
        return items
    }
}

private enum IndexMarkdownImageFlowItem {
    case image(MarkdownImageData)
    case lineBreak

    var isImage: Bool {
        guard case .image = self else { return false }
        return true
    }
}

@MainActor
private enum IndexClayMarkdownStyle {
    struct Preset {
        let styleSet: MarkdownInlineStyleSet
        let baseAttributes: [NSAttributedString.Key: Any]
        let newlineAttributes: [NSAttributedString.Key: Any]
    }

    private struct ParagraphStyleKey: Hashable {
        let beforeBits: UInt64
        let firstLineBits: UInt64
        let headIndentBits: UInt64
        let tabStopBits: UInt64?
    }

    static let textColor = ToolPalette.textPrimary
    static let fieldColor = ToolPalette.editorBackground
    static let borderColor = ToolPalette.border
    static let markerMinWidth: CGFloat = round(13 * 1.5)
    static let markerAttributes: [NSAttributedString.Key: Any] = [
        .font: ToolFonts.bodyLarge,
        .foregroundColor: textColor,
    ]
    private static let bodyNewlineAttributes: [NSAttributedString.Key: Any] = [
        .font: ToolFonts.bodyLarge,
    ]
    private static let bodyPreset = makePreset(base: nil)
    private static let heading1Preset = makePreset(base: fontProperties(level: 1))
    private static let heading2Preset = makePreset(base: fontProperties(level: 2))
    private static let heading3Preset = makePreset(base: fontProperties(level: 3))
    private static let codeBlockPreset = makePreset(base: .init(size: 12, design: .monospaced))
    private static var paragraphStyleCache: [ParagraphStyleKey: NSParagraphStyle] = [:]
    private static var markerWidthCache: [String: CGFloat] = [:]

    private static func makePreset(base override: MarkdownFontProperties?) -> Preset {
        let set = inlineSet(base: override)
        let font = set.baseFont.font
        var baseAttrs: [NSAttributedString.Key: Any] = [.font: font]
        if let color = set.baseForegroundColor { baseAttrs[.foregroundColor] = color }
        let newlineFont = override?.font ?? ToolFonts.bodyLarge
        return Preset(
            styleSet: set,
            baseAttributes: baseAttrs,
            newlineAttributes: [.font: newlineFont]
        )
    }

    static func preset(base: MarkdownFontProperties?, headingLevel: Int?, isCodeBlock: Bool) -> Preset {
        if isCodeBlock { return codeBlockPreset }
        if let headingLevel {
            switch headingLevel {
            case 1: return heading1Preset
            case 2: return heading2Preset
            case 3: return heading3Preset
            default: return bodyPreset
            }
        }
        guard let base else { return bodyPreset }
        return makePreset(base: base)
    }

    static func newlineAttributes(base: MarkdownFontProperties?, headingLevel: Int?, isCodeBlock: Bool) -> [NSAttributedString.Key: Any] {
        if isCodeBlock { return codeBlockPreset.newlineAttributes }
        if let headingLevel {
            switch headingLevel {
            case 1: return heading1Preset.newlineAttributes
            case 2: return heading2Preset.newlineAttributes
            case 3: return heading3Preset.newlineAttributes
            default: return bodyNewlineAttributes
            }
        }
        if let base { return [.font: base.font] }
        return bodyNewlineAttributes
    }

    static func cachedParagraphStyle(
        before: CGFloat,
        firstLineIndent: CGFloat,
        headIndent: CGFloat,
        tabStop: CGFloat? = nil
    ) -> NSParagraphStyle {
        let key = ParagraphStyleKey(
            beforeBits: Double(before).bitPattern,
            firstLineBits: Double(firstLineIndent).bitPattern,
            headIndentBits: Double(headIndent).bitPattern,
            tabStopBits: tabStop.map { Double($0).bitPattern }
        )
        if let cached = paragraphStyleCache[key] {
            return cached
        }
        let mutable = NSMutableParagraphStyle()
        mutable.paragraphSpacingBefore = before
        mutable.firstLineHeadIndent = firstLineIndent
        mutable.headIndent = headIndent
        if let tabStop {
            mutable.tabStops = [NSTextTab(textAlignment: .left, location: tabStop)]
        }
        let immutable = (mutable.copy() as? NSParagraphStyle) ?? mutable
        if paragraphStyleCache.count < 512 {
            paragraphStyleCache[key] = immutable
        }
        return immutable
    }

    static func markerWidth(for marker: String) -> CGFloat {
        if let cached = markerWidthCache[marker] {
            return cached
        }
        let width = (marker as NSString).size(withAttributes: [.font: ToolFonts.bodyLarge]).width
        if markerWidthCache.count < 256 {
            markerWidthCache[marker] = width
        }
        return width
    }

    /// indexClay 行内样式：13pt 正文、12pt mono 行内代码（编辑器底色）、
    /// accent 实线下划线链接、semibold 强调。`base` 供标题覆盖基础字号/字重。
    static func inlineSet(base override: MarkdownFontProperties? = nil) -> MarkdownInlineStyleSet {
        var styleSet = MarkdownInlineStyleSet(
            baseFont: .init(size: 13),
            baseForegroundColor: textColor,
            code: .init(
                fontProperties: .init(size: 12, design: .monospaced),
                backgroundColor: fieldColor
            ),
            emphasis: .init(fontProperties: .init(italic: true)),
            strong: .init(fontProperties: .init(weight: .semibold)),
            strikethrough: .init(strikethroughStyle: .single),
            link: .init(
                foregroundColor: ToolPalette.accent,
                underlineStyle: .single
            )
        )
        if let override {
            styleSet.baseFont = override
        }
        return styleSet
    }

    static func fontProperties(level: Int) -> MarkdownFontProperties {
        switch level {
        case 1:
            return .init(size: 20, weight: .semibold)
        case 2:
            return .init(size: 16, weight: .semibold)
        case 3:
            return .init(size: 14, weight: .semibold)
        default:
            // indexClay 未覆盖 h4-h6：与正文同字号、无边距。
            return .init(size: 13)
        }
    }
}
