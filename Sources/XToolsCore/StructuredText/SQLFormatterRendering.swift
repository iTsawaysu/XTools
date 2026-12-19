import Foundation

extension SQLFormatter {
    mutating func handleSymbol(_ value: String) {
        switch value {
        case ",":
            if inlineParenthesesDepth > 0 {
                appendRaw(", ")
            } else if listIndentLevel != nil {
                handleListComma()
            } else {
                appendRaw(", ")
            }

        case ";":
            appendRaw(";")
            flushLine()
            resetStatementState()
            if index < tokens.count - 1 {
                completedOutputBytes += 1
                if !options.minify {
                    if hasOutputLine { output.append("\n") }
                    hasOutputLine = true
                }
            }

        case ".":
            appendRaw(".")

        case "(":
            if nextTokenStartsQuery || (inCreateTable && !createTableParenOpened) {
                appendOpeningQueryParenthesis()
                if inCreateTable {
                    createTableParenOpened = true
                }
            } else {
                appendInlineOpeningParenthesis()
            }

        case ")":
            if overDepth > 0 {
                overDepth -= 1
                flushLine()
                setIndent(max(0, currentIndentLevel - 1))
                appendRaw(")")
            } else if inlineParenthesesDepth > 0 {
                inlineParenthesesDepth -= 1
                trimTrailingSpace()
                appendRaw(")")
            } else {
                flushLine()
                blockIndentLevel = max(0, blockIndentLevel - 1)
                setIndent(blockIndentLevel)
                appendRaw(")")
                inCreateTable = false
                createTableParenOpened = false
            }

        case "=", ">", "<", ">=", "<=", "<>", "!=", "||", "::", "->", "=>", "+", "-", "*", "/":
            appendOperator(value)

        default:
            appendWord(value, wordKind: nil)
        }
    }

    mutating func startClause(_ text: String, indent: Int, wordKind: LastWordKind) {
        flushLine()
        setIndent(indent)
        appendWord(text, wordKind: wordKind)
    }

    mutating func handleListComma() {
        appendRaw(",")
        flushLine()
        setIndent(listIndentLevel ?? blockIndentLevel)
    }

    mutating func appendOpeningQueryParenthesis() {
        if current.utf8.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
            appendRaw("(")
        } else {
            appendRaw(" (")
        }
        flushLine()
        blockIndentLevel += 1
        if inCreateTable {
            listIndentLevel = blockIndentLevel
        } else {
            listIndentLevel = nil
        }
        conditionIndentLevel = nil
        setIndent(blockIndentLevel)
    }

    mutating func appendInlineOpeningParenthesis() {
        if lastWordKind == .over {
            appendRaw(" (")
            overDepth += 1
        } else {
            appendRaw(lastWordKind == .inlineParenPrefix ? " (" : "(")
            inlineParenthesesDepth += 1
        }
    }

    mutating func appendWord(_ value: String, wordKind: LastWordKind?) {
        if needsSpaceBeforeWord {
            appendRaw(" ")
        }

        appendRaw(value)
        if let wordKind {
            lastWordKind = wordKind
        }
    }

    mutating func appendOperator(_ value: String) {
        if value == "::" || value == "->" || value == "->>" || value == "#>" || value == "#>>" {
            trimTrailingSpace()
            appendRaw(value)
            return
        }

        // `count(*)` 与 `t.*`：`(` / `.` 后的 `*` 是限定符的组成部分，
        // 不加空格；后续 token（`,`、`)`、word）各自补齐需要的间隔。
        if value == "*", let last = current.utf8.last, last == UInt8(ascii: "(") || last == UInt8(ascii: ".") {
            appendRaw(value)
            return
        }

        trimTrailingSpace()
        appendRaw(" ")
        appendRaw(value)
        appendRaw(" ")
        lastWordKind = .other
    }

    mutating func appendRaw(_ value: String) {
        guard outputFailure == nil else { return }
        let prefix = current.isEmpty ? indentPrefix() : ""
        let addedBytes = prefix.utf8.count + value.utf8.count
        guard addedBytes <= StructuredTextExecution.outputByteLimit - completedOutputBytes - current.utf8.count else {
            outputFailure = StructuredTextResourceError(format: "SQL", reason: "结果超过处理容量上限")
            return
        }
        if !prefix.isEmpty { current += prefix }
        current += value
    }

    mutating func flushLine() {
        trimTrailingSpacesAndTabs(&current)
        if !current.isEmpty {
            let count = current.utf8.count + (hasOutputLine ? 1 : 0)
            guard count <= StructuredTextExecution.outputByteLimit - completedOutputBytes else {
                outputFailure = StructuredTextResourceError(format: "SQL", reason: "结果超过处理容量上限")
                return
            }
            completedOutputBytes += count
            if options.minify {
                appendMinifiedLine(current)
            } else {
                if hasOutputLine { output.append("\n") }
                output.append(current)
            }
            hasOutputLine = true
        }
        current.removeAll(keepingCapacity: true)
        currentAbsoluteIndent = nil
    }

    private mutating func appendMinifiedLine(_ line: String) {
        // 尾部 ASCII 空格/制表符已在 flushLine 去除；若尾字节为非 ASCII 仍需兼容 Unicode 空白。
        let utf8 = line.utf8
        var start = utf8.startIndex
        while start < utf8.endIndex && (utf8[start] == 0x20 || utf8[start] == 0x09) {
            start = utf8.index(after: start)
        }
        guard start < utf8.endIndex else { return }
        let trimmed: Substring
        if utf8[start] >= 0x80 || (utf8.last.map({ $0 >= 0x80 }) ?? false) {
            let normalized = line.trimmingCharacters(in: .whitespaces)
            guard !normalized.isEmpty else { return }
            trimmed = normalized[...]
        } else {
            trimmed = line[start...]
        }

        if trimmed.utf8.count >= 2,
           trimmed.utf8.first == UInt8(ascii: "-"),
           trimmed.utf8[trimmed.utf8.index(after: trimmed.utf8.startIndex)] == UInt8(ascii: "-") {
            if !currentMinified.isEmpty {
                currentMinified.append(" ")
            }
            currentMinified.append(contentsOf: trimmed)
            if hasMinifiedLine { minifiedOutput.append("\n") }
            minifiedOutput.append(currentMinified)
            hasMinifiedLine = true
            currentMinified.removeAll(keepingCapacity: true)
        } else {
            if !currentMinified.isEmpty {
                let last = currentMinified.utf8.last
                let firstIsClosingOrComma: Bool
                let firstByte = trimmed.utf8.first
                if firstByte == UInt8(ascii: ")") || firstByte == UInt8(ascii: ",") {
                    let nextIdx = trimmed.utf8.index(after: trimmed.utf8.startIndex)
                    if nextIdx == trimmed.utf8.endIndex || trimmed.utf8[nextIdx] < 0x80 {
                        firstIsClosingOrComma = true
                    } else {
                        let ch = trimmed.first
                        firstIsClosingOrComma = ch == ")" || ch == ","
                    }
                } else {
                    firstIsClosingOrComma = false
                }
                if last != UInt8(ascii: "(") && !firstIsClosingOrComma {
                    currentMinified.append(" ")
                }
            }
            currentMinified.append(contentsOf: trimmed)
        }
    }

    mutating func setIndent(_ level: Int) {
        currentIndentLevel = max(0, level)
        currentAbsoluteIndent = nil
    }

    mutating func resetStatementState() {
        blockIndentLevel = 0
        listIndentLevel = nil
        conditionIndentLevel = nil
        currentIndentLevel = 0
        betweenDepth = 0
        overDepth = 0
        inlineParenthesesDepth = 0
        caseBaseIndents.removeAll(keepingCapacity: true)
        inCreateTable = false
        createTableParenOpened = false
    }

    mutating func trimTrailingSpace() {
        while current.utf8.last == 0x20 {
            current.removeLast()
        }
    }

    private func trimTrailingSpacesAndTabs(_ text: inout String) {
        while let last = text.utf8.last, last == 0x20 || last == 0x09 {
            text.removeLast()
        }
    }

    var needsSpaceBeforeWord: Bool {
        guard let last = current.utf8.last else { return false }
        if last == UInt8(ascii: ":"), current.utf8.count >= 2 {
            let prevIdx = current.utf8.index(before: current.utf8.index(before: current.utf8.endIndex))
            if current.utf8[prevIdx] == UInt8(ascii: ":") {
                return false
            }
        }
        return last != 0x20 && last != UInt8(ascii: "(") && last != UInt8(ascii: ".") && last != 0x0A
    }

    private static let cachedIndentSpaces: [String] = (0...128).map { String(repeating: " ", count: $0) }

    func indentPrefix() -> String {
        let count = currentAbsoluteIndent ?? (currentIndentLevel * options.indentWidth)
        if count <= 0 { return "" }
        if count < Self.cachedIndentSpaces.count {
            return Self.cachedIndentSpaces[count]
        }
        return String(repeating: " ", count: count)
    }

    func formattedKeyword(_ keyword: SQLKeyword) -> String {
        switch options.keywordCase {
        case .upper:
            return keyword.upper
        case .lower:
            return keyword.lower
        }
    }

    var nextTokenStartsQuery: Bool {
        guard let next = peekWord(at: index + 1) else { return false }
        return Self.asciiEqualsUpper(next, "SELECT") || Self.asciiEqualsUpper(next, "WITH")
    }

    @inline(__always)
    static func asciiEqualsUpper(_ word: String, _ upper: StaticString) -> Bool {
        let utf8 = word.utf8
        let targetCount = upper.utf8CodeUnitCount
        guard utf8.count == targetCount else { return false }
        return upper.withUTF8Buffer { target in
            var i = 0
            for byte in utf8 {
                let normalized = (byte >= 0x61 && byte <= 0x7A) ? (byte &- 32) : byte
                if normalized != target[i] { return false }
                i += 1
            }
            return true
        }
    }

    func peekKeyword() -> SQLKeyword? {
        guard let first = peekWord(at: index) else { return nil }
        let len = first.utf8.count
        guard len >= 2 && len <= 9 else { return nil }
        guard let firstRaw = first.utf8.first else { return nil }
        let firstByte = (firstRaw >= 0x61 && firstRaw <= 0x7A) ? (firstRaw &- 32) : firstRaw

        switch firstByte {
        case UInt8(ascii: "A"):
            if len == 2, Self.asciiEqualsUpper(first, "AS") { return Self.kwAs }
            if len == 3 {
                if Self.asciiEqualsUpper(first, "AND") { return Self.kwAnd }
                if Self.asciiEqualsUpper(first, "ALL") { return Self.kwAll }
                if Self.asciiEqualsUpper(first, "ASC") { return Self.kwAsc }
            }
            if len == 5, Self.asciiEqualsUpper(first, "ALTER") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "TABLE") {
                    return Self.kwAlterTable
                }
                return Self.kwAlter
            }
        case UInt8(ascii: "B"):
            if len == 2, Self.asciiEqualsUpper(first, "BY") { return Self.kwBy }
            if len == 5, Self.asciiEqualsUpper(first, "BEGIN") { return Self.kwBegin }
            if len == 7, Self.asciiEqualsUpper(first, "BETWEEN") { return Self.kwBetween }
        case UInt8(ascii: "C"):
            if len == 4, Self.asciiEqualsUpper(first, "CASE") { return Self.kwCase }
            if len == 5, Self.asciiEqualsUpper(first, "CROSS") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "JOIN") {
                    return Self.kwCrossJoin
                }
                return Self.kwCross
            }
            if len == 6 {
                if Self.asciiEqualsUpper(first, "CREATE") {
                    if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "TABLE") {
                        return Self.kwCreateTable
                    }
                    return Self.kwCreate
                }
                if Self.asciiEqualsUpper(first, "COMMIT") { return Self.kwCommit }
            }
        case UInt8(ascii: "D"):
            if len == 4 {
                if Self.asciiEqualsUpper(first, "DESC") { return Self.kwDesc }
                if Self.asciiEqualsUpper(first, "DROP") { return Self.kwDrop }
            }
            if len == 6, Self.asciiEqualsUpper(first, "DELETE") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "FROM") {
                    return Self.kwDeleteFrom
                }
                return Self.kwDelete
            }
            if len == 8, Self.asciiEqualsUpper(first, "DISTINCT") { return Self.kwDistinct }
        case UInt8(ascii: "E"):
            if len == 3, Self.asciiEqualsUpper(first, "END") { return Self.kwEnd }
            if len == 4, Self.asciiEqualsUpper(first, "ELSE") { return Self.kwElse }
            if len == 6 {
                if Self.asciiEqualsUpper(first, "EXISTS") { return Self.kwExists }
                if Self.asciiEqualsUpper(first, "EXCEPT") { return Self.kwExcept }
            }
        case UInt8(ascii: "F"):
            if len == 4 {
                if Self.asciiEqualsUpper(first, "FROM") { return Self.kwFrom }
                if Self.asciiEqualsUpper(first, "FULL") {
                    if let w2 = peekWord(at: index + 1) {
                        if Self.asciiEqualsUpper(w2, "OUTER"),
                           let w3 = peekWord(at: index + 2),
                           Self.asciiEqualsUpper(w3, "JOIN") {
                            return Self.kwFullOuterJoin
                        }
                        if Self.asciiEqualsUpper(w2, "JOIN") { return Self.kwFullJoin }
                    }
                    return Self.kwFull
                }
            }
            if len == 5 {
                if Self.asciiEqualsUpper(first, "FALSE") { return Self.kwFalse }
                if Self.asciiEqualsUpper(first, "FETCH") { return Self.kwFetch }
            }
        case UInt8(ascii: "G"):
            if len == 5, Self.asciiEqualsUpper(first, "GROUP") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "BY") {
                    return Self.kwGroupBy
                }
                return Self.kwGroup
            }
        case UInt8(ascii: "H"):
            if len == 6, Self.asciiEqualsUpper(first, "HAVING") { return Self.kwHaving }
        case UInt8(ascii: "I"):
            if len == 2 {
                if Self.asciiEqualsUpper(first, "IN") { return Self.kwIn }
                if Self.asciiEqualsUpper(first, "IS") {
                    if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "NOT") {
                        return Self.kwIsNot
                    }
                    return Self.kwIs
                }
            }
            if len == 4, Self.asciiEqualsUpper(first, "INTO") { return Self.kwInto }
            if len == 5, Self.asciiEqualsUpper(first, "INNER") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "JOIN") {
                    return Self.kwInnerJoin
                }
                return Self.kwInner
            }
            if len == 6, Self.asciiEqualsUpper(first, "INSERT") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "INTO") {
                    return Self.kwInsertInto
                }
                return Self.kwInsert
            }
            if len == 9, Self.asciiEqualsUpper(first, "INTERSECT") { return Self.kwIntersect }
        case UInt8(ascii: "J"):
            if len == 4, Self.asciiEqualsUpper(first, "JOIN") { return Self.kwJoin }
        case UInt8(ascii: "L"):
            if len == 4 {
                if Self.asciiEqualsUpper(first, "LEFT") {
                    if let w2 = peekWord(at: index + 1) {
                        if Self.asciiEqualsUpper(w2, "OUTER"),
                           let w3 = peekWord(at: index + 2),
                           Self.asciiEqualsUpper(w3, "JOIN") {
                            return Self.kwLeftOuterJoin
                        }
                        if Self.asciiEqualsUpper(w2, "JOIN") { return Self.kwLeftJoin }
                    }
                    return Self.kwLeft
                }
                if Self.asciiEqualsUpper(first, "LIKE") { return Self.kwLike }
            }
            if len == 5, Self.asciiEqualsUpper(first, "LIMIT") { return Self.kwLimit }
        case UInt8(ascii: "N"):
            if len == 3, Self.asciiEqualsUpper(first, "NOT") { return Self.kwNot }
            if len == 4, Self.asciiEqualsUpper(first, "NULL") { return Self.kwNull }
        case UInt8(ascii: "O"):
            if len == 2 {
                if Self.asciiEqualsUpper(first, "ON") {
                    if let w2 = peekWord(at: index + 1) {
                        if Self.asciiEqualsUpper(w2, "UPDATE") { return Self.kwOnUpdate }
                        if Self.asciiEqualsUpper(w2, "DELETE") { return Self.kwOnDelete }
                        if Self.asciiEqualsUpper(w2, "CONFLICT") { return Self.kwOnConflict }
                    }
                    return Self.kwOn
                }
                if Self.asciiEqualsUpper(first, "OR") { return Self.kwOr }
            }
            if len == 4, Self.asciiEqualsUpper(first, "OVER") { return Self.kwOver }
            if len == 5 {
                if Self.asciiEqualsUpper(first, "ORDER") {
                    if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "BY") {
                        return Self.kwOrderBy
                    }
                    return Self.kwOrder
                }
                if Self.asciiEqualsUpper(first, "OUTER") { return Self.kwOuter }
            }
            if len == 6, Self.asciiEqualsUpper(first, "OFFSET") { return Self.kwOffset }
        case UInt8(ascii: "P"):
            if len == 9, Self.asciiEqualsUpper(first, "PARTITION") { return Self.kwPartition }
        case UInt8(ascii: "R"):
            if len == 5, Self.asciiEqualsUpper(first, "RIGHT") {
                if let w2 = peekWord(at: index + 1) {
                    if Self.asciiEqualsUpper(w2, "OUTER"),
                       let w3 = peekWord(at: index + 2),
                       Self.asciiEqualsUpper(w3, "JOIN") {
                        return Self.kwRightOuterJoin
                    }
                    if Self.asciiEqualsUpper(w2, "JOIN") { return Self.kwRightJoin }
                }
                return Self.kwRight
            }
            if len == 8, Self.asciiEqualsUpper(first, "ROLLBACK") { return Self.kwRollback }
            if len == 9, Self.asciiEqualsUpper(first, "RETURNING") { return Self.kwReturning }
        case UInt8(ascii: "S"):
            if len == 3, Self.asciiEqualsUpper(first, "SET") {
                if let w2 = peekWord(at: index + 1) {
                    if Self.asciiEqualsUpper(w2, "NULL") { return Self.kwSetNull }
                    if Self.asciiEqualsUpper(w2, "DEFAULT") { return Self.kwSetDefault }
                }
                return Self.kwSet
            }
            if len == 6, Self.asciiEqualsUpper(first, "SELECT") { return Self.kwSelect }
        case UInt8(ascii: "T"):
            if len == 4 {
                if Self.asciiEqualsUpper(first, "THEN") { return Self.kwThen }
                if Self.asciiEqualsUpper(first, "TRUE") { return Self.kwTrue }
            }
            if len == 5, Self.asciiEqualsUpper(first, "TABLE") { return Self.kwTable }
        case UInt8(ascii: "U"):
            if len == 5, Self.asciiEqualsUpper(first, "UNION") {
                if let w2 = peekWord(at: index + 1), Self.asciiEqualsUpper(w2, "ALL") {
                    return Self.kwUnionAll
                }
                return Self.kwUnion
            }
            if len == 6, Self.asciiEqualsUpper(first, "UPDATE") { return Self.kwUpdate }
        case UInt8(ascii: "V"):
            if len == 6, Self.asciiEqualsUpper(first, "VALUES") { return Self.kwValues }
        case UInt8(ascii: "W"):
            if len == 4 {
                if Self.asciiEqualsUpper(first, "WHEN") { return Self.kwWhen }
                if Self.asciiEqualsUpper(first, "WITH") { return Self.kwWith }
            }
            if len == 5, Self.asciiEqualsUpper(first, "WHERE") { return Self.kwWhere }
        default:
            break
        }
        return nil
    }

    func peekWord(at position: Int) -> String? {
        guard position < tokens.count, case .word(let value) = tokens[position] else {
            return nil
        }
        return value
    }

    private static let kwSelect = SQLKeyword(id: .select, upper: "SELECT", lower: "select", length: 1)
    private static let kwWith = SQLKeyword(id: .with, upper: "WITH", lower: "with", length: 1)
    private static let kwFrom = SQLKeyword(id: .from, upper: "FROM", lower: "from", length: 1)
    private static let kwWhere = SQLKeyword(id: .where, upper: "WHERE", lower: "where", length: 1)
    private static let kwGroup = SQLKeyword(id: .other, upper: "GROUP", lower: "group", length: 1)
    private static let kwBy = SQLKeyword(id: .other, upper: "BY", lower: "by", length: 1)
    private static let kwHaving = SQLKeyword(id: .having, upper: "HAVING", lower: "having", length: 1)
    private static let kwOrder = SQLKeyword(id: .other, upper: "ORDER", lower: "order", length: 1)
    private static let kwLimit = SQLKeyword(id: .limit, upper: "LIMIT", lower: "limit", length: 1)
    private static let kwOffset = SQLKeyword(id: .offset, upper: "OFFSET", lower: "offset", length: 1)
    private static let kwFetch = SQLKeyword(id: .fetch, upper: "FETCH", lower: "fetch", length: 1)
    private static let kwJoin = SQLKeyword(id: .join, upper: "JOIN", lower: "join", length: 1)
    private static let kwLeft = SQLKeyword(id: .other, upper: "LEFT", lower: "left", length: 1)
    private static let kwRight = SQLKeyword(id: .other, upper: "RIGHT", lower: "right", length: 1)
    private static let kwInner = SQLKeyword(id: .other, upper: "INNER", lower: "inner", length: 1)
    private static let kwFull = SQLKeyword(id: .other, upper: "FULL", lower: "full", length: 1)
    private static let kwCross = SQLKeyword(id: .other, upper: "CROSS", lower: "cross", length: 1)
    private static let kwOuter = SQLKeyword(id: .other, upper: "OUTER", lower: "outer", length: 1)
    private static let kwOn = SQLKeyword(id: .on, upper: "ON", lower: "on", length: 1)
    private static let kwAnd = SQLKeyword(id: .and, upper: "AND", lower: "and", length: 1)
    private static let kwOr = SQLKeyword(id: .or, upper: "OR", lower: "or", length: 1)
    private static let kwUnion = SQLKeyword(id: .union, upper: "UNION", lower: "union", length: 1)
    private static let kwAll = SQLKeyword(id: .other, upper: "ALL", lower: "all", length: 1)
    private static let kwExcept = SQLKeyword(id: .except, upper: "EXCEPT", lower: "except", length: 1)
    private static let kwIntersect = SQLKeyword(id: .intersect, upper: "INTERSECT", lower: "intersect", length: 1)
    private static let kwInsert = SQLKeyword(id: .other, upper: "INSERT", lower: "insert", length: 1)
    private static let kwInto = SQLKeyword(id: .other, upper: "INTO", lower: "into", length: 1)
    private static let kwValues = SQLKeyword(id: .values, upper: "VALUES", lower: "values", length: 1)
    private static let kwUpdate = SQLKeyword(id: .update, upper: "UPDATE", lower: "update", length: 1)
    private static let kwSet = SQLKeyword(id: .set, upper: "SET", lower: "set", length: 1)
    private static let kwDelete = SQLKeyword(id: .other, upper: "DELETE", lower: "delete", length: 1)
    private static let kwCreate = SQLKeyword(id: .other, upper: "CREATE", lower: "create", length: 1)
    private static let kwTable = SQLKeyword(id: .other, upper: "TABLE", lower: "table", length: 1)
    private static let kwAlter = SQLKeyword(id: .other, upper: "ALTER", lower: "alter", length: 1)
    private static let kwDrop = SQLKeyword(id: .other, upper: "DROP", lower: "drop", length: 1)
    private static let kwCase = SQLKeyword(id: .case, upper: "CASE", lower: "case", length: 1)
    private static let kwWhen = SQLKeyword(id: .when, upper: "WHEN", lower: "when", length: 1)
    private static let kwThen = SQLKeyword(id: .other, upper: "THEN", lower: "then", length: 1)
    private static let kwElse = SQLKeyword(id: .else, upper: "ELSE", lower: "else", length: 1)
    private static let kwEnd = SQLKeyword(id: .end, upper: "END", lower: "end", length: 1)
    private static let kwAs = SQLKeyword(id: .other, upper: "AS", lower: "as", length: 1)
    private static let kwIs = SQLKeyword(id: .other, upper: "IS", lower: "is", length: 1)
    private static let kwNot = SQLKeyword(id: .other, upper: "NOT", lower: "not", length: 1)
    private static let kwNull = SQLKeyword(id: .other, upper: "NULL", lower: "null", length: 1)
    private static let kwTrue = SQLKeyword(id: .other, upper: "TRUE", lower: "true", length: 1)
    private static let kwFalse = SQLKeyword(id: .other, upper: "FALSE", lower: "false", length: 1)
    private static let kwExists = SQLKeyword(id: .exists, upper: "EXISTS", lower: "exists", length: 1)
    private static let kwIn = SQLKeyword(id: .in, upper: "IN", lower: "in", length: 1)
    private static let kwLike = SQLKeyword(id: .other, upper: "LIKE", lower: "like", length: 1)
    private static let kwBetween = SQLKeyword(id: .between, upper: "BETWEEN", lower: "between", length: 1)
    private static let kwDistinct = SQLKeyword(id: .distinct, upper: "DISTINCT", lower: "distinct", length: 1)
    private static let kwOver = SQLKeyword(id: .over, upper: "OVER", lower: "over", length: 1)
    private static let kwPartition = SQLKeyword(id: .partition, upper: "PARTITION", lower: "partition", length: 1)
    private static let kwDesc = SQLKeyword(id: .other, upper: "DESC", lower: "desc", length: 1)
    private static let kwAsc = SQLKeyword(id: .other, upper: "ASC", lower: "asc", length: 1)
    private static let kwReturning = SQLKeyword(id: .returning, upper: "RETURNING", lower: "returning", length: 1)
    private static let kwBegin = SQLKeyword(id: .other, upper: "BEGIN", lower: "begin", length: 1)
    private static let kwCommit = SQLKeyword(id: .other, upper: "COMMIT", lower: "commit", length: 1)
    private static let kwRollback = SQLKeyword(id: .other, upper: "ROLLBACK", lower: "rollback", length: 1)

    private static let kwGroupBy = SQLKeyword(id: .groupBy, upper: "GROUP BY", lower: "group by", length: 2)
    private static let kwOrderBy = SQLKeyword(id: .orderBy, upper: "ORDER BY", lower: "order by", length: 2)
    private static let kwLeftJoin = SQLKeyword(id: .leftJoin, upper: "LEFT JOIN", lower: "left join", length: 2)
    private static let kwRightJoin = SQLKeyword(id: .rightJoin, upper: "RIGHT JOIN", lower: "right join", length: 2)
    private static let kwInnerJoin = SQLKeyword(id: .innerJoin, upper: "INNER JOIN", lower: "inner join", length: 2)
    private static let kwFullJoin = SQLKeyword(id: .fullJoin, upper: "FULL JOIN", lower: "full join", length: 2)
    private static let kwCrossJoin = SQLKeyword(id: .crossJoin, upper: "CROSS JOIN", lower: "cross join", length: 2)
    private static let kwLeftOuterJoin = SQLKeyword(id: .leftOuterJoin, upper: "LEFT OUTER JOIN", lower: "left outer join", length: 3)
    private static let kwRightOuterJoin = SQLKeyword(id: .rightOuterJoin, upper: "RIGHT OUTER JOIN", lower: "right outer join", length: 3)
    private static let kwFullOuterJoin = SQLKeyword(id: .fullOuterJoin, upper: "FULL OUTER JOIN", lower: "full outer join", length: 3)
    private static let kwUnionAll = SQLKeyword(id: .unionAll, upper: "UNION ALL", lower: "union all", length: 2)
    private static let kwInsertInto = SQLKeyword(id: .insertInto, upper: "INSERT INTO", lower: "insert into", length: 2)
    private static let kwDeleteFrom = SQLKeyword(id: .deleteFrom, upper: "DELETE FROM", lower: "delete from", length: 2)
    private static let kwCreateTable = SQLKeyword(id: .createTable, upper: "CREATE TABLE", lower: "create table", length: 2)
    private static let kwAlterTable = SQLKeyword(id: .alterTable, upper: "ALTER TABLE", lower: "alter table", length: 2)
    private static let kwIsNot = SQLKeyword(id: .other, upper: "IS NOT", lower: "is not", length: 2)
    private static let kwOnUpdate = SQLKeyword(id: .onUpdate, upper: "ON UPDATE", lower: "on update", length: 2)
    private static let kwOnDelete = SQLKeyword(id: .onDelete, upper: "ON DELETE", lower: "on delete", length: 2)
    private static let kwOnConflict = SQLKeyword(id: .onConflict, upper: "ON CONFLICT", lower: "on conflict", length: 2)
    private static let kwSetNull = SQLKeyword(id: .setNull, upper: "SET NULL", lower: "set null", length: 2)
    private static let kwSetDefault = SQLKeyword(id: .setDefault, upper: "SET DEFAULT", lower: "set default", length: 2)
}
