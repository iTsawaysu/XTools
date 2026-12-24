import Foundation
import Yams

public enum YAMLPrettifier {
    public enum ValidationError: Error, LocalizedError, Equatable, Sendable {
        case invalidSyntax(FormatDiagnostic)
        case unsupportedCommentPreservingSort(FormatDiagnostic)
        case unsupportedAnchorPreservingSort(FormatDiagnostic)

        public var errorDescription: String? {
            switch self {
            case .invalidSyntax(let diagnostic):
                return diagnostic.workspaceMessage
            case .unsupportedCommentPreservingSort(let diagnostic):
                return diagnostic.workspaceMessage
            case .unsupportedAnchorPreservingSort(let diagnostic):
                return diagnostic.workspaceMessage
            }
        }

        public var diagnostic: FormatDiagnostic {
            switch self {
            case .invalidSyntax(let diagnostic):
                return diagnostic
            case .unsupportedCommentPreservingSort(let diagnostic):
                return diagnostic
            case .unsupportedAnchorPreservingSort(let diagnostic):
                return diagnostic
            }
        }
    }

    /// 供其他 YAML 消费方（如 Docker Compose 转换）复用的 Yams 错误翻译：
    /// 把底层 problem/mark 转成带行列与建议的 `FormatDiagnostic`。
    /// 非 Yams 错误返回 nil，由调用方决定兜底文案。
    static func parsingDiagnostic(from error: Error, input: String) -> FormatDiagnostic? {
        guard let yamlError = error as? YamlError else { return nil }
        return diagnostic(from: yamlError, input: input)
    }

    public static func validate(_ input: String) throws {
        _ = try validatedPreflight(input, indent: 2)
    }

    private static func validatedPreflight(_ input: String, indent: Int) throws -> YAMLProcessingPreflight.Summary {
        let preflight = try YAMLProcessingPreflight.inspect(input, indent: indent)
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return preflight
        }

        do {
            // Compose validates the same single-document grammar and duplicate
            // keys without recursively constructing Any values from aliases.
            _ = try Yams.compose(yaml: input)
            try StructuredTextExecution.checkCancellation()
            return preflight
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as StructuredTextResourceError {
            throw error
        } catch let yamlError as YamlError {
            throw ValidationError.invalidSyntax(diagnostic(from: yamlError, input: input))
        } catch {
            throw ValidationError.invalidSyntax(
                FormatDiagnostic(
                    formatName: "YAML",
                    message: "YAML 语法错误",
                    suggestion: genericYAMLSuggestion
                )
            )
        }
    }

    public struct Options: Equatable, Sendable {
        public var indent: Int
        public var sortKeys: Bool

        public init(indent: Int = 2, sortKeys: Bool = false) {
            self.indent = indent
            self.sortKeys = sortKeys
        }
    }

    public static func formatValidated(_ input: String) throws -> String {
        try validate(input)
        return try formatPreservingComments(input, indentWidth: nil)
    }

    public static func formatValidated(_ input: String, options: Options) throws -> String {
        let preflight = try YAMLProcessingPreflight.inspect(input, indent: options.indent)
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }

        // 单次解析：Parser.nextRoot 与 compose 共用同一 loadDocument，节点树
        // 逐值相同。解析先于排序/注释/锚点检查（保持 invalidSyntax 的错误
        // 优先级），收集到的节点直接供序列化路径复用，省去原先的二次解析。
        let nodes: [Node]
        do {
            let parser = try Yams.Parser(yaml: input)
            var collected: [Node] = []
            while let node = try parser.nextRoot() {
                try StructuredTextExecution.checkCancellation()
                collected.append(node)
            }
            try StructuredTextExecution.checkCancellation()
            // compose（singleRoot）语义：流里还有第二个文档即报错；nextRoot
            // 会全部收集，这里补上等价判定，诊断与 compose 路径逐字一致。
            if collected.count > 1 {
                throw ValidationError.invalidSyntax(
                    FormatDiagnostic(
                        formatName: "YAML",
                        message: "只允许包含一个 YAML 文档",
                        suggestion: "删除多余的 --- 分隔符，只保留一个文档。"
                    )
                )
            }
            nodes = collected
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as StructuredTextResourceError {
            throw error
        } catch let error as ValidationError {
            throw error
        } catch let yamlError as YamlError {
            throw ValidationError.invalidSyntax(diagnostic(from: yamlError, input: input))
        } catch {
            throw ValidationError.invalidSyntax(
                FormatDiagnostic(
                    formatName: "YAML",
                    message: "YAML 语法错误",
                    suggestion: genericYAMLSuggestion
                )
            )
        }

        return try format(input, options: options, preflight: preflight, preparsedNodes: nodes)
    }

    public static func format(_ input: String, options: Options) throws -> String {
        let preflight = try YAMLProcessingPreflight.inspect(input, indent: options.indent)
        return try format(input, options: options, preflight: preflight)
    }

    private static func format(_ input: String, options: Options, preflight: YAMLProcessingPreflight.Summary, preparsedNodes: [Node]? = nil) throws -> String {
        try StructuredTextExecution.validateIndent(options.indent, format: "YAML")
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }

        // The already completed libyaml event preflight knows actual anchors;
        // only comments need the source-preserving scan.
        let hasAnchorOrAlias = preflight.hasAnchors || preflight.hasAliases
        let hasStructuralComment = try containsStructuralComment(in: input)

        if options.sortKeys, hasStructuralComment {
            throw ValidationError.unsupportedCommentPreservingSort(
                FormatDiagnostic(
                    formatName: "YAML",
                    message: "当前无法在保留注释的同时对键排序",
                    suggestion: "关闭键排序后重试。"
                )
            )
        }

        if options.sortKeys, hasAnchorOrAlias {
            throw ValidationError.unsupportedAnchorPreservingSort(
                FormatDiagnostic(
                    formatName: "YAML",
                    message: "当前无法在保留锚点与别名的同时对键排序",
                    suggestion: "关闭键排序后重试。"
                )
            )
        }

        if !options.sortKeys, hasAnchorOrAlias {
            // 序列化器在 compose→dump 之间会解析锚点、把别名展开成字面值：
            // `a: &x 1` + `b: *x` 会变成 `a: 1` + `b: 1`，之后锚点改动时别名
            // 不再跟随，输出与输入语义不同。带锚点/别名的输入改走逐行路径，
            // 原样保留这些记号（与带注释输入同一处理方式）。
            return try formatPreservingComments(input, indentWidth: options.indent)
        }

        if !options.sortKeys, hasStructuralComment {
            // 序列化器不保留注释，带注释的输入只能走逐行路径；但逐行路径同样要兑现
            // indent 选项，否则用户改了缩进宽度却看不到任何变化。
            return try formatPreservingComments(input, indentWidth: options.indent)
        }

        guard preflight.outputUpperBound <= StructuredTextExecution.outputByteLimit else {
            throw StructuredTextResourceError(format: "YAML", reason: "预计序列化结果超过处理容量上限")
        }
        // 序列化路径复用 formatValidated 阶段收集的节点，避免同一输入解析
        // 两次；独立 format 入口（接受多文档）仍在此处自行解析。
        let nodes: [Node]
        if let preparsedNodes {
            nodes = preparsedNodes
        } else {
            let parser = try Yams.Parser(yaml: input)
            var collected: [Node] = []
            while let node = try parser.nextRoot() {
                try StructuredTextExecution.checkCancellation()
                collected.append(node)
            }
            nodes = collected
        }
        try StructuredTextExecution.checkCancellation()
        var dumped = try serialize(nodes: nodes, indent: max(0, options.indent), sortKeys: options.sortKeys)
        try StructuredTextExecution.checkCancellation()
        while dumped.hasSuffix("\n") {
            dumped.removeLast()
        }
        var output = StructuredTextOutput(format: "YAML")
        try output.append(dumped)
        return output.text
    }

    public static func format(_ input: String) -> String {
        (try? formatPreservingComments(input, indentWidth: nil)) ?? input
    }

    /// 逐行格式化（保留注释）。`indentWidth` 为 nil 时保持原有缩进不变。
    private static func formatPreservingComments(_ input: String, indentWidth: Int?) throws -> String {
        try StructuredTextExecution.validateInput(input, format: "YAML")
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }

        let lines = input.split(separator: "\n", omittingEmptySubsequences: false)
        var formattedLines: [String] = []
        formattedLines.reserveCapacity(lines.count)
        var previousWasBlank = false
        var activeBlockScalar: BlockScalarState?

        for (lineOffset, rawSlice) in lines.enumerated() {
            try StructuredTextExecution.checkpoint(lineOffset)
            let line = String(rawSlice)
            if var blockScalar = activeBlockScalar {
                if blockScalar.contains(line) {
                    formattedLines.append(line)
                    previousWasBlank = false
                    activeBlockScalar = blockScalar
                    continue
                }

                activeBlockScalar = nil
            }

            let formattedLine = try formatLine(expandingIndentationTabs(in: line))
            appendOutsideBlockLine(formattedLine, to: &formattedLines, previousWasBlank: &previousWasBlank)

            if let header = try blockScalarHeader(in: formattedLine) {
                activeBlockScalar = BlockScalarState(header: header)
            }
        }

        if activeBlockScalar == nil {
            while formattedLines.last == "" {
                formattedLines.removeLast()
            }
        }

        guard let indentWidth else {
            return try joinedWithinBudget(formattedLines)
        }
        return try joinedWithinBudget(reindented(formattedLines, indentWidth: indentWidth))
    }

    private static func joinedWithinBudget(_ lines: [String]) throws -> String {
        var output = StructuredTextOutput(format: "YAML")
        for (index, line) in lines.enumerated() {
            if index > 0 { try output.append("\n") }
            try output.append(line)
        }
        return output.text
    }

    private static let cachedIndentSpaces: [String] = (0...128).map { String(repeating: " ", count: $0) }

    private static func indentSpaces(_ count: Int) -> String {
        if count <= 0 { return "" }
        if count < cachedIndentSpaces.count { return cachedIndentSpaces[count] }
        return String(repeating: " ", count: count)
    }

    /// 只展开行首缩进里的制表符，保留标量内容中的字面 tab。
    /// 此前是整行替换，`key: "a<TAB>b"` 会被悄悄改成 `key: "a  b"`（数据损坏）。
    private static func expandingIndentationTabs(in line: String) throws -> String {
        let utf8 = line.utf8
        var idx = utf8.startIndex
        var hasTab = false
        var spaceCount = 0
        while idx < utf8.endIndex {
            let b = utf8[idx]
            if b == 0x20 {
                spaceCount += 1
                idx = utf8.index(after: idx)
            } else if b == 0x09 {
                hasTab = true
                spaceCount += 2
                idx = utf8.index(after: idx)
            } else {
                break
            }
        }
        guard hasTab else { return line }
        return indentSpaces(spaceCount) + line[idx...]
    }

    /// 逐行路径不解析结构，但要兑现 indent 选项：把输入里最小的正缩进视为一级，
    /// 按层级折算成请求的宽度。块标量内容行与空行不参与。
    ///
    /// 仅在缩进一致（所有正缩进都是该单位的整数倍）时重排——否则可能把不同层级
    /// 压平，宁可不改，保持与旧行为一致。
    private static func reindented(_ lines: [String], indentWidth: Int) throws -> [String] {
        try StructuredTextExecution.validateIndent(indentWidth, format: "YAML")
        guard indentWidth > 0 else { return lines }

        guard let indents = try structuralIndents(in: lines),
              let unit = indents.min(), unit > 0, unit != indentWidth,
              indents.allSatisfy({ $0 % unit == 0 }) else { return lines }

        var result: [String] = []
        result.reserveCapacity(lines.count)
        var budget = StructuredTextOutput(format: "YAML")
        var activeBlockScalar: BlockScalarState?
        var blockIndentDelta = 0

        for (lineOffset, line) in lines.enumerated() {
            try StructuredTextExecution.checkpoint(lineOffset)
            if var blockScalar = activeBlockScalar {
                if blockScalar.contains(line) {
                    activeBlockScalar = blockScalar
                    let leading = leadingSpaceCount(in: line)
                    // Move the whole scalar with its header. Relative whitespace,
                    // explicit indentation indicators and chomping stay intact.
                    let padding = max(0, leading + blockIndentDelta)
                    try budget.reserve(padding + line.utf8.count - leading + 1)
                    let contentStart = line.utf8.index(line.utf8.startIndex, offsetBy: leading)
                    result.append(indentSpaces(padding) + line[contentStart...])
                    continue
                }
                activeBlockScalar = nil
                // The first sibling after a scalar still needs normal indentation.
            }

            let leading = leadingSpaceCount(in: line)
            let padding = line.isEmpty ? 0 : (leading / unit) * indentWidth
            try budget.reserve(padding + line.utf8.count - leading + 1)
            let contentStart = line.utf8.index(line.utf8.startIndex, offsetBy: leading)
            result.append(indentSpaces(padding) + line[contentStart...])
            if let header = try blockScalarHeader(in: line) {
                activeBlockScalar = BlockScalarState(header: header)
                blockIndentDelta = padding - leading
            }
        }
        return result
    }

    private static func structuralIndents(in lines: [String]) throws -> Set<Int>? {
        var indents: Set<Int> = []
        var blockScalar: BlockScalarState?
        for (lineOffset, line) in lines.enumerated() {
            try StructuredTextExecution.checkpoint(lineOffset)
            if var active = blockScalar {
                if active.contains(line) {
                    blockScalar = active
                    continue
                }
                blockScalar = nil
            }
            let leading = leadingSpaceCount(in: line)
            let contentStart = line.utf8.index(line.utf8.startIndex, offsetBy: leading)
            let content = line[contentStart...]
            if content.hasPrefix("- "),
               try firstMappingDelimiterIndex(in: content.dropFirst(2)) != nil {
                // An inline sequence mapping starts two columns after its dash.
                // Scaling only leading spaces moves its siblings to a different
                // mapping (or into a block scalar). Retain this document's indent
                // until a structure-aware comment-preserving emitter is available.
                return nil
            }
            if leading > 0, !content.isEmpty { indents.insert(leading) }
            if let header = try blockScalarHeader(in: line) {
                blockScalar = BlockScalarState(header: header)
            }
        }
        return indents
    }

    @inline(__always)
    private static func leadingSpaceCount(in line: String) -> Int {
        var count = 0
        for b in line.utf8 {
            if b == 0x20 { count += 1 } else { break }
        }
        return count
    }

    private static func formatLine(_ line: String) throws -> String {
        let utf8 = line.utf8
        // 从尾部去除 ASCII 空格（原实现 trimTrailingWhitespace 仅去除 ' '）
        var end = utf8.endIndex
        var scanSteps = 0
        while end > utf8.startIndex {
            try StructuredTextExecution.checkpoint(scanSteps)
            scanSteps += 1
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x20 {
                end = prev
            } else {
                break
            }
        }
        guard end > utf8.startIndex else { return "" }
        let trimmedRight = line[..<end]
        // 检查剩余是否全是空白（支持 ASCII 与非 ASCII 空白）
        var onlyWS = true
        for b in trimmedRight.utf8 {
            if b == 0x20 || b == 0x09 { continue }
            if b < 0x80 { onlyWS = false; break }
            onlyWS = trimmedRight.trimmingCharacters(in: .whitespaces).isEmpty
            break
        }
        guard !onlyWS else { return "" }

        var bodyStart = utf8.startIndex
        while bodyStart < end && utf8[bodyStart] == 0x20 {
            bodyStart = utf8.index(after: bodyStart)
        }
        let body = line[bodyStart..<end]
        if let normalized = try normalizeFirstMappingDelimiterIfChanged(in: body) {
            return String(line[..<bodyStart]) + normalized
        }
        return end == utf8.endIndex ? line : String(trimmedRight)
    }

    private static func normalizeFirstMappingDelimiterIfChanged(in body: Substring) throws -> String? {
        // 跳过前导空白后首字符为 '#' 时为注释行，保持原样。
        let utf8 = body.utf8
        var firstNonWS = utf8.startIndex
        while firstNonWS < utf8.endIndex {
            let b = utf8[firstNonWS]
            if b == 0x20 || b == 0x09 {
                firstNonWS = utf8.index(after: firstNonWS)
            } else if b >= 0x80 {
                if body.trimmingCharacters(in: .whitespaces).hasPrefix("#") { return nil }
                break
            } else {
                if b == UInt8(ascii: "#") { return nil }
                break
            }
        }

        guard let delimiterIndex = try firstMappingDelimiterIndex(in: body) else {
            return nil
        }

        return normalizedMappingLineIfChanged(body, delimiterIndex: delimiterIndex)
    }

    private static func isMappingDelimiter<S: StringProtocol>(in body: S, at index: String.Index) -> Bool {
        let utf8 = body.utf8
        let afterColon = utf8.index(after: index)
        return afterColon == utf8.endIndex || utf8[afterColon] == 0x20
    }

    private static func normalizedMappingLineIfChanged(_ body: Substring, delimiterIndex: String.Index) -> String? {
        let keySlice = body[..<delimiterIndex]
        // 若键本身首尾无空白、冒号后要么到行尾要么恰有一个空格紧跟非空格内容，则无需改动零拷贝返回 nil。
        let keyUTF8 = keySlice.utf8
        let keyHasEdgeWS: Bool
        if let first = keyUTF8.first, let last = keyUTF8.last {
            keyHasEdgeWS = first == 0x20 || first == 0x09 || first >= 0x80
                || last == 0x20 || last == 0x09 || last >= 0x80
        } else {
            return nil
        }

        let afterColon = body.utf8.index(after: delimiterIndex)
        if !keyHasEdgeWS {
            if afterColon == body.endIndex {
                return nil
            }
            let afterSpace = body.utf8.index(after: afterColon)
            if body.utf8[afterColon] == 0x20 {
                if afterSpace < body.endIndex && body.utf8[afterSpace] != 0x20 {
                    return nil
                }
            }
        }

        let rawKey = keySlice.trimmingCharacters(in: .whitespaces)
        guard !rawKey.isEmpty else {
            return nil
        }

        var valueStart = afterColon
        while valueStart < body.endIndex, body.utf8[valueStart] == 0x20 {
            valueStart = body.utf8.index(after: valueStart)
        }

        guard valueStart < body.endIndex else {
            return "\(rawKey):"
        }

        return "\(rawKey): \(body[valueStart...])"
    }

    private static func appendOutsideBlockLine(_ line: String, to result: inout [String], previousWasBlank: inout Bool) {
        if line.isEmpty {
            if !result.isEmpty, !previousWasBlank {
                result.append("")
            }
            previousWasBlank = true
        } else {
            result.append(line)
            previousWasBlank = false
        }
    }

    private struct BlockScalarHeader {
        let parentIndent: Int
        let explicitContentIndent: Int?
    }

    private struct BlockScalarIndicator {
        let explicitIndent: Int?
    }

    private struct BlockScalarState {
        let parentIndent: Int
        var contentIndent: Int?

        init(header: BlockScalarHeader) {
            parentIndent = header.parentIndent
            contentIndent = header.explicitContentIndent.map { header.parentIndent + $0 }
        }

        mutating func contains(_ line: String) -> Bool {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                return true
            }

            let indent = YAMLPrettifier.leadingIndentWidth(line)
            if let contentIndent {
                return indent >= contentIndent
            }

            guard indent > parentIndent else {
                return false
            }
            contentIndent = indent
            return true
        }
    }

    private static func blockScalarHeader(in line: String) throws -> BlockScalarHeader? {
        // 块标量头必须包含 `|` 或 `>`，不含任一字节时直接 O(1) 早退，跳过整行解析。
        var hasIndicatorByte = false
        for b in line.utf8 {
            if b == 0x7C || b == 0x3E {
                hasIndicatorByte = true
                break
            }
        }
        guard hasIndicatorByte else { return nil }

        let parentIndent = leadingIndentWidth(line)
        var candidate = line.dropFirst(min(parentIndent, line.count))[...]
        candidate = candidate.drop { $0 == " " }
        var mappingIndent = parentIndent

        if candidate.hasPrefix("- ") {
            candidate = candidate.dropFirst(2).drop { $0 == " " }
            mappingIndent += 2
        } else if candidate.hasPrefix("? ") || candidate.hasPrefix(": ") {
            candidate = candidate.dropFirst(2).drop { $0 == " " }
        }

        if let indicator = parseBlockScalarIndicator(candidate) {
            return BlockScalarHeader(
                parentIndent: parentIndent,
                explicitContentIndent: indicator.explicitIndent
            )
        }

        guard let delimiterIndex = try firstMappingDelimiterIndex(in: candidate) else {
            return nil
        }

        let value = candidate[candidate.index(after: delimiterIndex)...].drop { $0 == " " }
        guard let indicator = parseBlockScalarIndicator(value) else {
            return nil
        }
        return BlockScalarHeader(
            parentIndent: mappingIndent,
            explicitContentIndent: indicator.explicitIndent
        )
    }

    private static func parseBlockScalarIndicator(_ candidate: Substring) -> BlockScalarIndicator? {
        guard let marker = candidate.first, marker == "|" || marker == ">" else {
            return nil
        }

        var index = candidate.index(after: candidate.startIndex)
        var explicitIndent: Int?
        var sawChompingIndicator = false

        while index < candidate.endIndex {
            let character = candidate[index]
            if character == "+" || character == "-" {
                guard !sawChompingIndicator else { return nil }
                sawChompingIndicator = true
            } else if let digit = character.wholeNumberValue, (1...9).contains(digit) {
                guard explicitIndent == nil else { return nil }
                explicitIndent = digit
            } else {
                break
            }
            index = candidate.index(after: index)
        }

        let remainder = candidate[index...]
        guard remainder.isEmpty || remainder.first == " " || remainder.first == "\t" else {
            return nil
        }

        let trimmedRemainder = remainder.drop { $0 == " " || $0 == "\t" }
        guard trimmedRemainder.isEmpty || trimmedRemainder.first == "#" else {
            return nil
        }
        return BlockScalarIndicator(explicitIndent: explicitIndent)
    }

    private static func containsStructuralComment(in input: String) throws -> Bool {
        // 无 `#` 字节的 YAML 必不含注释，O(N) 字节扫后直接返回。
        guard input.utf8.contains(UInt8(ascii: "#")) else {
            return false
        }
        var blockScalar: BlockScalarState?
        var quoteState = CommentQuoteState()
        for lineSlice in input.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(lineSlice)
            if var active = blockScalar {
                if active.contains(line) {
                    blockScalar = active
                    continue
                }
                blockScalar = nil
            }
            if try quoteState.containsCommentToken(in: line) { return true }
            if !quoteState.isInsideQuotedScalar, let header = try blockScalarHeader(in: line) {
                blockScalar = BlockScalarState(header: header)
            }
        }
        return false
    }

    private struct CommentQuoteState {
        var inSingleQuote = false
        var inDoubleQuote = false

        var isInsideQuotedScalar: Bool {
            inSingleQuote || inDoubleQuote
        }

        mutating func containsCommentToken(in line: String) throws -> Bool {
            var index = line.startIndex
            // A backslash at the end of a double-quoted physical line escapes
            // the line break, not the first character of the following line.
            var escaped = false

            var scanSteps = 0
            while index < line.endIndex {
                try StructuredTextExecution.checkpoint(scanSteps)
                scanSteps += 1
                let character = line[index]
                if inDoubleQuote {
                    if escaped {
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        inDoubleQuote = false
                    }
                } else if inSingleQuote {
                    if character == "'" {
                        let next = line.index(after: index)
                        if next < line.endIndex, line[next] == "'" {
                            index = next
                        } else {
                            inSingleQuote = false
                        }
                    }
                } else if character == "\"", canOpenQuotedScalar(in: line, at: index) {
                    inDoubleQuote = true
                } else if character == "'", canOpenQuotedScalar(in: line, at: index) {
                    inSingleQuote = true
                } else if character == "#" {
                    if index == line.startIndex {
                        return true
                    }
                    let previous = line[line.index(before: index)]
                    if previous == " " || previous == "\t" {
                        return true
                    }
                }

                index = line.index(after: index)
            }

            return false
        }

        private func canOpenQuotedScalar(in line: String, at index: String.Index) -> Bool {
            let prefix = line[..<index]
            guard let previousIndex = prefix.lastIndex(where: { !$0.isWhitespace }) else {
                return true
            }

            // Quotes inside a plain scalar (for example `it's` or
            // `say "hello"`) do not open quoted-scalar state. YAML quoted
            // scalars begin at the start of a scalar value/key or after a
            // flow/sequence indicator.
            return ":,-?[{".contains(line[previousIndex])
        }
    }

    private static func firstMappingDelimiterIndex<S: StringProtocol>(in body: S) throws -> String.Index? {
        let utf8 = body.utf8
        // 不含冒号字节时直接返回，避免无谓引号状态机扫描。
        guard utf8.contains(UInt8(ascii: ":")) else { return nil }
        var index = utf8.startIndex
        let end = utf8.endIndex
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        var scanSteps = 0
        while index < end {
            try StructuredTextExecution.checkpoint(scanSteps)
            scanSteps += 1
            let byte = utf8[index]

            if inDoubleQuote {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inDoubleQuote = false
                }
            } else if inSingleQuote {
                if byte == UInt8(ascii: "'") {
                    let nextIndex = utf8.index(after: index)
                    if nextIndex < end, utf8[nextIndex] == UInt8(ascii: "'") {
                        index = nextIndex
                    } else {
                        inSingleQuote = false
                    }
                }
            } else if byte == UInt8(ascii: "\"") {
                inDoubleQuote = true
            } else if byte == UInt8(ascii: "'") {
                inSingleQuote = true
            } else if byte == UInt8(ascii: ":"), isMappingDelimiter(in: body, at: index) {
                return index
            }

            index = utf8.index(after: index)
        }

        return nil
    }

    private static func leadingIndentWidth(_ line: String) -> Int {
        var width = 0
        for b in line.utf8 {
            if b == 0x20 {
                width += 1
            } else if b == 0x09 {
                width += 2
            } else {
                break
            }
        }
        return width
    }

    private static func diagnostic(from error: YamlError, input: String) -> FormatDiagnostic {
        switch error {
        case let .reader(problem, offset, _, yaml):
            let readerSuggestion = suggestion(forReaderMessage: yamlReaderMessage(problem))
            if let offset,
               let index = yaml.index(yaml.startIndex, offsetBy: offset, limitedBy: yaml.endIndex) {
                return FormatDiagnostic(
                    formatName: "YAML",
                    message: yamlReaderMessage(problem),
                    input: yaml,
                    index: index,
                    suggestion: readerSuggestion
                )
            }

            return FormatDiagnostic(
                formatName: "YAML",
                message: yamlReaderMessage(problem),
                suggestion: readerSuggestion
            )

        case let .scanner(context, problem, mark, yaml),
             let .parser(context, problem, mark, yaml),
             let .composer(context, problem, mark, yaml):
            let syntaxMessage = yamlSyntaxMessage(problem, context: context?.text, yaml: yaml, mark: mark)
            return FormatDiagnostic(
                formatName: "YAML",
                message: syntaxMessage,
                input: yaml,
                line: mark.line,
                column: mark.column,
                suggestion: suggestion(forSyntaxMessage: syntaxMessage)
            )

        case let .duplicatedKeysInMapping(duplicates, yaml):
            if let mark = duplicates.values.lazy.flatMap({ $0.compactMap(\.mark) }).first {
                return FormatDiagnostic(
                    formatName: "YAML",
                    message: "映射中存在重复键",
                    input: yaml,
                    line: mark.line,
                    column: mark.column,
                    suggestion: "删除重复键，或把同名配置合并到同一个键下。"
                )
            }

            return FormatDiagnostic(
                formatName: "YAML",
                message: "映射中存在重复键",
                suggestion: "删除重复键，或把同名配置合并到同一个键下。"
            )

        case .no:
            return FormatDiagnostic(
                formatName: "YAML",
                message: "无效的 YAML",
                suggestion: genericYAMLSuggestion
            )
        case .memory:
            return FormatDiagnostic(
                formatName: "YAML",
                message: "解析 YAML 时内存不足",
                suggestion: "缩小输入后重试。"
            )
        case let .writer(problem),
             let .emitter(problem),
             let .representer(problem):
            return FormatDiagnostic(
                formatName: "YAML",
                message: yamlOutputMessage(problem),
                suggestion: genericYAMLSuggestion
            )
        case .dataCouldNotBeDecoded:
            return FormatDiagnostic(
                formatName: "YAML",
                message: "YAML 文本编码无法识别",
                suggestion: "确认输入是 UTF-8 兼容文本。"
            )
        }
    }

    private static func yamlReaderMessage(_ problem: String) -> String {
        let normalized = normalizedYAMLProblem(problem)

        switch normalized {
        case "invalid trailing UTF-8 octet":
            return "YAML 文本包含无效的 UTF-8 字节"
        case "unexpected low surrogate area":
            return "YAML 文本包含孤立的低位代理字符"
        case "expected low surrogate area":
            return "YAML 文本中的 Unicode 代理对不完整"
        default:
            return "YAML 文本包含无法读取的字符"
        }
    }

    private static func yamlSyntaxMessage(_ problem: String, context: String?, yaml: String, mark: Mark) -> String {
        let normalized = normalizedYAMLProblem(problem)
        let normalizedContext = normalizedYAMLProblem(context ?? "")

        switch normalized {
        case "could not find expected ':'":
            return "键后缺少冒号"
        case "did not find expected ',' or ']'":
            return "流程列表缺少逗号或右方括号"
        case "did not find expected ',' or '}'":
            return "流程映射缺少逗号或右花括号"
        case "did not find expected key":
            if hasIndentationMismatch(around: mark, in: yaml) {
                return "缩进层级不一致"
            }
            return "映射项缺少键"
        case "did not find expected <document start>":
            if isLikelyMissingMappingColon(around: mark, in: yaml) {
                return "键后缺少冒号"
            }
            return "YAML 顶层文档结构不完整"
        case "did not find expected '-' indicator":
            return "列表项缺少短横线标记"
        case "did not find expected node content":
            return "缺少节点内容"
        case "mapping values are not allowed in this context":
            if isLikelyMissingMappingColon(around: mark, in: yaml) {
                return "键后缺少冒号"
            }
            if hasDeeperIndentWithoutContainer(around: mark, in: yaml) {
                return "缩进层级不合法：这一行比上方的键值行更深，但没有可嵌套的容器"
            }
            return "冒号出现在不允许的位置"
        case "found a tab character where an indentation space is expected",
             "found a tab character that violates indentation":
            return "缩进必须使用空格，不能使用制表符"
        case "found character that cannot start any token":
            if yamlScalar(at: mark, in: yaml) == "\t" {
                return "缩进必须使用空格，不能使用制表符"
            }
            return "当前位置的字符不能开始 YAML 节点"
        case "found unexpected document indicator":
            return "文档分隔符出现在不允许的位置"
        case "found unexpected end of stream":
            if normalizedContext.contains("quoted scalar") {
                return "引号字符串没有闭合"
            }
            return "YAML 内容在结构闭合前结束"
        case "found unknown escape character":
            return "双引号字符串中包含不支持的转义字符"
        case "did not find expected hexdecimal number":
            return "Unicode 转义后缺少十六进制数字"
        case "found unexpected ':'":
            return "冒号出现在不允许的位置"
        case "found undefined tag handle":
            return "使用了未定义的标签句柄"
        case "found undefined alias":
            return "引用了未定义的锚点别名"
        case "but found another document":
            return "只允许包含一个 YAML 文档"
        case "found duplicate %YAML directive":
            return "YAML 版本指令重复"
        case "found duplicate %TAG directive":
            return "YAML 标签指令重复"
        default:
            return fallbackYAMLSyntaxMessage(for: normalized)
        }
    }

    private static func fallbackYAMLSyntaxMessage(for normalized: String) -> String {
        if normalized.contains("quoted scalar") {
            return "引号字符串没有闭合"
        }
        if normalized.contains("directive") {
            return "YAML 指令写法不完整"
        }
        if normalized.contains("tag") {
            return "YAML 标签写法不完整"
        }
        if normalized.contains("escape") {
            return "字符串转义写法不正确"
        }
        if normalized.contains("expected") {
            return "YAML 结构缺少必要的分隔符"
        }
        if normalized.contains("unexpected") {
            return "YAML 结构中出现了不该出现的内容"
        }
        return "YAML 语法错误"
    }

    private static func yamlOutputMessage(_: String) -> String {
        return "YAML 输出生成失败"
    }

    /// 把已确定的中文语法错误文案映射到贴切的修复建议。
    /// 早先所有语法错误共用通用的「检查缩进…」建议，对锚点、引号、文档分隔符类
    /// 错误会指向无关方向；这里按文案给出针对性建议，未覆盖时退回通用提示。
    private static func suggestion(forSyntaxMessage message: String) -> String {
        switch message {
        case "缩进层级不一致", "缩进必须使用空格，不能使用制表符":
            return "同一层级的键使用相同数量的空格缩进，并删除行首的制表符。"
        case "缩进层级不合法：这一行比上方的键值行更深，但没有可嵌套的容器":
            return "把这一行回退到与同层级键相同的缩进；若确实要嵌套，上一行只保留键和冒号，值另起一行书写。"
        case "键后缺少冒号":
            return "在键名后补上冒号与一个空格，例如 `key: value`。"
        case "流程列表缺少逗号或右方括号":
            return "在列表元素之间补上逗号，并补上结尾的 ]。"
        case "流程映射缺少逗号或右花括号":
            return "在映射条目之间补上逗号，并补上结尾的 }。"
        case "引号字符串没有闭合":
            return "补上与被引用内容成对的引号。"
        case "引用了未定义的锚点别名":
            return "先用 &名称 定义锚点，再在同级或后续节点用 *名称 引用。"
        case "使用了未定义的标签句柄":
            return "先在 %TAG 指令中声明该标签句柄，或改用完整标签。"
        case "只允许包含一个 YAML 文档":
            return "删除多余的 --- 分隔符，只保留一个文档。"
        case "文档分隔符出现在不允许的位置":
            return "确认 --- 只出现在文档开头或两个文档之间。"
        case "YAML 版本指令重复":
            return "每个文档只保留一条 %YAML 指令。"
        case "YAML 标签指令重复":
            return "合并重复的 %TAG 指令，或改用不同的标签句柄。"
        case "列表项缺少短横线标记":
            return "为每个列表项补上开头的短横线与一个空格。"
        case "双引号字符串中包含不支持的转义字符":
            return "改用 YAML 支持的转义序列，或把内容放进单引号字符串。"
        case "Unicode 转义后缺少十六进制数字":
            return "在 \\u 或 \\U 后补足对应的十六进制数字。"
        default:
            return genericYAMLSuggestion
        }
    }

    /// 读取阶段的失败都发生在字符解码层面，通用缩进建议在这里不成立。
    private static func suggestion(forReaderMessage message: String) -> String {
        switch message {
        case "YAML 文本包含无效的 UTF-8 字节",
             "YAML 文本包含孤立的低位代理字符",
             "YAML 文本中的 Unicode 代理对不完整",
             "YAML 文本包含无法读取的字符":
            return "确认输入是 UTF-8 兼容文本，且字符串中没有残缺的代理字符。"
        default:
            return genericYAMLSuggestion
        }
    }

    private static func normalizedYAMLProblem(_ problem: String) -> String {
        problem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasIndentationMismatch(around mark: Mark, in yaml: String) -> Bool {
        let lines = yaml.components(separatedBy: .newlines)
        guard lines.indices.contains(mark.line - 1),
              let previous = previousSignificantLine(before: mark.line, in: lines) else {
            return false
        }

        let currentLine = lines[mark.line - 1]
        let currentIndent = leadingIndentWidth(currentLine)
        let previousIndent = leadingIndentWidth(previous.text)
        let currentTrimmed = currentLine.trimmingCharacters(in: .whitespaces)

        guard !currentTrimmed.isEmpty, !currentTrimmed.hasPrefix("#") else {
            return false
        }

        return currentIndent > 0
            && previousIndent > currentIndent
            && ((try? firstMappingDelimiterIndex(in: currentTrimmed)) != nil || currentTrimmed.hasPrefix("- "))
    }

    /// 「a: 1」之后紧跟缩进更深的「b: 2」时，Yams 报的是直译难懂的
    /// "mapping values are not allowed in this context"；真实原因是更深缩进
    /// 没有可挂靠的容器（上一行已带标量值）。这里据缩进几何识别该场景。
    private static func hasDeeperIndentWithoutContainer(around mark: Mark, in yaml: String) -> Bool {
        let lines = yaml.components(separatedBy: .newlines)
        guard lines.indices.contains(mark.line - 1),
              let previous = previousSignificantLine(before: mark.line, in: lines) else {
            return false
        }

        let currentLine = lines[mark.line - 1]
        let currentIndent = leadingIndentWidth(currentLine)
        let previousIndent = leadingIndentWidth(previous.text)
        let currentTrimmed = currentLine.trimmingCharacters(in: .whitespaces)
        let previousTrimmed = previous.text.trimmingCharacters(in: .whitespaces)

        guard !currentTrimmed.isEmpty, !currentTrimmed.hasPrefix("#"),
              !previousTrimmed.isEmpty, !previousTrimmed.hasPrefix("#") else {
            return false
        }

        // 上一行是「键: 值」形式（分隔符后还有同行的值），当前行缩进更深却不是
        // 列表项——它既不属于任何子映射也无列表可挂靠。上一行若以冒号或
        // flow 标点结尾（容器键 / 跨行 flow），更深的缩进是合法嵌套。
        return currentIndent > previousIndent
            && (try? firstMappingDelimiterIndex(in: previousTrimmed)) != nil
            && !previousTrimmed.hasSuffix(":")
            && !previousTrimmed.hasSuffix("[")
            && !previousTrimmed.hasSuffix("{")
            && !previousTrimmed.hasSuffix(",")
            && !currentTrimmed.hasPrefix("- ")
    }

    private static func isLikelyMissingMappingColon(around mark: Mark, in yaml: String) -> Bool {
        let lines = yaml.components(separatedBy: .newlines)
        guard let previous = previousSignificantLine(before: mark.line, in: lines) else {
            return false
        }

        let previousTrimmed = previous.text.trimmingCharacters(in: .whitespaces)
        guard !previousTrimmed.isEmpty,
              !previousTrimmed.hasPrefix("#"),
              !previousTrimmed.hasPrefix("- "),
              (try? firstMappingDelimiterIndex(in: previousTrimmed)) == nil else {
            return false
        }

        guard lines.indices.contains(mark.line - 1) else {
            return false
        }

        let currentLine = lines[mark.line - 1]
        return leadingIndentWidth(currentLine) > leadingIndentWidth(previous.text)
            && (try? firstMappingDelimiterIndex(in: currentLine.trimmingCharacters(in: .whitespaces))) != nil
    }

    private static func previousSignificantLine(before line: Int, in lines: [String]) -> (number: Int, text: String)? {
        guard line > 1 else { return nil }

        for index in stride(from: line - 2, through: 0, by: -1) {
            let text = lines[index]
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (index + 1, text)
            }
        }

        return nil
    }

    private static func yamlScalar(at mark: Mark, in yaml: String) -> Unicode.Scalar? {
        let lines = yaml.components(separatedBy: .newlines)
        guard lines.indices.contains(mark.line - 1) else { return nil }

        let lineScalars = Array(lines[mark.line - 1].unicodeScalars)
        let scalarOffset = max(0, mark.column - 1)
        guard lineScalars.indices.contains(scalarOffset) else { return nil }
        return lineScalars[scalarOffset]
    }

    private static let genericYAMLSuggestion = "检查缩进、冒号后的空格、列表括号和引号是否闭合。"
}
