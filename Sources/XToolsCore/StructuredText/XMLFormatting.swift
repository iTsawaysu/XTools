import Foundation

public enum XMLFormatting {
    /// 允许的最大元素嵌套深度。
    ///
    /// 缩进渲染递归实现，每层都会对整棵子树调用一次 `xmlString`；而深层 `XMLNode`
    /// 树连释放都是递归的。实测约 160 层渲染即栈溢出，2000 层即使不渲染也会在
    /// 释放时崩溃。这里取与 JSON 侧同一量级的保守上限（JSON 为 32），
    /// 足以覆盖真实文档。
    public static let maximumNestingDepth = 64

    public enum FormattingError: Error, LocalizedError, Equatable {
        case invalidXML(FormatDiagnostic)

        public var errorDescription: String? {
            switch self {
            case .invalidXML(let diagnostic):
                return diagnostic.workspaceMessage
            }
        }

        public var diagnostic: FormatDiagnostic {
            switch self {
            case .invalidXML(let diagnostic):
                return diagnostic
            }
        }
    }

    public static func format(_ input: String, indentWidth: Int = 2, minify: Bool = false) throws -> String {
        try StructuredTextExecution.validateInput(input, format: "XML")
        try StructuredTextExecution.validateIndent(indentWidth, format: "XML")
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }

        let normalizedInput = normalizeStringEncodingDeclaration(in: trimmed)
        let originalStart = input.firstIndex(where: { !$0.isWhitespace }) ?? input.endIndex
        let leadingLines = input[..<originalStart].reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
        do {
            if let syntaxDiagnostic = try syntaxDiagnostic(
                for: normalizedInput, originalInput: input, leadingLines: leadingLines
            ) {
                throw FormattingError.invalidXML(syntaxDiagnostic)
            }

            try StructuredTextExecution.checkCancellation()
            // 在 XMLParser 已完成严格合法性与深度守卫的基础上，常规文档（不含内部 DTD
            // 实体子集与 xml:space 规则）走单遍 UTF-8 扁平流式格式化器，跳过 Foundation
            // XMLDocument 的整树 ObjC 对象构建与序列化。
            if let fastFormatted = try FastXMLFormatter.formatIfEligible(
                normalizedInput,
                indentWidth: minify ? 0 : max(0, indentWidth),
                minify: minify
            ) {
                return fastFormatted
            }

            let document = try XMLDocument(
                xmlString: normalizedInput,
                options: [
                    .nodePreserveCDATA,
                    .nodePreserveWhitespace,
                    .nodePreserveEmptyElements,
                    .nodePreserveQuotes,
                    .nodeLoadExternalEntitiesNever
                ]
            )
            try StructuredTextExecution.checkCancellation()
            guard let root = document.rootElement() else {
                throw FormattingError.invalidXML(
                    FormatDiagnostic(formatName: "XML", message: "XML 文档缺少根节点")
                )
            }

            // 缩进渲染直写单一共享 StructuredTextOutput，避免每层 boundedJoin 触发 O(n×depth) 复制。
            var output = StructuredTextOutput(format: "XML")
            for part in topLevelPreamble(in: normalizedInput) {
                if !output.text.isEmpty { try output.append("\n") }
                try output.append(part)
            }
            let topChildren = document.children ?? []
            if let rootIndex = topChildren.firstIndex(where: { $0.kind == .element }) {
                for child in topChildren[rootIndex...] {
                    try StructuredTextExecution.checkCancellation()
                    if child.kind == .element || child.kind == .comment || child.kind == .processingInstruction {
                        if !output.text.isEmpty { try output.append("\n") }
                    }
                    if child.kind == .element {
                        var elementOutput = StructuredTextOutput(format: "XML")
                        try render(
                            child,
                            level: 0,
                            indentWidth: minify ? 0 : max(0, indentWidth),
                            minify: minify,
                            into: &elementOutput
                        )
                        try output.append(try escapeSerializedAttributeWhitespace(elementOutput.text))
                    } else if child.kind == .comment || child.kind == .processingInstruction {
                        try output.append(child.xmlString(options: []))
                    }
                }
            } else {
                var elementOutput = StructuredTextOutput(format: "XML")
                try render(
                    root,
                    level: 0,
                    indentWidth: minify ? 0 : max(0, indentWidth),
                    minify: minify,
                    into: &elementOutput
                )
                try output.append(try escapeSerializedAttributeWhitespace(elementOutput.text))
            }
            return output.text
        } catch is CancellationError {
            throw CancellationError()
        } catch let resourceError as StructuredTextResourceError {
            throw resourceError
        } catch let formattingError as FormattingError {
            throw formattingError
        } catch {
            throw FormattingError.invalidXML(
                FormatDiagnostic(
                    formatName: "XML",
                    message: xmlMessage(from: error),
                    suggestion: xmlSuggestion(from: error)
                )
            )
        }
    }

    public static func minify(_ input: String) throws -> String {
        try format(input, indentWidth: 0, minify: true)
    }

    /// Foundation emits decoded attribute TAB/LF/CR literally, which XML parsers
    /// normalize to spaces. Escape those values once after rendering the root;
    /// text, CDATA, comments, processing instructions and the preamble stay intact.
    private static func escapeSerializedAttributeWhitespace(_ xml: String) throws -> String {
        let bytes = xml.utf8
        var index = bytes.startIndex
        var segmentStart = index
        var inTag = false
        var quote: UInt8?
        var output = StructuredTextOutput(format: "XML")
        var scanned = 0
        while index < bytes.endIndex {
            try StructuredTextExecution.checkpoint(scanned)
            scanned += 1
            let byte = bytes[index]
            let next = bytes.index(after: index)
            if let activeQuote = quote {
                if byte == activeQuote {
                    quote = nil
                } else if byte == 9 || byte == 10 || byte == 13 {
                    try output.append(String(decoding: bytes[segmentStart..<index], as: UTF8.self))
                    try output.append("&#\(byte);")
                    segmentStart = next
                }
            } else if inTag {
                if byte == 34 || byte == 39 { quote = byte }
                if byte == 62 { inTag = false }
            } else if byte == 60 {
                let suffix = xml[index...]
                let terminator: String?
                if suffix.hasPrefix("<!--") { terminator = "-->" }
                else if suffix.hasPrefix("<![CDATA[") { terminator = "]]>" }
                else if suffix.hasPrefix("<?") { terminator = "?>" }
                else { terminator = nil }
                if let terminator,
                   let end = xml.range(of: terminator, range: index..<xml.endIndex)?.upperBound {
                    index = end
                    continue
                }
                inTag = true
            }
            index = next
        }
        guard segmentStart != bytes.startIndex else { return xml }
        try output.append(String(decoding: bytes[segmentStart...], as: UTF8.self))
        return output.text
    }

    private static func syntaxDiagnostic(
        for input: String, originalInput: String, leadingLines: Int
    ) throws -> FormatDiagnostic? {
        try StructuredTextExecution.checkCancellation()
        guard let data = input.data(using: .utf8) else {
            return FormatDiagnostic(
                formatName: "XML",
                message: "无法读取 XML 文本",
                suggestion: "确认输入是 UTF-8 兼容文本。"
            )
        }

        let delegate = XMLSyntaxErrorDelegate(depthLimit: maximumNestingDepth)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate

        let parsed = parser.parse()
        if let interruption = delegate.interruption { throw interruption }
        try StructuredTextExecution.checkCancellation()
        guard !parsed else { return nil }

        // 深度超限时解析是被主动 abort 的，随后的解析错误只是副产品，必须先报深度。
        if delegate.exceededDepthLimit {
            return FormatDiagnostic(
                formatName: "XML",
                message: "XML 嵌套层级过深，超过最大安全深度 \(maximumNestingDepth) 层",
                suggestion: "减少标签嵌套层数后重试。"
            )
        }

        // 未闭合的 CDATA 只能让 libxml 报出笼统的「文档没有正确闭合」(code 5)。
        // 解析失败后检查最后一个 CDATA 是否有配对的 ]]>：把这类输入归因到
        // CDATA 起始处。合法文档中每个 CDATA 都必有闭合标记，该检查只在
        // 失败路径执行，不影响成功解析的成本。
        if let lastCDATAStart = originalInput.range(of: "<![CDATA[", options: .backwards),
           originalInput.range(of: "]]>", range: lastCDATAStart.upperBound..<originalInput.endIndex) == nil {
            return FormatDiagnostic(
                formatName: "XML",
                message: "CDATA 区域没有闭合",
                input: originalInput,
                index: lastCDATAStart.lowerBound,
                suggestion: "补上 CDATA 结尾的 ]]>。"
            )
        }

        let line = max(1, parser.lineNumber) + leadingLines
        let sourceError = delegate.error ?? parser.parserError
        let message = xmlMessage(from: sourceError)

        return FormatDiagnostic(
            formatName: "XML",
            message: message,
            line: line,
            // Foundation's column unit and the rewritten encoding declaration
            // do not provide a reliable original character range. Mark the line.
            excerpt: FormatDiagnostic.lineExcerpt(in: originalInput, line: line, column: 1),
            suggestion: xmlSuggestion(from: sourceError)
        )
    }

    /// 把 libxml 的解析错误码翻译成用户能据以定位的文案。
    /// 码值取自 `XMLParserDelegate` 上报的 NSError（`parser.parserError` 只给出
    /// 笼统的 5/111，必须优先取 delegate 的细粒度错误）。下表经语料实测确认：
    /// 4=文档为空、5=文档结束异常、26=未定义实体、38=属性值未闭合、
    /// 39=属性值缺引号、42=属性名重复、45=注释未闭合、47=处理指令未闭合、
    /// 68=名称非法（该码同时覆盖未转义的 & 与非法标签名，故文案必须同时说明两者）、
    /// 76=标签不匹配。码 1 实测出现于未闭合的 `<!` 声明，但它同时是
    /// NSXMLParser 的通用内部错误码，映射会过拟合，保持兜底。
    private static func xmlMessage(from error: Error?) -> String {
        guard let error else { return "XML 语法错误" }

        let nsError = error as NSError
        guard nsError.domain == "NSXMLParserErrorDomain" else {
            return "XML 语法错误"
        }

        switch nsError.code {
        case 4:
            return "输入中没有 XML 内容"
        case 5:
            return "XML 文档没有正确闭合，或存在多个根节点"
        case 26, 111:
            return "引用了未定义的实体，或 & 没有正确转义"
        case 38:
            return "属性值没有闭合"
        case 39:
            return "属性值必须使用引号"
        case 42:
            return "同一个标签上有重复属性名"
        case 45:
            return "注释没有闭合"
        case 47:
            return "处理指令没有闭合"
        case 68:
            return "文本中的 & 没有正确转义，或标签名与属性名无效"
        case 76:
            return "开始标签和结束标签不匹配"
        default:
            return "XML 语法错误"
        }
    }

    /// 与 `xmlMessage` 同源的修复建议：按错误码给出针对性引导，而不是
    /// 让所有错误共享一条「检查一切」的万金油。码值语义见 `xmlMessage` 注释。
    private static func xmlSuggestion(from error: Error?) -> String {
        guard let error else {
            return "检查标签是否成对闭合、属性值是否使用引号。"
        }

        let nsError = error as NSError
        guard nsError.domain == "NSXMLParserErrorDomain" else {
            return "检查标签是否成对闭合、属性值是否使用引号。"
        }

        switch nsError.code {
        case 4:
            return "XML 输入需要至少包含一个标签。"
        case 5:
            return "补全未闭合的标签，或删除第一个根节点之后的多余内容。"
        case 26, 111:
            return "把 & 写成 &amp;，或使用 &lt;、&gt;、&quot;、&apos; 等预定义实体。"
        case 38:
            return "为属性值补上成对的引号。"
        case 39:
            return "把属性值放在双引号或单引号中。"
        case 42:
            return "删除标签上重复的属性，一个属性名只保留一份。"
        case 45:
            return "补上注释结尾的 -->，或删除未完成的注释。"
        case 47:
            return "补上处理指令结尾的 ?>。"
        case 68:
            return "把 & 转义为 &amp;，并修正标签名与属性名的写法。"
        case 76:
            return "修正开始标签与结束标签，使标签名成对一致。"
        default:
            return "检查标签是否成对闭合、是否只有一个根节点、属性名是否重复，以及属性值是否使用引号。"
        }
    }

    /// The public API receives an already-decoded Swift `String`. A legacy
    /// byte-encoding declaration must therefore not ask Foundation to decode
    /// the String's UTF-8 representation a second time.
    private static func normalizeStringEncodingDeclaration(in input: String) -> String {
        guard input.hasPrefix("<?xml"),
              let declarationEnd = input.range(of: "?>")?.upperBound else {
            return input
        }

        let declarationRange = input.startIndex..<declarationEnd
        let declaration = String(input[declarationRange])
        guard let valueRange = encodingValueRange(in: declaration) else {
            return input
        }

        let encoding = declaration[valueRange].lowercased()
        guard encoding != "utf-8", encoding != "utf8" else {
            return input
        }

        var normalizedDeclaration = declaration
        normalizedDeclaration.replaceSubrange(valueRange, with: "UTF-8")
        var normalized = input
        normalized.replaceSubrange(declarationRange, with: normalizedDeclaration)
        return normalized
    }

    private static func encodingValueRange(in declaration: String) -> Range<String.Index>? {
        var searchStart = declaration.startIndex

        while searchStart < declaration.endIndex,
              let nameRange = declaration.range(
                of: "encoding",
                options: .caseInsensitive,
                range: searchStart..<declaration.endIndex
              ) {
            let beforeIsNameCharacter = nameRange.lowerBound > declaration.startIndex
                && isXMLNameCharacter(declaration[declaration.index(before: nameRange.lowerBound)])
            let afterIsNameCharacter = nameRange.upperBound < declaration.endIndex
                && isXMLNameCharacter(declaration[nameRange.upperBound])
            if beforeIsNameCharacter || afterIsNameCharacter {
                searchStart = nameRange.upperBound
                continue
            }

            var index = nameRange.upperBound
            while index < declaration.endIndex, declaration[index].isWhitespace {
                index = declaration.index(after: index)
            }
            guard index < declaration.endIndex, declaration[index] == "=" else {
                searchStart = nameRange.upperBound
                continue
            }
            index = declaration.index(after: index)
            while index < declaration.endIndex, declaration[index].isWhitespace {
                index = declaration.index(after: index)
            }
            guard index < declaration.endIndex,
                  declaration[index] == "\"" || declaration[index] == "'" else {
                return nil
            }

            let quote = declaration[index]
            let valueStart = declaration.index(after: index)
            guard let valueEnd = declaration[valueStart...].firstIndex(of: quote) else {
                return nil
            }
            return valueStart..<valueEnd
        }

        return nil
    }

    private static func isXMLNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-" || character == ":"
    }

    private static func doctypeDeclaration(in input: String) -> String? {
        var index = input.startIndex

        while index < input.endIndex {
            if input[index...].hasPrefix("<!--") {
                if let endRange = input.range(of: "-->", range: index..<input.endIndex) {
                    index = endRange.upperBound
                    continue
                } else {
                    return nil
                }
            }

            if input[index...].hasPrefix("<?") {
                if let endRange = input.range(of: "?>", range: index..<input.endIndex) {
                    index = endRange.upperBound
                    continue
                } else {
                    return nil
                }
            }

            if input[index...].range(of: "<!DOCTYPE", options: [.caseInsensitive, .anchored]) != nil {
                let start = index
                var inBracket = false
                var inSingleQuote = false
                var inDoubleQuote = false
                var inComment = false
                var curr = index

                while curr < input.endIndex {
                    if inComment {
                        if input[curr...].hasPrefix("-->") {
                            inComment = false
                            curr = input.index(curr, offsetBy: 2)
                        }
                    } else if inSingleQuote {
                        if input[curr] == "'" {
                            inSingleQuote = false
                        }
                    } else if inDoubleQuote {
                        if input[curr] == "\"" {
                            inDoubleQuote = false
                        }
                    } else {
                        if input[curr...].hasPrefix("<!--") {
                            inComment = true
                            curr = input.index(curr, offsetBy: 3)
                        } else if input[curr] == "\"" {
                            inDoubleQuote = true
                        } else if input[curr] == "'" {
                            inSingleQuote = true
                        } else if input[curr] == "[" {
                            inBracket = true
                        } else if input[curr] == "]" {
                            inBracket = false
                        } else if input[curr] == ">" && !inBracket {
                            return String(input[start...curr])
                        }
                    }
                    curr = input.index(after: curr)
                }
                return nil
            }

            if input[index] == "<" && !input[index...].hasPrefix("<!") && !input[index...].hasPrefix("<?") {
                break
            }

            index = input.index(after: index)
        }

        return nil
    }

    private static func topLevelPreamble(in input: String) -> [String] {
        var parts: [String] = []
        var index = input.startIndex

        while index < input.endIndex {
            while index < input.endIndex, input[index].isWhitespace {
                index = input.index(after: index)
            }
            guard index < input.endIndex else { break }

            if input[index...].hasPrefix("<!--") {
                guard let end = input.range(of: "-->", range: index..<input.endIndex) else { break }
                parts.append(String(input[index..<end.upperBound]))
                index = end.upperBound
                continue
            }

            if input[index...].hasPrefix("<?") {
                guard let end = input.range(of: "?>", range: index..<input.endIndex) else { break }
                parts.append(String(input[index..<end.upperBound]))
                index = end.upperBound
                continue
            }

            if input[index...].range(of: "<!DOCTYPE", options: [.caseInsensitive, .anchored]) != nil,
               let doctype = doctypeDeclaration(in: String(input[index...])) {
                parts.append(doctype)
                index = input.index(index, offsetBy: doctype.count)
                continue
            }

            break
        }

        return parts
    }



    private enum XMLSpaceMode {
        case `default`
        case preserve
    }

    private struct LayoutPrefix {
        let raw: String

        static func spaces(_ count: Int) -> LayoutPrefix {
            LayoutPrefix(raw: String(repeating: " ", count: max(0, count)))
        }

        func appendingSpaces(_ count: Int) -> LayoutPrefix {
            LayoutPrefix(raw: raw + String(repeating: " ", count: max(0, count)))
        }
    }

    private static func render(
        _ node: XMLNode,
        level: Int,
        indentWidth: Int,
        minify: Bool,
        inheritedSpace: XMLSpaceMode = .default,
        includeLeadingIndent: Bool = true,
        layoutPrefixOverride: LayoutPrefix? = nil,
        into output: inout StructuredTextOutput
    ) throws {
        try StructuredTextExecution.checkCancellation()
        let fallbackLayoutPrefix = layoutPrefixOverride ?? .spaces(level * indentWidth)
        let preserveLeadingWhitespace = inheritedSpace == .preserve && !includeLeadingIndent
        // preserve 子树的首个子节点：Foundation 对这类节点的 xmlString 会带上
        // 前导空白；一次序列化同时供行前缀与开标签前缀使用。
        let preservedLeadingRaw = preserveLeadingWhitespace
            ? rawLeadingTextBeforeFirstTag(of: node)
            : ""
        let layoutPrefix = preserveLeadingWhitespace
            ? preservedLinePrefix(after: preservedLeadingRaw) ?? fallbackLayoutPrefix
            : fallbackLayoutPrefix
        let layoutIndent = layoutPrefix.raw
        let indent = includeLeadingIndent ? layoutIndent : ""
        guard node.kind == .element else {
            if !indent.isEmpty { try output.append(indent) }
            try output.append(node.xmlString(options: []))
            return
        }

        let element = node as? XMLElement
        let effectiveSpace = xmlSpaceMode(for: element, inherited: inheritedSpace)
        let children = node.children ?? []
        guard !children.isEmpty else {
            if !indent.isEmpty { try output.append(indent) }
            try output.append(elementXMLString(node, preservingLeadingWhitespace: preserveLeadingWhitespace))
            return
        }

        if effectiveSpace == .preserve {
            guard let name = node.name,
                  let opening = openingTag(of: node, leadingText: preservedLeadingRaw) else {
                if !indent.isEmpty { try output.append(indent) }
                try output.append(node.xmlString(options: []))
                return
            }

            if !indent.isEmpty { try output.append(indent) }
            try output.append(opening)
            var currentLayoutPrefix = layoutPrefix
            for child in children {
                let beforeCount = output.text.utf8.count
                try render(
                    child,
                    level: level + 1,
                    indentWidth: indentWidth,
                    minify: minify,
                    inheritedSpace: .preserve,
                    includeLeadingIndent: false,
                    layoutPrefixOverride: currentLayoutPrefix,
                    into: &output
                )
                let startIndex = output.text.utf8.index(output.text.utf8.startIndex, offsetBy: beforeCount)
                currentLayoutPrefix = preservedLinePrefix(after: output.text[startIndex...]) ?? currentLayoutPrefix
            }
            let trailingContent = preservedTrailingContent(
                of: node,
                opening: opening,
                children: children,
                name: name
            )
            if !trailingContent.isEmpty { try output.append(trailingContent) }
            try output.append("</\(name)>")
            return
        }

        let significantChildren = children.filter { child in
            guard child.kind == .text else { return true }
            return (child.stringValue ?? "").hasNonWhitespaceContent
        }
        let hasStructuredChild = significantChildren.contains { isStructuredContent($0.kind) }
        let hasSignificantText = significantChildren.contains { isTextContent($0.kind) }

        // Pretty-printing mixed content inserts new text-node whitespace. Keep
        // that subtree compact so visible text remains byte-for-byte meaningful.
        if hasStructuredChild && hasSignificantText {
            if !indent.isEmpty { try output.append(indent) }
            try output.append(elementXMLString(node, preservingLeadingWhitespace: preserveLeadingWhitespace))
            return
        }

        if !hasStructuredChild {
            if !indent.isEmpty { try output.append(indent) }
            try output.append(elementXMLString(node, preservingLeadingWhitespace: preserveLeadingWhitespace))
            return
        }

        guard let opening = openingTag(of: node, leadingText: preservedLeadingRaw),
              let name = node.name else {
            if !indent.isEmpty { try output.append(indent) }
            try output.append(elementXMLString(node, preservingLeadingWhitespace: preserveLeadingWhitespace))
            return
        }

        if !indent.isEmpty { try output.append(indent) }
        try output.append(opening)
        if !minify { try output.append("\n") }

        let childPrefix = layoutPrefixOverride == nil
            ? nil
            : layoutPrefix.appendingSpaces(indentWidth)
        for (idx, child) in significantChildren.enumerated() {
            if !minify, idx > 0 { try output.append("\n") }
            try render(
                child,
                level: level + 1,
                indentWidth: indentWidth,
                minify: minify,
                inheritedSpace: .default,
                includeLeadingIndent: !minify,
                layoutPrefixOverride: childPrefix,
                into: &output
            )
        }

        if minify {
            try output.append("</\(name)>")
        } else {
            try output.append("\n")
            if !layoutIndent.isEmpty { try output.append(layoutIndent) }
            try output.append("</\(name)>")
        }
    }

    private static func rawLeadingTextBeforeFirstTag(of node: XMLNode) -> String {
        let raw = node.xmlString(options: [])
        guard let elementStart = raw.firstIndex(of: "<") else { return "" }
        return String(raw[..<elementStart])
    }

    private static func preservedLinePrefix<S: StringProtocol>(after text: S) -> LayoutPrefix? {
        guard let lineBreak = text.lastIndex(where: { $0 == "\n" || $0 == "\r" }) else {
            return nil
        }

        let trailingText = text[text.index(after: lineBreak)...]
        guard trailingText.allSatisfy({ $0 == " " || $0 == "\t" }) else {
            return nil
        }
        return LayoutPrefix(raw: String(trailingText))
    }

    private static func xmlSpaceMode(for element: XMLElement?, inherited: XMLSpaceMode) -> XMLSpaceMode {
        guard let value = element?.attribute(forName: "xml:space")?.stringValue else {
            return inherited
        }

        switch value {
        case "preserve":
            return .preserve
        case "default":
            return .default
        default:
            return inherited
        }
    }

    /// 直接由节点名、namespace 声明表与属性表拼开标签，消除每层整棵子树 `xmlString`
    /// 序列化导致的 O(n×depth) 退化；顺序对齐 Foundation（namespaces 在 attributes 之前）。
    private static func openingTag(of node: XMLNode, leadingText: String) -> String? {
        guard let element = node as? XMLElement,
              let name = node.name else {
            return nil
        }
        var tag = "\(leadingText)<\(name)"
        for ns in element.namespaces ?? [] {
            tag += " "
            tag += ns.xmlString(options: [])
        }
        for attribute in element.attributes ?? [] {
            tag += " "
            tag += attribute.xmlString(options: [])
        }
        tag += ">"
        return tag
    }

    private static func elementXMLString(_ node: XMLNode, preservingLeadingWhitespace: Bool) -> String {
        let raw = node.xmlString(options: [])
        guard !preservingLeadingWhitespace, let elementStart = raw.firstIndex(of: "<") else {
            return raw
        }
        return String(raw[elementStart...])
    }

    private static func preservedTrailingContent(
        of node: XMLNode,
        opening: String,
        children: [XMLNode],
        name: String
    ) -> String {
        let raw = elementXMLString(node, preservingLeadingWhitespace: opening.first?.isWhitespace == true)
        let closing = "</\(name)>"
        guard raw.hasPrefix(opening), raw.hasSuffix(closing) else {
            return ""
        }

        let contentStart = raw.index(raw.startIndex, offsetBy: opening.count)
        let contentEnd = raw.index(raw.endIndex, offsetBy: -closing.count)
        let content = raw[contentStart..<contentEnd]
        let rawChildren = children.map { $0.xmlString(options: []) }.joined()
        guard content.hasPrefix(rawChildren) else {
            return ""
        }
        return String(content.dropFirst(rawChildren.count))
    }

    private static func isStructuredContent(_ kind: XMLNode.Kind) -> Bool {
        switch kind {
        case .element, .comment, .processingInstruction:
            return true
        default:
            return false
        }
    }

    private static func isTextContent(_ kind: XMLNode.Kind) -> Bool {
        switch kind {
        case .text:
            return true
        default:
            return false
        }
    }
}

/// 解析期同时统计元素嵌套深度：超过上限就主动 abort。
///
/// 守卫之所以放在解析阶段而不是渲染前，是因为深层文档一旦被构造成 `XMLNode` 树，
/// 连释放都是递归的——实测 2000 层文档即使不渲染，`dealloc` 也会栈溢出崩溃。
/// 用 SAX 回调计数（由 C 层解析器驱动，本身不递归）可以从根上避免构造深树。
private final class XMLSyntaxErrorDelegate: NSObject, XMLParserDelegate {
    var error: Error?
    private(set) var interruption: Error?
    private var expandedTextBytes = 0
    private(set) var exceededDepthLimit = false

    private let depthLimit: Int
    private var currentDepth = 0

    init(depthLimit: Int) {
        self.depthLimit = depthLimit
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard continueParsing(parser) else { return }
        currentDepth += 1
        guard currentDepth > depthLimit else { return }
        exceededDepthLimit = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard continueParsing(parser) else { return }
        currentDepth -= 1
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard continueParsing(parser) else { return }
        expandedTextBytes += string.utf8.count
        if expandedTextBytes > StructuredTextExecution.outputByteLimit {
            interruption = StructuredTextResourceError(format: "XML", reason: "实体展开或正文超过处理容量上限")
            parser.abortParsing()
        }
    }

    private func continueParsing(_ parser: XMLParser) -> Bool {
        do {
            try StructuredTextExecution.checkCancellation()
            return true
        } catch {
            interruption = error
            parser.abortParsing()
            return false
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        error = parseError
    }
}
