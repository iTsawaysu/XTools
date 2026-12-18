// Adapted from MarkdownUI (https://github.com/gonzalezreal/swift-markdown-ui),
// The MIT License, Copyright (c) 2020 Guillermo Gonzalez.
import AppKit
import XToolsCore

/// 单个原生文档负责文字、表格和图片，选择、查找和复制能跨越段落及列表边界。
final class IndexMarkdownPreviewContent: ToolSurface, NSTextViewDelegate {
    let textView = MarkdownDocumentTextView(frame: .zero)
    let hasAuthorizedImages: Bool
    var onHeightChange: (() -> Void)?
    private let imageProvider: MarkdownPreviewImageProvider
    private let inlineImageProvider: MarkdownPreviewInlineImageProvider
    private var images: [MarkdownRemoteImageView] = []
    private var imageRanges: [ObjectIdentifier: NSRange] = [:]
    private var jobs: [Task<Void, Never>] = []
    private var pendingHeightNotify = false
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
        let document = NSMutableAttributedString()
        append(blocks, to: document)
        textView.textStorage?.setAttributedString(document)
        indexImageAttachmentRanges(in: document)
        loadImages()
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

    func cancelImages() {
        jobs.forEach { $0.cancel() }
        jobs.removeAll()
    }

    private func loadImages() {
        let queue = images.filter(\.requiresLoad)
        let limit = MarkdownRemoteImageBudget().maximumConcurrentLoads
        for start in 0..<min(limit, queue.count) {
            jobs.append(Task { @MainActor [weak self] in
                for index in stride(from: start, to: queue.count, by: limit) {
                    guard !Task.isCancelled, self != nil else { return }
                    await queue[index].resolve()
                    guard !Task.isCancelled, let self else { return }
                    queue[index].fit(width: imageWidth)
                    invalidateImageAttachment(queue[index])
                }
            })
        }
    }

    /// 仅对单个图片附件字符位置做局部布局与显示失效，并合批同帧高度变更通知，
    /// 彻底避免 K 张远程图触发 K 次整文档 `ensureLayout` 冻结主线程。
    private func invalidateImageAttachment(_ imageView: MarkdownRemoteImageView) {
        measuredHeight = 0
        if let manager = textView.layoutManager {
            let totalLength = textView.textStorage?.length ?? 0
            let range = imageRanges[ObjectIdentifier(imageView.attachment)]
                .flatMap { $0.location < totalLength ? NSIntersectionRange($0, NSRange(location: 0, length: totalLength)) : nil }
                ?? NSRange(location: 0, length: totalLength)
            if range.length > 0 {
                manager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                manager.invalidateDisplay(forCharacterRange: range)
            }
        }
        needsLayout = true
        guard !pendingHeightNotify else { return }
        pendingHeightNotify = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingHeightNotify = false
            self.onHeightChange?()
        }
    }

    override var fittingSize: NSSize {
        NSSize(width: bounds.width, height: height(for: bounds.width))
    }

    private func height(for width: CGFloat) -> CGFloat {
        guard width > 28, let container = textView.textContainer, let manager = textView.layoutManager else { return 0 }
        if measuredWidth == width, measuredHeight > 0 { return measuredHeight }
        if measuredWidth != width {
            measuredWidth = width
            for image in images { image.fit(width: width - 28) }
            container.containerSize = NSSize(width: width - 28, height: CGFloat.greatestFiniteMagnitude)
        }
        manager.ensureLayout(for: container)
        measuredHeight = ceil(manager.usedRect(for: container).height) + 28
        return measuredHeight
    }

    func fit(to viewport: NSSize) {
        frame.size = NSSize(width: viewport.width, height: max(viewport.height, height(for: viewport.width)))
    }

    override func layout() {
        super.layout()
        textView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, height(for: bounds.width)))
    }

    private func append(_ blocks: [MarkdownBlock], to text: NSMutableAttributedString, level: Int = 0) {
        for (index, block) in blocks.enumerated() {
            let before = index == 0 ? 0 : max(block.viewMargins.top ?? 0, blocks[index - 1].viewMargins.bottom ?? 0)
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacingBefore = before
            paragraph.firstLineHeadIndent = CGFloat(level) * IndexClayMarkdownStyle.markerMinWidth
            paragraph.headIndent = paragraph.firstLineHeadIndent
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
            case .heading(let level, let content):
                let font = IndexClayMarkdownStyle.fontProperties(level: level)
                appendParagraph(content, to: text, style: paragraph, base: font)
            case .paragraph(let content):
                appendParagraph(content, to: text, style: paragraph)
            case .codeBlock(_, let source):
                let field = NSTextBlock()
                field.backgroundColor = IndexClayMarkdownStyle.fieldColor
                field.setWidth(12, type: .absoluteValueType, for: .padding)
                paragraph.textBlocks = [field]
                paragraph.lineBreakMode = .byCharWrapping
                appendParagraph([.text(Self.plain(source))], to: text, style: paragraph,
                                base: .init(size: 12, design: .monospaced))
            case .htmlBlock(let source):
                appendParagraph([.text(Self.plain(source))], to: text, style: paragraph)
            case .table(let alignments, let rows):
                appendTable(rows: rows, alignments: alignments, to: text, spacing: before)
            case .thematicBreak:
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
        // 先在独立列表项局部缓冲拼装，避免对整篇大文档执行 insert(at:) 搬移。
        let itemText = NSMutableAttributedString()
        append(children, to: itemText, level: level + 1)
        if itemText.length == 0 { itemText.append(NSAttributedString(string: "\n")) }
        let style = (itemText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.firstLineHeadIndent = CGFloat(level) * IndexClayMarkdownStyle.markerMinWidth
        style.headIndent = max(style.firstLineHeadIndent + IndexClayMarkdownStyle.markerMinWidth,
                               style.firstLineHeadIndent + (marker as NSString).size(withAttributes: [.font: ToolFonts.bodyLarge]).width + 5)
        style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
        itemText.insert(NSAttributedString(string: marker + "\t", attributes: [
            .font: ToolFonts.bodyLarge, .foregroundColor: IndexClayMarkdownStyle.textColor
        ]), at: 0)
        itemText.addAttribute(.paragraphStyle, value: style, range: itemText.mutableString.paragraphRange(for: NSRange(location: 0, length: 0)))
        text.append(itemText)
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

    private func appendParagraph(_ inlines: [MarkdownInline], to text: NSMutableAttributedString,
                                 style: NSMutableParagraphStyle, base: MarkdownFontProperties? = nil) {
        let start = text.length
        if let items = inlines.imageFlowItems {
            for item in items {
                switch item {
                case .lineBreak: text.append(NSAttributedString(string: "\n"))
                case .image(let data):
                    let image = imageProvider.makeImage(url: URL(string: data.source))
                    image.alt = data.alt
                    images.append(image)
                    let link = data.destination.flatMap(URL.init(string:))
                    if let link { text.append(NSAttributedString(string: "\u{fffc}", attributes: [.attachment: image.attachment, .link: link])) }
                    else { text.append(NSAttributedString(attachment: image.attachment)) }
                }
            }
        } else {
            var renderer = MarkdownAttributedStringInlineRenderer(styleSet: IndexClayMarkdownStyle.inlineSet(base: base))
            renderer.image = { [self] source, alt in
                guard let url = URL(string: source) else { return NSAttributedString(string: "") }
                let image = MarkdownRemoteImageView(url: url, label: alt, provider: inlineImageProvider)
                images.append(image)
                return NSAttributedString(attachment: image.attachment)
            }
            for inline in inlines { renderer.render(inline) }
            text.append(renderer.result)
        }
        text.append(NSAttributedString(string: "\n", attributes: [.font: base?.font ?? ToolFonts.bodyLarge]))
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
    static let textColor = ToolPalette.textPrimary
    static let fieldColor = ToolPalette.editorBackground
    static let borderColor = ToolPalette.border
    static let markerMinWidth: CGFloat = round(13 * 1.5)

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
