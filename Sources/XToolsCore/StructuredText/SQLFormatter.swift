import Foundation

enum SQLKeywordID {
    case with, select, distinct, from, `where`, groupBy, orderBy
    case having, limit, offset, fetch, returning
    case join, leftJoin, rightJoin, innerJoin, fullJoin, crossJoin
    case leftOuterJoin, rightOuterJoin, fullOuterJoin
    case on, and, or
    case union, unionAll, except, intersect
    case insertInto, update, deleteFrom, alterTable, createTable
    case onUpdate, onDelete, onConflict
    case setNull, setDefault
    case between, over, partition
    case values, set
    case `case`, when, `else`, end
    case `in`, exists
    case other
}

struct SQLKeyword {
    let id: SQLKeywordID
    let upper: String
    let lower: String
    let length: Int
}

struct SQLFormatter {
    enum LastWordKind {
        case other
        case over
        case inlineParenPrefix
    }

    let tokens: [SQLToken]
    let options: SQLFormatting.Options
    var index = 0
    var output = ""
    var hasOutputLine = false
    var minifiedOutput = ""
    var hasMinifiedLine = false
    var currentMinified = ""
    var current = ""
    var completedOutputBytes = 0
    var outputFailure: StructuredTextResourceError?
    var currentIndentLevel = 0
    var currentAbsoluteIndent: Int?
    var blockIndentLevel = 0
    var listIndentLevel: Int?
    var conditionIndentLevel: Int?
    var inlineParenthesesDepth = 0
    var caseBaseIndents: [Int] = []
    var lastWordKind: LastWordKind = .other
    var betweenDepth = 0
    var overDepth = 0
    var inCreateTable = false
    var createTableParenOpened = false

    init(tokens: [SQLToken], options: SQLFormatting.Options) {
        self.tokens = tokens
        self.options = options
        if options.minify {
            minifiedOutput.reserveCapacity(min(tokens.count * 6, 262_144))
            currentMinified.reserveCapacity(256)
        } else {
            output.reserveCapacity(min(tokens.count * 8, 262_144))
        }
        current.reserveCapacity(128)
    }

    mutating func render() throws -> String {
        try StructuredTextExecution.checkCancellation()
        var steps = 0
        while index < tokens.count {
            try StructuredTextExecution.checkpoint(steps)
            steps += 1
            if let keyword = peekKeyword() {
                index += keyword.length
                handleKeyword(keyword)
            } else {
                consume(tokens[index])
                index += 1
            }
            if let outputFailure { throw outputFailure }
        }

        flushLine()
        if let outputFailure { throw outputFailure }
        try StructuredTextExecution.checkCancellation()

        if options.minify {
            if !currentMinified.isEmpty {
                if hasMinifiedLine { minifiedOutput.append("\n") }
                minifiedOutput.append(currentMinified)
                hasMinifiedLine = true
                currentMinified.removeAll(keepingCapacity: true)
            }
            return minifiedOutput
        }

        return output
    }

    private mutating func handleKeyword(_ keyword: SQLKeyword) {
        let text = formattedKeyword(keyword)
        let wordKind: LastWordKind = switch keyword.id {
        case .over: .over
        case .in, .exists, .values: .inlineParenPrefix
        default: .other
        }

        switch keyword.id {
        case .with:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)

        case .select:
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            // Only flush if DISTINCT doesn't follow.
            if let next = peekWord(at: index), Self.asciiEqualsUpper(next, "DISTINCT") {
                // Keep DISTINCT on the same line as SELECT.
            } else {
                flushLine()
                listIndentLevel = blockIndentLevel + 1
                setIndent(listIndentLevel ?? blockIndentLevel)
            }

        case .distinct:
            appendWord(text, wordKind: wordKind)
            flushLine()
            listIndentLevel = blockIndentLevel + 1
            setIndent(listIndentLevel ?? blockIndentLevel)

        case .from:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            flushLine()
            listIndentLevel = blockIndentLevel + 1
            setIndent(listIndentLevel ?? blockIndentLevel)

        case .where:
            listIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            flushLine()
            conditionIndentLevel = blockIndentLevel + 1
            setIndent(conditionIndentLevel ?? blockIndentLevel)

        case .groupBy, .orderBy:
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            flushLine()
            listIndentLevel = blockIndentLevel + 1
            setIndent(listIndentLevel ?? blockIndentLevel)

        case .having, .limit, .offset, .fetch, .returning:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)

        case .join, .leftJoin, .rightJoin, .innerJoin, .fullJoin, .crossJoin,
             .leftOuterJoin, .rightOuterJoin, .fullOuterJoin:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel + 1, wordKind: wordKind)

        case .on:
            listIndentLevel = nil
            conditionIndentLevel = nil
            appendWord(text, wordKind: wordKind)

        case .and, .or:
            if betweenDepth > 0 && keyword.id == .and {
                betweenDepth -= 1
                appendWord(text, wordKind: wordKind)
            } else {
                listIndentLevel = nil
                flushLine()
                setIndent(conditionIndentLevel ?? blockIndentLevel + 1)
                appendWord(text, wordKind: wordKind)
            }

        case .union, .unionAll, .except, .intersect:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            flushLine()

        case .insertInto, .update, .deleteFrom, .alterTable:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)

        case .createTable:
            listIndentLevel = nil
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            inCreateTable = true

        case .onUpdate, .onDelete, .onConflict:
            appendWord(text, wordKind: wordKind)

        case .setNull, .setDefault:
            appendWord(text, wordKind: wordKind)

        case .between:
            betweenDepth += 1
            appendWord(text, wordKind: wordKind)

        case .over:
            appendWord(text, wordKind: wordKind)

        case .partition:
            if overDepth > 0 {
                flushLine()
                setIndent(currentIndentLevel + 1)
                appendWord(text, wordKind: wordKind)
            } else {
                appendWord(text, wordKind: wordKind)
            }

        case .values, .set:
            conditionIndentLevel = nil
            startClause(text, indent: blockIndentLevel, wordKind: wordKind)
            flushLine()
            listIndentLevel = blockIndentLevel + 1
            setIndent(listIndentLevel ?? blockIndentLevel)

        case .case:
            appendWord(text, wordKind: wordKind)
            flushLine()
            caseBaseIndents.append(currentIndentLevel)
            setIndent(currentIndentLevel + 1)

        case .when, .else:
            flushLine()
            setIndent((caseBaseIndents.last ?? blockIndentLevel) + 1)
            appendWord(text, wordKind: wordKind)

        case .end:
            flushLine()
            let baseIndent = caseBaseIndents.popLast() ?? blockIndentLevel
            setIndent(baseIndent)
            appendWord(text, wordKind: wordKind)

        case .in, .exists, .other:
            appendWord(text, wordKind: wordKind)
        }
    }

    private mutating func consume(_ token: SQLToken) {
        switch token {
        case .word(let value):
            // 全部 inline-paren 前缀关键字（IN/EXISTS/VALUES/OVER）均已在 peekKeyword 拦截，
            // 非关键字标识符必然不会触发前缀空格规则。
            appendWord(value, wordKind: .other)
        case .number(let value), .stringLiteral(let value):
            appendWord(value, wordKind: nil)
        case .comment(let value):
            flushLine()
            appendWord(value, wordKind: nil)
            flushLine()
        case .symbol(let value):
            handleSymbol(value)
        }
    }
}
