import Foundation
import SwiftSoup

private enum HTMLToMarkdownRenderContext {
    case normal
    case preformatted
    case tableCell
}

final class HTMLToMarkdownDOMRenderer {
    // ponytail: 64-level stack budget; use iterative rendering if deeper HTML is needed.
    private static let maximumRenderDepth = 64
    private let options: HTMLToMarkdownOptions
    private let cancellation: CancellationChecker
    private var warnings: [HTMLToMarkdownWarning] = []
    private var renderedTableCellCount = 0
    private var cancellationCounter = 0

    @inline(__always)
    private func checkCancellationPeriodically() throws {
        if (cancellationCounter & 255) == 0 {
            try cancellation.check()
        }
        cancellationCounter &+= 1
    }

    init(
        options: HTMLToMarkdownOptions,
        shouldCancel: @escaping @Sendable () -> Bool = { false }
    ) {
        self.options = options
        self.cancellation = CancellationChecker(shouldCancel: shouldCancel)
    }

    func convert(_ html: String) throws -> HTMLToMarkdownConversionResult {
        try cancellation.check()

        let inputByteCount = html.utf8.count
        guard inputByteCount <= options.inputBudget.preParseByteLimit else {
            throw HTMLToMarkdownConversionError.inputExceedsPreParseByteLimit(
                options.inputBudget.preParseByteLimit
            )
        }

        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return HTMLToMarkdownConversionResult(markdown: "", warnings: [])
        }

        do {
            let baseURI = options.baseURL?.absoluteString ?? ""
            let document = try SwiftSoup.parseHTML(trimmed, baseURI)
            try cancellation.check()
            let root: Node = document.body() ?? document
            try validateRenderDepthAndRecordUnsafe(root: root, document: document)
            let rendered = escapeLineStartMarkers(
                in: try renderChildren(of: root, context: .normal)
            )
            let markdown = normalizeDocumentMarkdown(rendered)

            if markdown.isEmpty {
                appendWarning(.emptyVisibleContent)
            }

            if !markdown.isEmpty,
               let threshold = options.inputBudget.completedResultThreshold,
               inputByteCount > threshold {
                appendWarning(.completedInputExceedsThreshold(threshold))
            }

            return HTMLToMarkdownConversionResult(markdown: markdown, warnings: warnings)
        } catch is CancellationError {
            throw CancellationError()
        } catch let conversionError as HTMLToMarkdownConversionError {
            throw conversionError
        } catch {
            let fallback = escapeMarkdownText(trimmed, context: .normal)
            appendWarning(.unsupportedElement("HTML 解析失败，已按纯文本降级。"))
            return HTMLToMarkdownConversionResult(markdown: fallback, warnings: warnings)
        }
    }

    /// 单遍同时校验 `root` 渲染深度并采集全文档（含 `<head>`）中的不安全标签，
    /// 避免先遍全树验深、再遍全树查 `script`/`style`/`template` 的重复遍历。
    private func validateRenderDepthAndRecordUnsafe(root: Node, document: Document) throws {
        var foundScript = false
        var foundStyle = false
        var foundTemplate = false

        var pending: [(node: Node, depth: Int)] = [(root, 0)]
        while let (node, depth) = pending.popLast() {
            try checkCancellationPeriodically()
            if let element = node as? Element {
                switch element.tagNameNormal() {
                case "script": foundScript = true
                case "style": foundStyle = true
                case "template": foundTemplate = true
                default: break
                }
            }
            let children = node.getChildNodes()
            guard children.isEmpty || depth <= Self.maximumRenderDepth else {
                throw HTMLToMarkdownConversionError.domDepthExceeded(Self.maximumRenderDepth)
            }
            for child in children {
                pending.append((child, depth + 1))
            }
        }

        // 若 `root` 为 `<body>` 且仍有未命中的不安全标签，仅扫描 `document` 中除 `root` 外的分支（如 `<head>`）。
        if root !== document, !(foundScript && foundStyle && foundTemplate) {
            var extra: [Node] = [document]
            while let node = extra.popLast() {
                try checkCancellationPeriodically()
                if node === root { continue }
                if let element = node as? Element {
                    switch element.tagNameNormal() {
                    case "script": foundScript = true
                    case "style": foundStyle = true
                    case "template": foundTemplate = true
                    default: break
                    }
                    if foundScript && foundStyle && foundTemplate { break }
                }
                for child in node.getChildNodes() where child !== root {
                    extra.append(child)
                }
            }
        }

        if foundScript { appendWarning(.droppedUnsafeElement("script")) }
        if foundStyle { appendWarning(.droppedUnsafeElement("style")) }
        if foundTemplate { appendWarning(.droppedUnsafeElement("template")) }
    }

    private func renderNode(_ node: Node, context: HTMLToMarkdownRenderContext) throws -> String {
        if let text = node as? TextNode {
            return renderTextNode(text, context: context)
        }

        if let data = node as? DataNode {
            return context == .preformatted ? data.getWholeData() : ""
        }

        try checkCancellationPeriodically()

        guard let element = node as? Element else {
            return try renderChildren(of: node, context: context)
        }

        let tagName = element.tagNameNormal()

        switch tagName {
        case "script", "style", "template":
            appendWarning(.droppedUnsafeElement(tagName))
            return ""
        case "head", "meta", "link", "base", "title":
            return ""
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(tagName.dropFirst()) ?? 1
            let text = try renderInlineChildren(of: element)
            return block(String(repeating: "#", count: level) + " " + text)
        case "p":
            return block(try renderInlineChildren(of: element))
        case "br":
            // A literal break also survives inline whitespace normalization in table cells.
            return "<br>"
        case "hr":
            return block("---")
        case "strong", "b":
            return try wrapInline("**", childrenOf: element)
        case "em", "i":
            return try wrapInline("*", childrenOf: element)
        case "del", "s", "strike":
            return try wrapInline("~~", childrenOf: element)
        case "code":
            if element.parent()?.nodeName().lowercased() == "pre" {
                return rawText(in: element)
            }
            return inlineCode(rawText(in: element))
        case "pre":
            return fencedCodeBlock(for: element)
        case "a":
            return try link(for: element)
        case "img":
            return image(for: element)
        case "ul":
            return block(try renderList(element, ordered: false))
        case "ol":
            return block(try renderList(element, ordered: true))
        case "li":
            return try renderInlineChildren(of: element)
        case "blockquote":
            return block(blockquote(try renderChildren(of: element, context: .normal)))
        case "table":
            return block(try renderTable(element))
        case "thead", "tbody", "tfoot", "tr", "th", "td":
            return try renderInlineChildren(of: element)
        case "input":
            return inputFallback(for: element)
        case "textarea", "select", "button", "label", "option":
            return try renderInlineChildren(of: element)
        case "iframe", "video", "audio", "canvas", "svg":
            return try unsupportedMediaFallback(for: element, tagName: tagName)
        default:
            return escapeLineStartMarkers(in: try renderChildren(of: element, context: context))
        }
    }

    private func renderChildren(of node: Node, context: HTMLToMarkdownRenderContext) throws -> String {
        var parts: [String] = []
        for child in node.getChildNodes() {
            try checkCancellationPeriodically()
            let rendered = try renderNode(child, context: context)
            guard !rendered.isEmpty else { continue }
            if context != .preformatted, let previous = parts.last,
               needsEmphasisSeparator(between: previous, and: rendered) {
                parts.append("<!-- -->")
            }
            parts.append(rendered)
        }
        return parts.joined()
    }

    private func needsEmphasisSeparator(between left: String, and right: String) -> Bool {
        guard let tail = left.unicodeScalars.last, let head = right.unicodeScalars.first else { return false }
        let closes = tail == "*" || tail == "~"
        let opens = head == "*" || head == "~"
        if closes && tail == head { return true }
        // CommonMark's delimiter flanks depend on the rendered neighbors,
        // including text emitted by transparent elements such as spans.
        if opens && preventsDelimiter(inside: right.unicodeScalars.drop { $0 == head }.first, outside: tail) {
            return true
        }
        return closes && preventsDelimiter(inside: left.unicodeScalars.reversed().drop { $0 == tail }.first, outside: head)
    }

    private func preventsDelimiter(inside: Unicode.Scalar?, outside: Unicode.Scalar) -> Bool {
        guard let inside, !outside.properties.isWhitespace, !isDelimiterPunctuation(outside) else { return false }
        return isDelimiterPunctuation(inside)
    }

    private static let cachedWhitespaceCharacterSet = CharacterSet.whitespacesAndNewlines
    private static let cachedPunctuationCharacterSet = CharacterSet.punctuationCharacters

    private func isDelimiterPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        // CommonMark adds ASCII symbols to the Unicode punctuation classes.
        switch scalar.value {
        case 33...47, 58...64, 91...96, 123...126: return true
        default: return Self.cachedPunctuationCharacterSet.contains(scalar)
        }
    }

    private func renderInlineChildren(of node: Node) throws -> String {
        let rendered = collapseInlineWhitespace(try renderChildren(of: node, context: .normal))
        // A Markdown block marker can be split across adjacent inline DOM nodes
        // (for example `<span>1</span>. item`). Protect the combined visible
        // text as well as each individual text node.
        return escapeLineStartMarkers(in: rendered)
    }

    private func renderTextNode(_ textNode: TextNode, context: HTMLToMarkdownRenderContext) -> String {
        let text = textNode.getWholeText()
        if context == .preformatted {
            return text
        }

        let collapsed = collapseWhitespaceRuns(text)
        // collapseWhitespaceRuns 已把所有连续空白折叠为单个 ASCII 空格，因此纯空白结果只可能是 "" 或 " "。
        if collapsed.isEmpty { return "" }
        if collapsed == " " { return " " }

        return escapeMarkdownText(collapsed, context: context)
    }

    private func link(for element: Element) throws -> String {
        let label = try renderInlineChildren(of: element)
        let href = resolvedAttribute("href", for: element)
        guard !href.isEmpty else {
            return label
        }

        let title = attribute("title", for: element)
        let visibleLabel = label.isEmpty ? escapeMarkdownText(href, context: .normal) : label
        return "[\(visibleLabel)](\(escapeMarkdownDestination(href))\(markdownTitle(title)))"
    }

    private func image(for element: Element) -> String {
        let source = resolvedAttribute("src", for: element)
        guard !source.isEmpty else {
            appendWarning(.unsupportedElement("img"))
            return ""
        }

        let alt = escapeImageAlt(attribute("alt", for: element))
        let title = attribute("title", for: element)
        return "![\(alt)](\(escapeMarkdownDestination(source))\(markdownTitle(title)))"
    }

    private func inputFallback(for element: Element) -> String {
        let type = attribute("type", for: element).lowercased()
        if type == "checkbox" {
            return element.hasAttr("checked") ? "[x] " : "[ ] "
        }

        if let value = firstNonEmptyAttribute(["value", "placeholder", "aria-label"], for: element) {
            return escapeMarkdownText(value, context: .normal)
        }

        return ""
    }

    private func unsupportedMediaFallback(for element: Element, tagName: String) throws -> String {
        if let source = firstNonEmptyResolvedAttribute(["src", "poster", "href"], for: element) {
            let label = firstNonEmptyAttribute(["title", "aria-label", "alt"], for: element) ?? source
            appendWarning(.unsupportedElement(tagName))
            return "[\(escapeMarkdownText(label, context: .normal))](\(escapeMarkdownDestination(source)))"
        }

        let children = try renderInlineChildren(of: element)
        if !children.isEmpty {
            appendWarning(.unsupportedElement(tagName))
            return children
        }

        appendWarning(.unsupportedElement(tagName))
        return ""
    }

    private func fencedCodeBlock(for pre: Element) -> String {
        let codeElement = firstChildElement(named: "code", in: pre)
        let language = languageHint(from: codeElement ?? pre)
        let code = rawText(in: codeElement ?? pre).trimmingCharacters(in: .newlines)
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: code) + 1))
        let languageSuffix = language.map { escapeFenceLanguage($0) } ?? ""
        return block("\(fence)\(languageSuffix)\n\(code)\n\(fence)")
    }

    private func inlineCode(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let fence = String(repeating: "`", count: max(1, longestBacktickRun(in: text) + 1))
        let needsPadding = text.hasPrefix("`") || text.hasSuffix("`") || text.hasPrefix(" ") || text.hasSuffix(" ")
        let body = needsPadding ? " \(text) " : text
        return "\(fence)\(body)\(fence)"
    }

    private func rawText(in node: Node) -> String {
        if let text = node as? TextNode {
            return text.getWholeText()
        }

        if let data = node as? DataNode {
            return data.getWholeData()
        }

        return node.getChildNodes()
            .map { rawText(in: $0) }
            .joined()
    }

    private func renderList(_ list: Element, ordered: Bool) throws -> String {
        try cancellation.check()
        let rawStart = attribute("start", for: list)
        let requestedStart = Int(rawStart)
        let maximumMarker = 999_999_999 // CommonMark ordered markers allow 1–9 digits.
        let oversizedStart = (requestedStart ?? 1) > maximumMarker
            || (requestedStart == nil && rawStart.utf8.count > 9 && rawStart.utf8.allSatisfy { (48...57).contains($0) })
        if ordered, oversizedStart { appendWarning(.orderedListStartOutOfRange) }
        let start = ordered && !oversizedStart ? max(requestedStart ?? 1, 1) : 1
        let items = list.getChildNodes().compactMap { $0 as? Element }.filter { $0.tagNameNormal() == "li" }
        var lines: [String] = []

        for (offset, item) in items.enumerated() {
            try cancellation.check()
            // Later marker numbers do not set the rendered list's ordinal;
            // reuse the valid start when incrementing would exceed Markdown's limit.
            let number = offset <= maximumMarker - start ? start + offset : start
            let marker = ordered ? "\(number). " : "+ "
            let renderedItem = try renderListItem(item, marker: marker)
            if !renderedItem.isEmpty {
                lines.append(renderedItem)
            }
        }

        return lines.joined(separator: "\n")
    }

    private func renderListItem(_ item: Element, marker: String) throws -> String {
        let taskMarker = taskListMarker(in: item)
        var mainFragments: [String] = []
        var nestedLists: [String] = []
        var skippedTaskInput = false

        for child in item.getChildNodes() {
            if let childElement = child as? Element {
                let tagName = childElement.tagNameNormal()
                if tagName == "ul" || tagName == "ol" {
                    nestedLists.append(try renderList(childElement, ordered: tagName == "ol"))
                    continue
                }

                if !skippedTaskInput, tagName == "input", isCheckbox(childElement) {
                    skippedTaskInput = true
                    continue
                }
            }

            mainFragments.append(try renderNode(child, context: .normal))
        }

        var main = collapseInlineWhitespacePreservingFences(mainFragments.joined())
        if let taskMarker, !main.hasPrefix("[ ] ") && !main.hasPrefix("[x] ") {
            main = taskMarker + main
        }

        let mainLines = splitListItemLines(main)
        var outputLines: [String] = []

        if mainLines.isEmpty {
            outputLines.append(marker.trimmingCharacters(in: .whitespaces))
        } else {
            outputLines.append(marker + mainLines[0])
            for line in mainLines.dropFirst() {
                outputLines.append(String(repeating: " ", count: marker.count) + line)
            }
        }

        for nested in nestedLists where !nested.isEmpty {
            outputLines.append(indentBlock(nested, by: marker.count))
        }

        return outputLines.joined(separator: "\n")
    }

    private func taskListMarker(in item: Element) -> String? {
        for child in item.getChildNodes() {
            if let text = child as? TextNode,
               text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            guard let element = child as? Element,
                  element.tagNameNormal() == "input",
                  isCheckbox(element) else {
                return nil
            }

            return element.hasAttr("checked") ? "[x] " : "[ ] "
        }

        return nil
    }

    private func renderTable(_ table: Element) throws -> String {
        try cancellation.check()
        var cellRows: [[Element]] = []
        var columnCount = 0
        for row in tableRows(in: table) {
            try cancellation.check()
            let cells = tableCells(in: row)
            if !cells.isEmpty {
                cellRows.append(cells)
                columnCount = max(columnCount, cells.count)
            }
        }

        guard let header = cellRows.first else {
            appendWarning(.emptyVisibleContent)
            return ""
        }

        // Reserve the whole table, including its separator row, before
        // rendering nested cells or allocating any padding.
        let limit = max(0, options.inputBudget.maximumRenderedTableCells)
        let remaining = limit - renderedTableCellCount
        guard cellRows.count + 1 <= remaining / columnCount else {
            throw HTMLToMarkdownConversionError.tableOutputLimitExceeded
        }
        renderedTableCellCount += (cellRows.count + 1) * columnCount

        var markdown = ""
        for (index, cells) in cellRows.enumerated() {
            let rendered = try cells.map { cell in
                try cancellation.check()
                return try renderTableCell(cell)
            }
            if index > 0 { markdown.append("\n") }
            markdown.append(markdownTableRow(rendered.padded(to: columnCount, with: "")))
            if index == 0 {
                let alignments = header.map(tableAlignment).padded(to: columnCount, with: nil)
                markdown.append("\n")
                markdown.append(markdownTableRow(alignments.map { separator(for: $0) }))
            }
        }
        return markdown
    }

    private func tableRows(in table: Element) -> [Element] {
        // 直接按 DOM 前序收集属于当前 table 的 tr，遇到嵌套 table 立刻剪枝，
        // 避免 `table.select("tr")` CSS 解析与对每行回溯祖先。
        var rows: [Element] = []
        var stack: [Element] = []
        let initialChildren = table.children().array()
        for child in initialChildren.reversed() {
            stack.append(child)
        }
        while let element = stack.popLast() {
            let tag = element.tagNameNormal()
            if tag == "table" {
                continue
            }
            if tag == "tr" {
                rows.append(element)
                continue
            }
            let children = element.children().array()
            for child in children.reversed() {
                stack.append(child)
            }
        }
        return rows
    }

    private func tableCells(in row: Element) -> [Element] {
        row.children().filter { child in
            let tagName = child.tagNameNormal()
            return tagName == "th" || tagName == "td"
        }
    }

    private func renderTableCell(_ cell: Element) throws -> String {
        if cell.hasAttr("rowspan") || cell.hasAttr("colspan") {
            appendWarning(.flattenedTableSpan)
        }

        let rendered = collapseInlineWhitespace(try renderChildren(of: cell, context: .tableCell))
        return escapeTableCell(rendered)
    }

    private func tableAlignment(_ cell: Element) -> String? {
        let align = attribute("align", for: cell).lowercased()
        if ["left", "center", "right"].contains(align) {
            return align
        }

        let style = attribute("style", for: cell).lowercased()
        if style.contains("text-align: center") || style.contains("text-align:center") {
            return "center"
        }
        if style.contains("text-align: right") || style.contains("text-align:right") {
            return "right"
        }
        if style.contains("text-align: left") || style.contains("text-align:left") {
            return "left"
        }

        return nil
    }

    private func separator(for alignment: String?) -> String {
        switch alignment {
        case "left":
            return ":---"
        case "center":
            return ":---:"
        case "right":
            return "---:"
        default:
            return "---"
        }
    }

    private func markdownTableRow(_ row: [String]) -> String {
        "| " + row.joined(separator: " | ") + " |"
    }

    private func block(_ markdown: String) -> String {
        let trimmed = trimWhitespaceAndNewlinesFast(markdown)
        guard !trimmed.isEmpty else { return "" }
        return "\n\n\(trimmed)\n\n"
    }

    private func blockquote(_ markdown: String) -> String {
        let normalized = normalizeDocumentMarkdown(markdown)
        guard !normalized.isEmpty else { return "" }
        return normalized
            .components(separatedBy: .newlines)
            .map { line in
                line.isEmpty ? ">" : "> \(line)"
            }
            .joined(separator: "\n")
    }

    private func wrapInline(_ marker: String, childrenOf node: Node) throws -> String {
        let rendered = collapseWhitespaceRuns(try renderChildren(of: node, context: .normal))
        let content = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return rendered }
        let leading = rendered.hasPrefix(" ") ? " " : ""
        let trailing = rendered.hasSuffix(" ") ? " " : ""
        return "\(leading)\(marker)\(escapeLineStartMarkers(in: content))\(marker)\(trailing)"
    }

    private func normalizeDocumentMarkdown(_ markdown: String) -> String {
        guard !markdown.isEmpty else { return "" }
        // 单遍 UTF-8 物理行切分（处理 \r\n、\r、\n），延迟写出上一行分隔符，
        // 消除两次整串 replacingOccurrences 与 components(separatedBy:) 数组分配。
        let utf8 = markdown.utf8
        let endIdx = utf8.endIndex
        var lineStart = utf8.startIndex

        var result = ""
        result.reserveCapacity(utf8.count)
        var fenceLength: Int?
        var hasPrev = false
        var prevProtected = false
        var prevEmpty = true
        var newlineRun = 0

        func emitLine(_ rawLine: Substring) {
            let curLine: Substring
            let curProtected: Bool
            var appendCommentSuffix = false

            if let activeLength = fenceLength {
                curLine = rawLine
                curProtected = true
                if closingFenceLength(rawLine) >= activeLength {
                    fenceLength = nil
                }
            } else if let openingLength = fenceLengthLineLength(rawLine), openingLength >= 3 {
                fenceLength = openingLength
                curLine = rawLine
                curProtected = true
            } else if containsLiteralBR(rawLine), isBareBRLine(rawLine) {
                // On its own line a bare tag becomes an HTML block in CommonMark.
                curLine = rawLine
                appendCommentSuffix = true
                curProtected = false
            } else if isASCIIOrUnicodeWhitespaceOnly(rawLine) {
                curLine = rawLine[rawLine.startIndex..<rawLine.startIndex]
                curProtected = false
            } else {
                curLine = rawLine
                curProtected = false
            }

            if hasPrev {
                if prevProtected {
                    result.append("\n")
                    newlineRun = curProtected ? 0 : 1
                } else if !prevEmpty {
                    result.append("\n")
                    newlineRun = 1
                } else {
                    newlineRun += 1
                    if newlineRun <= 2 {
                        result.append("\n")
                    }
                }
            }

            if !curLine.isEmpty {
                result.append(contentsOf: curLine)
            }
            if appendCommentSuffix {
                result.append("<!-- -->")
            }

            hasPrev = true
            prevProtected = curProtected
            prevEmpty = curLine.isEmpty && !appendCommentSuffix
        }

        var cursor = lineStart
        while cursor < endIdx {
            let b = utf8[cursor]
            if b == 0x0A || b == 0x0D {
                emitLine(markdown[lineStart..<cursor])
                var next = utf8.index(after: cursor)
                if b == 0x0D, next < endIdx, utf8[next] == 0x0A {
                    next = utf8.index(after: next)
                }
                lineStart = next
                cursor = next
            } else {
                cursor = utf8.index(after: cursor)
            }
        }
        emitLine(markdown[lineStart..<endIdx])

        return trimWhitespaceAndNewlinesFast(result)
    }

    @inline(__always)
    private func containsLiteralBR(_ line: Substring) -> Bool {
        let utf8 = line.utf8
        guard utf8.count >= 4 else { return false }
        var i = utf8.startIndex
        let limit = utf8.index(utf8.endIndex, offsetBy: -3)
        while i < limit {
            if utf8[i] == UInt8(ascii: "<") {
                let i1 = utf8.index(after: i)
                let i2 = utf8.index(after: i1)
                let i3 = utf8.index(after: i2)
                if utf8[i1] == UInt8(ascii: "b") && utf8[i2] == UInt8(ascii: "r") && utf8[i3] == UInt8(ascii: ">") {
                    return true
                }
            }
            i = utf8.index(after: i)
        }
        return false
    }

    private func isBareBRLine(_ line: Substring) -> Bool {
        let content = fenceContent(in: line)
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        return trimmed == "<br>"
    }

    private func isASCIIOrUnicodeWhitespaceOnly(_ line: Substring) -> Bool {
        for b in line.utf8 {
            if b == 0x20 || b == 0x09 { continue }
            if b < 0x80 { return false }
            return line.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return true
    }

    private func trimWhitespaceAndNewlinesFast(_ text: String) -> String {
        let utf8 = text.utf8
        guard let first = utf8.first, let last = utf8.last else { return "" }
        let firstNonWS = first < 0x80 && first != 0x20 && !(first >= 0x09 && first <= 0x0D)
        let lastNonWS = last < 0x80 && last != 0x20 && !(last >= 0x09 && last <= 0x0D)
        if firstNonWS && lastNonWS { return text }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fenceLengthLineLength<S: StringProtocol>(_ line: S) -> Int? {
        let content = fenceContent(in: line)
        guard content.utf8.first == UInt8(ascii: "`") else { return nil }
        var length = 0
        var idx = content.utf8.startIndex
        let end = content.utf8.endIndex
        while idx < end && content.utf8[idx] == UInt8(ascii: "`") {
            length += 1
            idx = content.utf8.index(after: idx)
        }
        guard length >= 3 else { return nil }
        while idx < end {
            if content.utf8[idx] == UInt8(ascii: "`") { return nil }
            idx = content.utf8.index(after: idx)
        }
        return length
    }

    private func closingFenceLength<S: StringProtocol>(_ line: S) -> Int {
        let content = fenceContent(in: line)
        guard content.utf8.first == UInt8(ascii: "`") else { return 0 }
        var length = 0
        var idx = content.utf8.startIndex
        let end = content.utf8.endIndex
        while idx < end && content.utf8[idx] == UInt8(ascii: "`") {
            length += 1
            idx = content.utf8.index(after: idx)
        }
        while idx < end {
            let b = content.utf8[idx]
            if b != 0x20 && b != 0x09 { return 0 }
            idx = content.utf8.index(after: idx)
        }
        return length
    }

    private func fenceContent<S: StringProtocol>(in line: S) -> Substring {
        var content = Substring(line)
        while true {
            content = content.drop { $0 == " " || $0 == "\t" }
            if content.first == ">" {
                content = content.dropFirst()
                continue
            }

            if let first = content.first, first == "+" || first == "-" || first == "*",
               content.dropFirst().first == " " {
                content = content.dropFirst(2)
                continue
            }

            var digitCount = 0
            for character in content {
                guard character.isNumber else { break }
                digitCount += 1
            }
            if digitCount > 0 {
                let afterDigits = content.dropFirst(digitCount)
                if (afterDigits.first == "." || afterDigits.first == ")") && afterDigits.dropFirst().first == " " {
                    content = afterDigits.dropFirst(2)
                    continue
                }
            }
            return content
        }
    }

    private func collapseInlineWhitespace(_ markdown: String) -> String {
        collapseWhitespaceRuns(markdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func collapseInlineWhitespacePreservingFences(_ markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var output: [String] = []
        var inlineParts: [String] = []
        var fenceLength: Int?

        func flushInline() {
            let text = collapseInlineWhitespace(inlineParts.joined(separator: " "))
            if !text.isEmpty { output.append(text) }
            inlineParts.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if fenceLength == nil {
                if let openingLength = fenceLengthLineLength(line) {
                    flushInline()
                    fenceLength = openingLength
                    output.append(line)
                } else {
                    inlineParts.append(line)
                }
            } else {
                output.append(line)
                if closingFenceLength(line) >= fenceLength! {
                    fenceLength = nil
                }
            }
        }

        flushInline()
        return output.joined(separator: "\n")
    }

    private func splitListItemLines(_ markdown: String) -> [String] {
        guard !markdown.isEmpty else { return [] }
        return markdown.components(separatedBy: .newlines)
    }

    private func collapseWhitespaceRuns(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var mutable = text
        let needsCollapse: Bool = mutable.withUTF8 { bytes in
            var prevSpace = false
            for i in 0..<bytes.count {
                let b = bytes[i]
                if b == 0x20 {
                    if prevSpace { return true }
                    prevSpace = true
                } else if b >= 0x09 && b <= 0x0D {
                    return true
                } else if b >= 0x80 {
                    return true
                } else {
                    prevSpace = false
                }
            }
            return false
        }
        guard needsCollapse else { return text }

        var output = ""
        output.reserveCapacity(text.utf8.count)
        var previousWasWhitespace = false

        for scalar in text.unicodeScalars {
            let isWS: Bool
            if scalar.value < 0x80 {
                let v = scalar.value
                isWS = v == 0x20 || (v >= 0x09 && v <= 0x0D)
            } else {
                isWS = Self.cachedWhitespaceCharacterSet.contains(scalar)
            }
            if isWS {
                if !previousWasWhitespace {
                    output.append(" ")
                    previousWasWhitespace = true
                }
            } else {
                output.unicodeScalars.append(scalar)
                previousWasWhitespace = false
            }
        }

        return output
    }

    private func escapeMarkdownText(_ text: String, context: HTMLToMarkdownRenderContext) -> String {
        guard !text.isEmpty else { return text }
        var mutable = text
        let escaped: String = mutable.withUTF8 { bytes in
            let count = bytes.count
            // 快速预检：无特殊 Markdown 标点且无 `www.`/`WWW.` 时零拷贝直接返回原串。
            var needsWork = false
            var wRun = 0
            for i in 0..<count {
                let b = bytes[i]
                switch b {
                case UInt8(ascii: "@"), UInt8(ascii: "\\"), UInt8(ascii: "["), UInt8(ascii: "]"),
                     UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: ":"),
                     UInt8(ascii: "`"), UInt8(ascii: "<"), UInt8(ascii: ">"):
                    needsWork = true
                case UInt8(ascii: "w"), UInt8(ascii: "W"):
                    wRun += 1
                    continue
                case UInt8(ascii: "."):
                    if wRun >= 3 { needsWork = true }
                    wRun = 0
                default:
                    wRun = 0
                }
                if needsWork { break }
            }
            guard needsWork else { return text }

            // 单遍 UTF-8 合并完成 Markdown 标点转义、@ 邮箱注释阻断与 www. 自动链接转义。
            var out: [UInt8] = []
            out.reserveCapacity(count + 16)
            var run = 0
            for i in 0..<count {
                let b = bytes[i]
                switch b {
                case UInt8(ascii: "@"):
                    // Split GFM email autolinks with a zero-text CommonMark HTML
                    // comment. The vendored MarkdownUI renderer intentionally
                    // ignores comments just like cmark's HTML renderer.
                    out.append(contentsOf: "@<!-- -->".utf8)
                    run = 0
                case UInt8(ascii: "\\"), UInt8(ascii: "["), UInt8(ascii: "]"),
                     UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: ":"),
                     UInt8(ascii: "`"), UInt8(ascii: "<"), UInt8(ascii: ">"):
                    out.append(UInt8(ascii: "\\"))
                    out.append(b)
                    run = 0
                case UInt8(ascii: "w"), UInt8(ascii: "W"):
                    out.append(b)
                    run += 1
                case UInt8(ascii: "."):
                    if run >= 3 {
                        out.append(UInt8(ascii: "\\"))
                    }
                    out.append(b)
                    run = 0
                default:
                    out.append(b)
                    run = 0
                }
            }
            return String(decoding: out, as: UTF8.self)
        }

        return escapeLineStartMarkers(in: escaped)
    }

    private func escapeImageAlt(_ text: String) -> String {
        escapeMarkdownText(text, context: .normal)
            .replacingOccurrences(of: "\n", with: " ")
    }

    private func escapeTableCell(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    // 行首标记转义的 5 个模式是编译期常量：Foundation 的 regularExpression
    // 选项每次搜索都会重建 NSRegularExpression，预编译后同一引擎同一语义。
    private static let orderedListMarkerRegex = try! NSRegularExpression(pattern: #"^( {0,3})\d{1,9}[.)](?=\s)"#)
    private static let lineStartMarkerRegexes = [
        try! NSRegularExpression(pattern: #"^( {0,3})#{1,6}(?=\s|$)"#),
        try! NSRegularExpression(pattern: #"^( {0,3})>"#),
        try! NSRegularExpression(pattern: #"^( {0,3})[-+*](?=\s)"#),
        try! NSRegularExpression(pattern: #"^( {0,3})([-*_])(?:\2\2)+\s*$"#),
    ]

    func escapeLineStartMarkers(in text: String) -> String {
        // O(1) 首字节快速早退：全部 5 条行首正则均以 ^( {0,3}) 开头，紧随首字符只可能是
        // '#'、'>'、'-'、'+'、'*'、'_'、ASCII 数字 '0'...'9'，或非 ASCII（如全角数字 \d）。
        // 同时定位首个 UTF-8 换行字节（兼容 LF 与 CRLF）并检查其后是否还有非空白正文。
        var mutable = text
        let scan: (mayMatch: Bool, firstBreakUTF8: Int?, hasTrailingNonWhitespace: Bool) = mutable.withUTF8 { bytes in
            let count = bytes.count
            var i = 0
            while i < count && i < 3 && bytes[i] == 0x20 {
                i += 1
            }
            guard i < count else { return (false, nil, false) }
            let first = bytes[i]
            let mayMatch: Bool
            if first >= 0x80 {
                mayMatch = true
            } else {
                switch first {
                case UInt8(ascii: "#"), UInt8(ascii: ">"), UInt8(ascii: "-"),
                     UInt8(ascii: "+"), UInt8(ascii: "*"), UInt8(ascii: "_"),
                     UInt8(ascii: "0")...UInt8(ascii: "9"):
                    mayMatch = true
                default:
                    mayMatch = false
                }
            }
            guard mayMatch else { return (false, nil, false) }

            // 查找首行末尾换行符（0x0A 或 0x0D），把该换行字节本身保留在切片末尾供 (?=\s) 匹配。
            var lineBreakIndex: Int?
            var j = i
            while j < count {
                let b = bytes[j]
                if b == 0x0A || b == 0x0D {
                    lineBreakIndex = j
                    break
                }
                j += 1
            }
            guard let br = lineBreakIndex else {
                return (true, nil, false)
            }
            // 检查换行后是否存在任何非空白内容：若仅含 ASCII/Unicode 空白，水平分割线正则仍须检查整串；
            // 若存在真实非空白正文，整串匹配 `... \s*$` 的水平分割线正则必不匹配，直接跳过。
            var k = br + 1
            var hasNonWS = false
            while k < count {
                let b = bytes[k]
                if b >= 0x80 {
                    let startIdx = text.utf8.index(text.startIndex, offsetBy: k)
                    hasNonWS = text[startIdx...].unicodeScalars.contains {
                        !Self.cachedWhitespaceCharacterSet.contains($0)
                    }
                    break
                }
                if b != 0x20 && (b < 0x09 || b > 0x0D) {
                    hasNonWS = true
                    break
                }
                k += 1
            }
            return (true, br, hasNonWS)
        }

        guard scan.mayMatch else { return text }

        // 若有后续换行：保留首个换行字节（br + 1）供 (?=\s) 精准匹配 "1.\n" / "-\n"，
        // 避免对 500KB 多行子树整串 UTF-16 桥接；同时在有后续非空白时跳过末条水平分割线正则。
        let prefixEndIndex: String.Index
        if let br = scan.firstBreakUTF8 {
            prefixEndIndex = text.utf8.index(text.startIndex, offsetBy: br + 1)
        } else {
            prefixEndIndex = text.endIndex
        }
        let isTruncatedToFirstLine = prefixEndIndex != text.endIndex
        let prefix = isTruncatedToFirstLine ? String(text[..<prefixEndIndex]) : text
        let fullRange = NSRange(prefix.startIndex..., in: prefix)

        if let match = Self.orderedListMarkerRegex.firstMatch(in: prefix, range: fullRange),
           let range = Range(match.range, in: prefix),
           let marker = prefix[range].last,
           let markerRange = prefix.range(of: String(marker), options: .backwards, range: range) {
            let escapedPrefix = String(prefix[..<markerRange.lowerBound]) + "\\\(marker)" + prefix[markerRange.upperBound...]
            return isTruncatedToFirstLine ? escapedPrefix + text[prefixEndIndex...] : escapedPrefix
        }

        let regexLimit = (isTruncatedToFirstLine && scan.hasTrailingNonWhitespace)
            ? (Self.lineStartMarkerRegexes.count - 1)
            : Self.lineStartMarkerRegexes.count

        for regexIndex in 0..<regexLimit {
            let regex = Self.lineStartMarkerRegexes[regexIndex]
            let usesFullText = regexIndex == Self.lineStartMarkerRegexes.count - 1 && isTruncatedToFirstLine
            let target = usesFullText ? text : prefix
            let targetRange = usesFullText
                ? NSRange(text.startIndex..., in: text)
                : fullRange
            guard let match = regex.firstMatch(in: target, range: targetRange),
                  let range = Range(match.range, in: target) else { continue }
            let marker = String(target[range])
            guard let character = marker.first(where: { !$0.isWhitespace }) else { continue }
            guard let characterRange = marker.range(of: String(character)) else { continue }
            let escapedMarker = marker.replacingCharacters(
                in: characterRange,
                with: "\\\(character)"
            )
            let escapedTarget = String(target[..<range.lowerBound]) + escapedMarker + target[range.upperBound...]
            if !usesFullText && isTruncatedToFirstLine {
                return escapedTarget + text[prefixEndIndex...]
            }
            return escapedTarget
        }

        return text
    }

    private func escapeMarkdownDestination(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ")", with: "\\)")
    }

    private func markdownTitle(_ title: String) -> String {
        guard !title.isEmpty else { return "" }
        let escaped = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return " \"\(escaped)\""
    }

    private func escapeFenceLanguage(_ language: String) -> String {
        language
            .filter { !$0.isWhitespace && $0 != "`" }
    }

    private func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var current = 0
        for b in text.utf8 {
            if b == 0x60 {
                current += 1
                if current > longest { longest = current }
            } else {
                current = 0
            }
        }
        return longest
    }

    private func indentBlock(_ block: String, by width: Int) -> String {
        let indent = String(repeating: " ", count: width)
        return block
            .components(separatedBy: .newlines)
            .map { $0.isEmpty ? "" : indent + $0 }
            .joined(separator: "\n")
    }

    private func languageHint(from element: Element?) -> String? {
        guard let element else { return nil }

        for attributeName in ["data-language", "data-lang"] {
            let value = attribute(attributeName, for: element)
            if !value.isEmpty { return value }
        }

        let classValue = attribute("class", for: element)
        for part in classValue.split(whereSeparator: { $0.isWhitespace }) {
            let value = String(part)
            if value.hasPrefix("language-") {
                return String(value.dropFirst("language-".count))
            }
            if value.hasPrefix("lang-") {
                return String(value.dropFirst("lang-".count))
            }
        }

        return nil
    }

    private func firstChildElement(named tagName: String, in element: Element) -> Element? {
        element.children().first { $0.tagNameNormal() == tagName }
    }

    private func isCheckbox(_ element: Element) -> Bool {
        attribute("type", for: element).lowercased() == "checkbox"
    }

    private func attribute(_ name: String, for element: Element) -> String {
        (try? element.attr(name)) ?? ""
    }

    private func resolvedAttribute(_ name: String, for element: Element) -> String {
        if options.baseURL != nil || !element.getBaseUri().isEmpty {
            let absolute = (try? element.attr("abs:\(name)")) ?? ""
            if !absolute.isEmpty {
                return absolute
            }
            return attribute(name, for: element)
        }
        let raw = attribute(name, for: element)
        if raw.utf8.contains(UInt8(ascii: ":")) {
            let absolute = (try? element.attr("abs:\(name)")) ?? ""
            if !absolute.isEmpty {
                return absolute
            }
        }
        return raw
    }

    private func firstNonEmptyAttribute(_ names: [String], for element: Element) -> String? {
        for name in names {
            let value = attribute(name, for: element)
            if !value.isEmpty { return value }
        }
        return nil
    }

    private func firstNonEmptyResolvedAttribute(_ names: [String], for element: Element) -> String? {
        for name in names {
            let value = resolvedAttribute(name, for: element)
            if !value.isEmpty { return value }
        }
        return nil
    }

    private func appendWarning(_ warning: HTMLToMarkdownWarning) {
        if !warnings.contains(warning) {
            warnings.append(warning)
        }
    }
}

private extension Array {
    func padded(to size: Int, with value: Element) -> [Element] {
        if count >= size { return self }
        return self + Array(repeating: value, count: size - count)
    }
}
