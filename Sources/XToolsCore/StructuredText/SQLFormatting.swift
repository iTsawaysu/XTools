import Foundation

public enum SQLFormatting {
    public enum KeywordCase: String, CaseIterable, Sendable {
        case upper
        case lower
    }

    public struct Options: Equatable, Sendable {
        public var keywordCase: KeywordCase
        public var indentWidth: Int
        public var minify: Bool

        public init(
            keywordCase: KeywordCase = .upper,
            indentWidth: Int = 2,
            minify: Bool = false
        ) {
            self.keywordCase = keywordCase
            self.indentWidth = max(2, min(8, indentWidth))
            self.minify = minify
        }
    }

    public enum ValidationError: Error, Equatable, LocalizedError {
        case emptyInput(FormatDiagnostic)
        case missingStatementKeyword(FormatDiagnostic)
        case incompleteStatement(FormatDiagnostic)
        case unbalancedParentheses(FormatDiagnostic)
        case unterminatedString(FormatDiagnostic)
        case unterminatedBlockComment(FormatDiagnostic)
        case unsupportedDialectLiteral(FormatDiagnostic)

        public var errorDescription: String? {
            diagnostic.workspaceMessage
        }

        public var diagnostic: FormatDiagnostic {
            switch self {
            case .emptyInput(let diagnostic),
                 .missingStatementKeyword(let diagnostic),
                 .incompleteStatement(let diagnostic),
                 .unbalancedParentheses(let diagnostic),
                 .unterminatedString(let diagnostic),
                 .unterminatedBlockComment(let diagnostic),
                 .unsupportedDialectLiteral(let diagnostic):
                return diagnostic
            }
        }
    }

    public static func validate(_ input: String) throws {
        try StructuredTextExecution.validateInput(input, format: "SQL")
        var lexer = SQLLexer(input)
        let tokens = try lexer.tokenizeWithPositions()
        try validate(tokens, input: input)
    }

    public static func format(_ input: String, options: Options = Options()) throws -> String {
        try StructuredTextExecution.validateInput(input, format: "SQL")
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if StructuredTextExecution.cancellationProbe == nil {
            let rustSQL = RustCoreBridge.sqlFormat(
                input,
                indent: options.indentWidth,
                uppercase: options.keywordCase == .upper,
                compact: options.minify,
                maxOutputBytes: StructuredTextExecution.outputByteLimit
            )
            if rustSQL.code == -1 { throw CancellationError() }
            if rustSQL.code == 4 {
                throw StructuredTextResourceError(format: "SQL", reason: "结果超过处理容量上限")
            }
            if rustSQL.code == 0 {
                try StructuredTextExecution.checkCancellation()
                return rustSQL.text
            }
        }

        var lexer = SQLLexer(input)
        let positionedTokens = try lexer.tokenizeWithPositions()
        try validate(positionedTokens, input: input)

        var formatter = SQLFormatter(tokens: positionedTokens.map(\.token), options: options)
        return try formatter.render()
    }

    private static func validate(_ tokens: [SQLPositionedToken], input: String) throws {
        guard !tokens.isEmpty else {
            throw ValidationError.emptyInput(
                FormatDiagnostic(
                    formatName: "SQL",
                    message: "SQL 不能为空",
                    suggestion: "输入 SELECT、INSERT、UPDATE、DELETE 等 SQL 语句后再格式化。"
                )
            )
        }

        var openParentheses: [SQLPositionedToken] = []
        var hasStatementKeyword = false

        for (tokenOffset, positionedToken) in tokens.enumerated() {
            try StructuredTextExecution.checkpoint(tokenOffset)
            switch positionedToken.token {
            case .symbol("("):
                openParentheses.append(positionedToken)
            case .symbol(")"):
                guard !openParentheses.isEmpty else {
                    throw ValidationError.unbalancedParentheses(
                        diagnostic(
                            input: input,
                            sourceByteOffset: positionedToken.sourceByteOffset,
                            message: "右括号没有对应的左括号",
                            suggestion: "删除这个 )，或在前面补上对应的 (。"
                        )
                    )
                }
                _ = openParentheses.removeLast()
            case .word(let value):
                if !hasStatementKeyword && isStatementKeyword(value) {
                    hasStatementKeyword = true
                }
            default:
                break
            }
        }

        if let unmatchedOpening = openParentheses.last {
            throw ValidationError.unbalancedParentheses(
                diagnostic(
                    input: input,
                    sourceByteOffset: unmatchedOpening.sourceByteOffset,
                    message: "左括号没有对应的右括号",
                    suggestion: "补上对应的 )，或删除多余的 (。"
                )
            )
        }

        if let standaloneClauseDiagnostic = standaloneClauseDiagnostic(in: tokens, input: input) {
            throw ValidationError.incompleteStatement(standaloneClauseDiagnostic)
        }

        guard hasStatementKeyword else {
            throw ValidationError.missingStatementKeyword(
                diagnostic(
                    input: input,
                    sourceIndex: firstNonWhitespaceIndex(in: input),
                    message: "未找到可识别的 SQL 语句关键字",
                    suggestion: "确认语句以 SELECT、WITH、INSERT、UPDATE、DELETE、CREATE 等关键字开头。"
                )
            )
        }

        try validateObviousSelectStructure(tokens, input: input)
    }

    private static func validateObviousSelectStructure(_ tokens: [SQLPositionedToken], input: String) throws {
        var statementStart = tokens.startIndex
        var depth = 0

        for index in tokens.indices {
            try StructuredTextExecution.checkpoint(index)
            switch tokens[index].token {
            case .symbol("("):
                depth += 1
            case .symbol(")"):
                depth = max(0, depth - 1)
            case .symbol(";") where depth == 0:
                try validateSelectStatement(tokens[statementStart..<index], input: input)
                statementStart = tokens.index(after: index)
            default:
                break
            }
        }

        if statementStart < tokens.endIndex {
            try validateSelectStatement(tokens[statementStart..<tokens.endIndex], input: input)
        }
    }

    private static func validateSelectStatement(
        _ tokens: ArraySlice<SQLPositionedToken>,
        input: String
    ) throws {
        var depth = 0
        var selectIndex: Int?
        var fromIndices: [Int] = []
        var orderIndices: [Int] = []
        for index in tokens.indices {
            try StructuredTextExecution.checkpoint(index)
            let token = tokens[index].token
            switch token {
            case .symbol("("):
                depth += 1
            case .symbol(")"):
                depth = max(0, depth - 1)
            default:
                guard depth == 0 else { continue }
                if isKeyword("SELECT", token), selectIndex == nil {
                    selectIndex = index
                } else if isKeyword("FROM", token) {
                    fromIndices.append(index)
                } else if isKeyword("ORDER", token) {
                    orderIndices.append(index)
                }
            }
        }

        guard let selectIndex else {
            return
        }

        guard hasTopLevelExpression(after: selectIndex, in: tokens) else {
            throw ValidationError.incompleteStatement(
                diagnostic(
                    input: input,
                    sourceByteOffset: tokens[selectIndex].sourceByteOffset,
                    message: "SELECT 缺少要查询的列或表达式",
                    suggestion: "在 SELECT 后补上列名、表达式或 *。"
                )
            )
        }

        try validateFromClauses(at: fromIndices, in: tokens, input: input)
        try validateOrderByClauses(at: orderIndices, in: tokens, input: input)
    }

    private static func validateFromClauses(
        at indices: [Int],
        in tokens: ArraySlice<SQLPositionedToken>,
        input: String
    ) throws {
        for index in indices {
            guard hasTopLevelExpression(after: index, in: tokens) else {
                throw ValidationError.incompleteStatement(
                    diagnostic(
                        input: input,
                        sourceByteOffset: tokens[index].sourceByteOffset,
                        message: "FROM 缺少表名或子查询",
                        suggestion: "在 FROM 后补上表名、视图名或子查询。"
                    )
                )
            }
        }
    }

    private static func validateOrderByClauses(
        at indices: [Int],
        in tokens: ArraySlice<SQLPositionedToken>,
        input: String
    ) throws {
        for index in indices {
            guard let nextIndex = nextSignificantTopLevelIndex(after: index, in: tokens),
                  isKeyword("BY", tokens[nextIndex].token),
                  hasTopLevelExpression(after: nextIndex, in: tokens) else {
                throw ValidationError.incompleteStatement(
                    diagnostic(
                        input: input,
                        sourceByteOffset: tokens[index].sourceByteOffset,
                        message: "ORDER BY 缺少排序表达式",
                        suggestion: "在 ORDER BY 后补上列名或排序表达式。"
                    )
                )
            }
        }
    }

    private static func hasTopLevelExpression(
        after index: ArraySlice<SQLPositionedToken>.Index,
        in tokens: ArraySlice<SQLPositionedToken>
    ) -> Bool {
        guard let nextIndex = nextSignificantTopLevelIndex(after: index, in: tokens) else {
            return false
        }

        return !isClauseBoundary(tokens[nextIndex].token)
    }

    private static func nextSignificantTopLevelIndex(
        after index: ArraySlice<SQLPositionedToken>.Index,
        in tokens: ArraySlice<SQLPositionedToken>
    ) -> ArraySlice<SQLPositionedToken>.Index? {
        var depth = 0
        var current = tokens.index(after: index)

        while current < tokens.endIndex {
            let token = tokens[current].token

            switch token {
            case .symbol("("):
                if depth == 0 {
                    return current
                }
                depth += 1
            case .symbol(")"):
                depth = max(0, depth - 1)
            case .comment:
                break
            default:
                if depth == 0 {
                    return current
                }
            }

            current = tokens.index(after: current)
        }

        return nil
    }

    private static func isKeyword(_ keyword: StaticString, _ token: SQLToken) -> Bool {
        guard case .word(let value) = token else { return false }
        return SQLFormatter.asciiEqualsUpper(value, keyword)
    }

    private static func isStatementKeyword(_ value: String) -> Bool {
        switch value.utf8.count {
        case 4:
            return SQLFormatter.asciiEqualsUpper(value, "WITH") || SQLFormatter.asciiEqualsUpper(value, "DROP")
        case 5:
            return SQLFormatter.asciiEqualsUpper(value, "ALTER")
                || SQLFormatter.asciiEqualsUpper(value, "MERGE")
                || SQLFormatter.asciiEqualsUpper(value, "BEGIN")
        case 6:
            return SQLFormatter.asciiEqualsUpper(value, "SELECT")
                || SQLFormatter.asciiEqualsUpper(value, "INSERT")
                || SQLFormatter.asciiEqualsUpper(value, "UPDATE")
                || SQLFormatter.asciiEqualsUpper(value, "DELETE")
                || SQLFormatter.asciiEqualsUpper(value, "CREATE")
                || SQLFormatter.asciiEqualsUpper(value, "COMMIT")
        case 7:
            return SQLFormatter.asciiEqualsUpper(value, "EXPLAIN")
        case 8:
            return SQLFormatter.asciiEqualsUpper(value, "TRUNCATE")
                || SQLFormatter.asciiEqualsUpper(value, "ROLLBACK")
        default:
            return false
        }
    }

    private static func isClauseBoundary(_ token: SQLToken) -> Bool {
        switch token {
        case .symbol(";"):
            return true
        case .word(let value):
            switch value.utf8.count {
            case 4:
                return SQLFormatter.asciiEqualsUpper(value, "FROM")
            case 5:
                return SQLFormatter.asciiEqualsUpper(value, "WHERE")
                    || SQLFormatter.asciiEqualsUpper(value, "GROUP")
                    || SQLFormatter.asciiEqualsUpper(value, "ORDER")
                    || SQLFormatter.asciiEqualsUpper(value, "LIMIT")
                    || SQLFormatter.asciiEqualsUpper(value, "UNION")
            case 6:
                return SQLFormatter.asciiEqualsUpper(value, "HAVING")
                    || SQLFormatter.asciiEqualsUpper(value, "OFFSET")
                    || SQLFormatter.asciiEqualsUpper(value, "EXCEPT")
            case 9:
                return SQLFormatter.asciiEqualsUpper(value, "INTERSECT")
            default:
                return false
            }
        default:
            return false
        }
    }

    static func diagnostic(
        input: String,
        sourceByteOffset: Int,
        message: String,
        suggestion: String?
    ) -> FormatDiagnostic {
        let clamped = min(max(0, sourceByteOffset), input.utf8.count)
        let idx = input.utf8.index(input.utf8.startIndex, offsetBy: clamped)
        return diagnostic(input: input, sourceIndex: idx, message: message, suggestion: suggestion)
    }

    static func diagnostic(
        input: String,
        sourceIndex: String.Index,
        message: String,
        suggestion: String?
    ) -> FormatDiagnostic {
        FormatDiagnostic(
            formatName: "SQL",
            message: message,
            input: input,
            index: sourceIndex,
            suggestion: suggestion
        )
    }

    private static func standaloneClauseDiagnostic(in tokens: [SQLPositionedToken], input: String) -> FormatDiagnostic? {
        let slice = tokens[tokens.startIndex..<tokens.endIndex]
        guard let firstIndex = nextSignificantTopLevelIndex(before: slice.endIndex, in: slice, startingAt: slice.startIndex) else {
            return nil
        }

        if isKeyword("ORDER", slice[firstIndex].token),
           let byIndex = nextSignificantTopLevelIndex(after: firstIndex, in: slice),
           isKeyword("BY", slice[byIndex].token) {
            return diagnostic(
                input: input,
                sourceByteOffset: slice[firstIndex].sourceByteOffset,
                message: "ORDER BY 前缺少可排序的查询语句，且没有提供排序表达式",
                suggestion: "先写 SELECT ... FROM ... 查询语句，再在 ORDER BY 后补上列名或排序表达式。"
            )
        }

        return nil
    }

    private static func nextSignificantTopLevelIndex(
        before endIndex: ArraySlice<SQLPositionedToken>.Index,
        in tokens: ArraySlice<SQLPositionedToken>,
        startingAt startIndex: ArraySlice<SQLPositionedToken>.Index
    ) -> ArraySlice<SQLPositionedToken>.Index? {
        var depth = 0
        var current = startIndex

        while current < endIndex {
            let token = tokens[current].token

            switch token {
            case .symbol("("):
                depth += 1
            case .symbol(")"):
                depth = max(0, depth - 1)
            case .comment:
                break
            default:
                if depth == 0 {
                    return current
                }
            }

            current = tokens.index(after: current)
        }

        return nil
    }

    private static func firstNonWhitespaceIndex(in input: String) -> String.Index {
        input.unicodeScalars.firstIndex(where: { !Character($0).isWhitespace }) ?? input.startIndex
    }
}
