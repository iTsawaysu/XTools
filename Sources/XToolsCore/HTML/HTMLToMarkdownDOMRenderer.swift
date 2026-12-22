import Foundation

private enum HTMLToMarkdownRenderContext {
    case normal
    case preformatted
    case tableCell
}

final class HTMLToMarkdownDOMRenderer {
    private static let maximumRenderDepth = 64
    private let options: HTMLToMarkdownOptions
    private let cancellation: CancellationChecker
    private var warnings: [HTMLToMarkdownWarning] = []
    private var renderedTableCellCount = 0
    private var cancellationCounter = 0
    private var doc: FastHTMLDocument!
    private var effectiveBaseURL: URL?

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
            let document = try FastHTMLDocument.parse(
                trimmed,
                baseURI: baseURI,
                isFragment: false,
                cancellation: cancellation
            )
            self.doc = document
            self.effectiveBaseURL = document.baseURI.isEmpty ? options.baseURL : URL(string: document.baseURI)
            try cancellation.check()
            let root = document.bodyIndex
            try validateRenderDepthAndRecordUnsafe(root: root)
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

    private func validateRenderDepthAndRecordUnsafe(root: Int32) throws {
        var foundScript = false
        var foundStyle = false
        var foundTemplate = false

        var pending: [(node: Int32, depth: Int)] = [(root, 0)]
        pending.reserveCapacity(64)
        while let (node, depth) = pending.popLast() {
            try checkCancellationPeriodically()
            if case .element(let tag, _, _) = doc.nodes[Int(node)].kind {
                switch tag {
                case "script": foundScript = true
                case "style": foundStyle = true
                case "template": foundTemplate = true
                default: break
                }
            }
            let firstChild = doc.nodes[Int(node)].firstChild
            guard firstChild < 0 || depth <= Self.maximumRenderDepth else {
                throw HTMLToMarkdownConversionError.domDepthExceeded(Self.maximumRenderDepth)
            }
            var child = firstChild
            while child >= 0 {
                pending.append((child, depth + 1))
                child = doc.nodes[Int(child)].nextSibling
            }
        }

        if root != 0, !(foundScript && foundStyle && foundTemplate) {
            var extra: [Int32] = [0]
            while let node = extra.popLast() {
                try checkCancellationPeriodically()
                if node == root { continue }
                if case .element(let tag, _, _) = doc.nodes[Int(node)].kind {
                    switch tag {
                    case "script": foundScript = true
                    case "style": foundStyle = true
                    case "template": foundTemplate = true
                    default: break
                    }
                    if foundScript && foundStyle && foundTemplate { break }
                }
                var child = doc.nodes[Int(node)].firstChild
                while child >= 0 {
                    if child != root { extra.append(child) }
                    child = doc.nodes[Int(child)].nextSibling
                }
            }
        }

        if foundScript { appendWarning(.droppedUnsafeElement("script")) }
        if foundStyle { appendWarning(.droppedUnsafeElement("style")) }
        if foundTemplate { appendWarning(.droppedUnsafeElement("template")) }
    }

    private func renderNode(_ node: Int32, context: HTMLToMarkdownRenderContext) throws -> String {
        switch doc.nodes[Int(node)].kind {
        case .text(let text):
            return renderText(text, context: context)
        case .data(let raw):
            return context == .preformatted ? raw : ""
        case .document:
            return try renderChildren(of: node, context: context)
        case .element(let tagName, _, _):
            try checkCancellationPeriodically()
            switch tagName {
            case "script", "style", "template":
                appendWarning(.droppedUnsafeElement(tagName))
                return ""
            case "head", "meta", "link", "base", "title":
                return ""
            case "h1", "h2", "h3", "h4", "h5", "h6":
                let level = Int(tagName.dropFirst()) ?? 1
                let text = try renderInlineChildren(of: node)
                return block(String(repeating: "#", count: level) + " " + text)
            case "p":
                return block(try renderInlineChildren(of: node))
            case "br":
                return "<br>"
            case "hr":
                return block("---")
            case "strong", "b":
                return try wrapInline("**", childrenOf: node)
            case "em", "i":
                return try wrapInline("*", childrenOf: node)
            case "del", "s", "strike":
                return try wrapInline("~~", childrenOf: node)
            case "code":
                let parentIdx = doc.nodes[Int(node)].parent
                if parentIdx >= 0, doc.tagName(of: parentIdx) == "pre" {
                    return rawText(in: node)
                }
                return inlineCode(rawText(in: node))
            case "pre":
                return fencedCodeBlock(for: node)
            case "a":
                return try link(for: node)
            case "img":
                return image(for: node)
            case "ul":
                return block(try renderList(node, ordered: false))
            case "ol":
                return block(try renderList(node, ordered: true))
            case "li":
                return try renderInlineChildren(of: node)
            case "blockquote":
                return block(blockquote(try renderChildren(of: node, context: .normal)))
            case "table":
                return block(try renderTable(node))
            case "thead", "tbody", "tfoot", "tr", "th", "td":
                return try renderInlineChildren(of: node)
            case "input":
                return inputFallback(for: node)
            case "textarea", "select", "button", "label", "option":
                return try renderInlineChildren(of: node)
            case "iframe", "video", "audio", "canvas", "svg":
                return try unsupportedMediaFallback(for: node, tagName: tagName)
            default:
                return escapeLineStartMarkers(in: try renderChildren(of: node, context: context))
            }
        }
    }

    private func renderChildren(of node: Int32, context: HTMLToMarkdownRenderContext) throws -> String {
        var parts: [String] = []
        var child = doc.nodes[Int(node)].firstChild
        while child >= 0 {
            try checkCancellationPeriodically()
            let rendered = try renderNode(child, context: context)
            if !rendered.isEmpty {
                if context != .preformatted, let previous = parts.last,
                   needsEmphasisSeparator(between: previous, and: rendered) {
                    parts.append("<!-- -->")
                }
                parts.append(rendered)
            }
            child = doc.nodes[Int(child)].nextSibling
        }
        if parts.isEmpty { return "" }
        if parts.count == 1 { return parts[0] }
        return parts.joined()
    }

    private func needsEmphasisSeparator(between left: String, and right: String) -> Bool {
        guard let tail = left.unicodeScalars.last, let head = right.unicodeScalars.first else { return false }
        let closes = tail == "*" || tail == "~"
        let opens = head == "*" || head == "~"
        if closes && tail == head { return true }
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
        switch scalar.value {
        case 33...47, 58...64, 91...96, 123...126: return true
        default: return Self.cachedPunctuationCharacterSet.contains(scalar)
        }
    }

    private func renderInlineChildren(of node: Int32) throws -> String {
        let rendered = collapseInlineWhitespace(try renderChildren(of: node, context: .normal))
        return escapeLineStartMarkers(in: rendered)
    }

    private func renderText(_ text: String, context: HTMLToMarkdownRenderContext) -> String {
        if context == .preformatted {
            return text
        }

        let collapsed = collapseWhitespaceRuns(text)
        if collapsed.isEmpty { return "" }
        if collapsed == " " { return " " }

        return escapeMarkdownText(collapsed, context: context)
    }

    private func link(for element: Int32) throws -> String {
        let label = try renderInlineChildren(of: element)
        let href = resolvedAttribute("href", for: element)
        guard !href.isEmpty else {
            return label
        }

        let title = attribute("title", for: element)
        let visibleLabel = label.isEmpty ? escapeMarkdownText(href, context: .normal) : label
        return "[\(visibleLabel)](\(escapeMarkdownDestination(href))\(markdownTitle(title)))"
    }

    private func image(for element: Int32) -> String {
        let source = resolvedAttribute("src", for: element)
        guard !source.isEmpty else {
            appendWarning(.unsupportedElement("img"))
            return ""
        }

        let alt = escapeImageAlt(attribute("alt", for: element))
        let title = attribute("title", for: element)
        return "![\(alt)](\(escapeMarkdownDestination(source))\(markdownTitle(title)))"
    }

    private func inputFallback(for element: Int32) -> String {
        let type = attribute("type", for: element).lowercased()
        if type == "checkbox" {
            return doc.hasAttribute("checked", on: element) ? "[x] " : "[ ] "
        }

        if let value = firstNonEmptyAttribute(["value", "placeholder", "aria-label"], for: element) {
            return escapeMarkdownText(value, context: .normal)
        }

        return ""
    }

    private func unsupportedMediaFallback(for element: Int32, tagName: String) throws -> String {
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

    private func fencedCodeBlock(for pre: Int32) -> String {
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

    private func rawText(in node: Int32) -> String {
        var out = ""
        appendRawText(in: node, into: &out)
        return out
    }

    private func appendRawText(in node: Int32, into out: inout String) {
        switch doc.nodes[Int(node)].kind {
        case .text(let s), .data(let s):
            out.append(s)
        case .document, .element:
            var child = doc.nodes[Int(node)].firstChild
            while child >= 0 {
                appendRawText(in: child, into: &out)
                child = doc.nodes[Int(child)].nextSibling
            }
        }
    }

    private func renderList(_ list: Int32, ordered: Bool) throws -> String {
        try cancellation.check()
        let rawStart = attribute("start", for: list)
        let requestedStart = Int(rawStart)
        let maximumMarker = 999_999_999
        let oversizedStart = (requestedStart ?? 1) > maximumMarker
            || (requestedStart == nil && rawStart.utf8.count > 9 && rawStart.utf8.allSatisfy { (48...57).contains($0) })
        if ordered, oversizedStart { appendWarning(.orderedListStartOutOfRange) }
        let start = ordered && !oversizedStart ? max(requestedStart ?? 1, 1) : 1

        var items: [Int32] = []
        var child = doc.nodes[Int(list)].firstChild
        while child >= 0 {
            if doc.tagName(of: child) == "li" {
                items.append(child)
            }
            child = doc.nodes[Int(child)].nextSibling
        }

        var lines: [String] = []
        lines.reserveCapacity(items.count)
        for (offset, item) in items.enumerated() {
            try cancellation.check()
            let number = offset <= maximumMarker - start ? start + offset : start
            let marker = ordered ? "\(number). " : "+ "
            let renderedItem = try renderListItem(item, marker: marker)
            if !renderedItem.isEmpty {
                lines.append(renderedItem)
            }
        }

        return lines.joined(separator: "\n")
    }

    private func renderListItem(_ item: Int32, marker: String) throws -> String {
        let taskMarker = taskListMarker(in: item)
        var mainFragments: [String] = []
        var nestedLists: [String] = []
        var skippedTaskInput = false

        var child = doc.nodes[Int(item)].firstChild
        while child >= 0 {
            if let tagName = doc.tagName(of: child) {
                if tagName == "ul" || tagName == "ol" {
                    nestedLists.append(try renderList(child, ordered: tagName == "ol"))
                    child = doc.nodes[Int(child)].nextSibling
                    continue
                }

                if !skippedTaskInput, tagName == "input", isCheckbox(child) {
                    skippedTaskInput = true
                    child = doc.nodes[Int(child)].nextSibling
                    continue
                }
            }

            mainFragments.append(try renderNode(child, context: .normal))
            child = doc.nodes[Int(child)].nextSibling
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

    private func taskListMarker(in item: Int32) -> String? {
        var child = doc.nodes[Int(item)].firstChild
        while child >= 0 {
            if case .text(let s) = doc.nodes[Int(child)].kind,
               s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                child = doc.nodes[Int(child)].nextSibling
                continue
            }

            guard doc.tagName(of: child) == "input", isCheckbox(child) else {
                return nil
            }

            return doc.hasAttribute("checked", on: child) ? "[x] " : "[ ] "
        }

        return nil
    }

    private func renderTable(_ table: Int32) throws -> String {
        try cancellation.check()
        var cellRows: [[Int32]] = []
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

    private func tableRows(in table: Int32) -> [Int32] {
        var rows: [Int32] = []
        var stack: [Int32] = []
        var c = doc.nodes[Int(table)].lastChild
        while c >= 0 {
            if doc.tagName(of: c) != nil { stack.append(c) }
            c = doc.nodes[Int(c)].prevSibling
        }
        while let element = stack.popLast() {
            guard let tag = doc.tagName(of: element) else { continue }
            if tag == "table" {
                continue
            }
            if tag == "tr" {
                rows.append(element)
                continue
            }
            var child = doc.nodes[Int(element)].lastChild
            while child >= 0 {
                if doc.tagName(of: child) != nil { stack.append(child) }
                child = doc.nodes[Int(child)].prevSibling
            }
        }
        return rows
    }

    private func tableCells(in row: Int32) -> [Int32] {
        var cells: [Int32] = []
        var child = doc.nodes[Int(row)].firstChild
        while child >= 0 {
            if let tag = doc.tagName(of: child), tag == "th" || tag == "td" {
                cells.append(child)
            }
            child = doc.nodes[Int(child)].nextSibling
        }
        return cells
    }

    private func renderTableCell(_ cell: Int32) throws -> String {
        if doc.hasAttribute("rowspan", on: cell) || doc.hasAttribute("colspan", on: cell) {
            appendWarning(.flattenedTableSpan)
        }

        let rendered = collapseInlineWhitespace(try renderChildren(of: cell, context: .tableCell))
        return escapeTableCell(rendered)
    }

    private func tableAlignment(_ cell: Int32) -> String? {
        let align = attribute("align", for: cell).lowercased()
        if align == "left" || align == "center" || align == "right" {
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

    private func wrapInline(_ marker: String, childrenOf node: Int32) throws -> String {
        let rendered = collapseWhitespaceRuns(try renderChildren(of: node, context: .normal))
        let content = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return rendered }
        let leading = rendered.hasPrefix(" ") ? " " : ""
        let trailing = rendered.hasSuffix(" ") ? " " : ""
        return "\(leading)\(marker)\(escapeLineStartMarkers(in: content))\(marker)\(trailing)"
    }

    private func normalizeDocumentMarkdown(_ markdown: String) -> String {
        guard !markdown.isEmpty else { return "" }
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
        guard markdown.utf8.contains(UInt8(ascii: "`")) else {
            return collapseInlineWhitespace(markdown)
        }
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

            var out: [UInt8] = []
            out.reserveCapacity(count + 16)
            var run = 0
            for i in 0..<count {
                let b = bytes[i]
                switch b {
                case UInt8(ascii: "@"):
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
        guard text.utf8.contains(where: { $0 == 0x0A || $0 == UInt8(ascii: "|") }) else { return text }
        var mutable = text
        return mutable.withUTF8 { bytes in
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count + 8)
            for b in bytes {
                if b == 0x0A {
                    out.append(contentsOf: "<br>".utf8)
                } else if b == UInt8(ascii: "|") {
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "|"))
                } else {
                    out.append(b)
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    /// Pure UTF-8 byte matcher replacing 5 NSRegularExpression calls (zero ObjC/ICU regex overhead).
    func escapeLineStartMarkers(in text: String) -> String {
        var mutable = text
        let escapeByteOffset: Int? = mutable.withUTF8 { bytes -> Int? in
            let count = bytes.count
            var i = 0
            while i < count && i < 3 && bytes[i] == 0x20 { i += 1 }
            guard i < count else { return nil }

            @inline(__always)
            func isWhitespaceAt(_ idx: Int) -> Bool {
                guard idx < count else { return false }
                let b = bytes[idx]
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) { return true }
                if b < 0x80 { return false }
                let si = text.utf8.index(text.startIndex, offsetBy: idx)
                return Self.cachedWhitespaceCharacterSet.contains(text.unicodeScalars[si])
            }

            let first = bytes[i]
            // 1. Ordered list marker: ^( {0,3})\d{1,9}[.)](?=\s) (including Unicode decimal digits e.g. fullwidth １)
            if first >= 0x30 && first <= 0x39 {
                var j = i
                var digits = 0
                while j < count && digits < 9 && bytes[j] >= 0x30 && bytes[j] <= 0x39 {
                    j += 1
                    digits += 1
                }
                if j < count && (bytes[j] == UInt8(ascii: ".") || bytes[j] == UInt8(ascii: ")")) && isWhitespaceAt(j + 1) {
                    return j
                }
                return nil
            }
            if first >= 0x80 {
                var si = text.utf8.index(text.startIndex, offsetBy: i)
                var digits = 0
                while si < text.endIndex && digits < 9 {
                    let sc = text.unicodeScalars[si]
                    guard sc.properties.numericType == .decimal else { break }
                    si = text.unicodeScalars.index(after: si)
                    digits += 1
                }
                if digits > 0 {
                    let j = text.utf8.distance(from: text.startIndex, to: si)
                    if j < count && (bytes[j] == UInt8(ascii: ".") || bytes[j] == UInt8(ascii: ")")) && isWhitespaceAt(j + 1) {
                        return j
                    }
                }
                return nil
            }
            // 2. ATX heading: ^( {0,3})#{1,6}(?=\s|$)
            if first == UInt8(ascii: "#") {
                var j = i
                var hashes = 0
                while j < count && hashes < 6 && bytes[j] == UInt8(ascii: "#") {
                    j += 1
                    hashes += 1
                }
                if j == count || isWhitespaceAt(j) {
                    return i
                }
                return nil
            }
            // 3. Blockquote: ^( {0,3})>
            if first == UInt8(ascii: ">") {
                return i
            }
            // 4. Unordered list or thematic break: -, +, *, _
            if first == UInt8(ascii: "-") || first == UInt8(ascii: "+") || first == UInt8(ascii: "*") || first == UInt8(ascii: "_") {
                if first != UInt8(ascii: "_") && isWhitespaceAt(i + 1) {
                    return i
                }
                if first != UInt8(ascii: "+") {
                    // Thematic break: ^( {0,3})([-*_])(?:\2\2)+\s*$
                    var j = i
                    while j < count && bytes[j] == first { j += 1 }
                    let runLen = j - i
                    if runLen >= 3 && (runLen % 2 == 1) {
                        var k = j
                        var onlyWS = true
                        while k < count {
                            let b = bytes[k]
                            if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                                k += 1
                            } else if b >= 0x80 {
                                let si = text.utf8.index(text.startIndex, offsetBy: k)
                                onlyWS = text[si...].unicodeScalars.allSatisfy { Self.cachedWhitespaceCharacterSet.contains($0) }
                                break
                            } else {
                                onlyWS = false
                                break
                            }
                        }
                        if onlyWS { return i }
                    }
                }
                return nil
            }
            return nil
        }

        guard let offset = escapeByteOffset else { return text }
        let idx = text.utf8.index(text.startIndex, offsetBy: offset)
        return String(text[..<idx]) + "\\" + String(text[idx...])
    }

    private func escapeMarkdownDestination(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == UInt8(ascii: "\\") || $0 == UInt8(ascii: ")") }) else { return text }
        var mutable = text
        return mutable.withUTF8 { bytes in
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count + 4)
            for b in bytes {
                if b == UInt8(ascii: "\\") || b == UInt8(ascii: ")") {
                    out.append(UInt8(ascii: "\\"))
                }
                out.append(b)
            }
            return String(decoding: out, as: UTF8.self)
        }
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

    private func languageHint(from element: Int32?) -> String? {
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

    private func firstChildElement(named tagName: String, in element: Int32) -> Int32? {
        var child = doc.nodes[Int(element)].firstChild
        while child >= 0 {
            if doc.tagName(of: child) == tagName { return child }
            child = doc.nodes[Int(child)].nextSibling
        }
        return nil
    }

    private func isCheckbox(_ element: Int32) -> Bool {
        attribute("type", for: element).lowercased() == "checkbox"
    }

    private func attribute(_ name: String, for element: Int32) -> String {
        doc.attribute(name, on: element) ?? ""
    }

    private func resolvedAttribute(_ name: String, for element: Int32) -> String {
        guard let rawAttr = doc.attribute(name, on: element) else { return "" }
        let raw = rawAttr.trimmingCharacters(in: .whitespacesAndNewlines)
        if let base = effectiveBaseURL {
            if raw.isEmpty {
                return base.absoluteString
            }
            if let resolved = URL(string: raw, relativeTo: base)?.absoluteURL.absoluteString {
                return resolved
            }
            return raw
        }
        if raw.utf8.contains(UInt8(ascii: ":")),
           let url = URL(string: raw),
           url.scheme != nil {
            return url.absoluteString
        }
        return raw
    }

    private func firstNonEmptyAttribute(_ names: [String], for element: Int32) -> String? {
        for name in names {
            let value = attribute(name, for: element)
            if !value.isEmpty { return value }
        }
        return nil
    }

    private func firstNonEmptyResolvedAttribute(_ names: [String], for element: Int32) -> String? {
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
