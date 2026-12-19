import Foundation

enum SQLToken: Equatable {
    case word(String)
    case number(String)
    case stringLiteral(String)
    case comment(String)
    case symbol(String)

    var rawValue: String {
        switch self {
        case .word(let value), .number(let value), .stringLiteral(let value), .comment(let value), .symbol(let value):
            return value
        }
    }
}

struct SQLPositionedToken: Equatable {
    let token: SQLToken
    let sourceIndex: String.Index
}

struct SQLLexer {
    private let input: String
    private let characters: [Unicode.Scalar]
    private var index = 0
    private var stringIndex: String.Index
    private var cancellationSteps = 0

    init(_ input: String) {
        self.input = input
        self.characters = Array(input.unicodeScalars)
        self.stringIndex = input.startIndex
    }

    mutating func tokenizeWithPositions() throws -> [SQLPositionedToken] {
        var tokens: [SQLPositionedToken] = []
        tokens.reserveCapacity(max(16, characters.count / 5))
        try StructuredTextExecution.checkCancellation()

        while let character = peek() {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let startIndex = stringIndex

            if isWhitespaceScalar(character) {
                try advance()
                while let ws = peek(), isWhitespaceScalar(ws) {
                    try advance()
                }
            } else if character == "'" || character == "\"" || character == "`" {
                let usesBackslashEscapes = character != "'" || !followsUnicodeEscapeKeyword(tokens)
                let literal = try readQuoted(until: character, usesBackslashEscapes: usesBackslashEscapes)
                tokens.append(SQLPositionedToken(token: .stringLiteral(literal), sourceIndex: startIndex))
            } else if character == "$", try startsDollarQuotedLiteral() {
                throw SQLFormatting.ValidationError.unsupportedDialectLiteral(
                    SQLFormatting.diagnostic(
                        input: input,
                        sourceIndex: startIndex,
                        message: "暂不支持 PostgreSQL dollar-quoted 字符串",
                        suggestion: "改用普通单引号字符串后再格式化；本工具暂不解析 $$...$$ 或 $tag$...$tag$ 形式的字符串。"
                    )
                )
            } else if startsPositionalParameter() {
                tokens.append(SQLPositionedToken(token: .word(try readPositionalParameter()), sourceIndex: startIndex))
            } else if startsNamedParameter() {
                tokens.append(SQLPositionedToken(token: .word(try readNamedParameter()), sourceIndex: startIndex))
            } else if character == "[" {
                tokens.append(SQLPositionedToken(token: .stringLiteral(try readBracketIdentifier()), sourceIndex: startIndex))
            } else if character == "-", peek(offset: 1) == "-" {
                tokens.append(SQLPositionedToken(token: .comment(try readLineComment()), sourceIndex: startIndex))
            } else if character == "/", peek(offset: 1) == "*" {
                tokens.append(SQLPositionedToken(token: .comment(try readBlockComment()), sourceIndex: startIndex))
            } else if let (length, quote) = quotedLiteralPrefix() {
                try advance(length)
                let prefix = String(input.unicodeScalars[startIndex..<stringIndex])
                let literal = try readQuoted(until: quote, usesBackslashEscapes: length == 1)
                tokens.append(SQLPositionedToken(token: .stringLiteral(prefix + literal), sourceIndex: startIndex))
            } else if isLetterScalar(character) || character == "_" || startsAtPrefixedWord() {
                tokens.append(SQLPositionedToken(token: .word(try readWord()), sourceIndex: startIndex))
            } else if isASCIIDigit(character) {
                tokens.append(SQLPositionedToken(token: .number(try readNumber()), sourceIndex: startIndex))
            } else {
                tokens.append(SQLPositionedToken(token: .symbol(try readSymbol()), sourceIndex: startIndex))
            }
        }

        try StructuredTextExecution.checkCancellation()
        return tokens
    }

    @inline(__always)
    private func isWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return v == 0x20 || (v >= 0x09 && v <= 0x0D)
        }
        return Character(scalar).isWhitespace
    }

    @inline(__always)
    private func isNewlineScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return v >= 0x0A && v <= 0x0D
        }
        return Character(scalar).isNewline
    }

    @inline(__always)
    private func isLetterScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A)
        }
        return Character(scalar).isLetter
    }

    @inline(__always)
    private func isASCIIHexScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }

    private func startsDollarQuotedLiteral() throws -> Bool {
        guard peek() == "$" else { return false }

        if peek(offset: 1) == "$" {
            return true
        }

        guard let firstTagCharacter = peek(offset: 1),
              isDollarQuoteTagStart(firstTagCharacter) else {
            return false
        }

        var cursor = 2
        while let character = peek(offset: cursor), isDollarQuoteTagContinuation(character) {
            try StructuredTextExecution.checkpoint(cursor)
            cursor += 1
        }

        return peek(offset: cursor) == "$"
    }

    private func isDollarQuoteTagStart(_ character: Unicode.Scalar) -> Bool {
        Character(character).isLetter || character == "_"
    }

    private static let cachedNonBaseCharacters = CharacterSet.nonBaseCharacters

    private func isDollarQuoteTagContinuation(_ character: Unicode.Scalar) -> Bool {
        let v = character.value
        if v < 0x80 {
            return (v >= 0x61 && v <= 0x7A)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F
        }
        let value = Character(character)
        return value.isLetter || value.isNumber || Self.cachedNonBaseCharacters.contains(character)
    }

    private func startsAtPrefixedWord() -> Bool {
        guard peek() == "@", let next = peek(offset: 1) else { return false }
        return Character(next).isLetter || Character(next).isNumber || next == "_" || next == "@"
    }

    private func startsPositionalParameter() -> Bool {
        guard peek() == "$", let next = peek(offset: 1) else { return false }
        return isASCIIDigit(next)
    }

    private func startsNamedParameter() -> Bool {
        guard peek() == ":", let next = peek(offset: 1) else { return false }
        return isASCIIIdentifierStart(next)
    }

    private func quotedLiteralPrefix() -> (length: Int, quote: Unicode.Scalar)? {
        if peek(offset: 1) == "'" {
            switch peek() {
            case "b", "B", "n", "N", "x", "X", "e", "E": return (1, "'")
            default: break
            }
        }
        if (peek() == "u" || peek() == "U"), peek(offset: 1) == "&",
           let quote = peek(offset: 2), quote == "'" || quote == "\"" {
            return (2, quote)
        }
        return nil
    }

    private func peek(offset: Int = 0) -> Unicode.Scalar? {
        let position = index + offset
        guard characters.indices.contains(position) else { return nil }
        return characters[position]
    }

    private mutating func advance(_ amount: Int = 1) throws {
        try StructuredTextExecution.checkpoint(cancellationSteps)
        cancellationSteps &+= 1
        index += amount
        stringIndex = input.unicodeScalars.index(stringIndex, offsetBy: amount)
    }

    private func followsUnicodeEscapeKeyword(_ tokens: [SQLPositionedToken]) -> Bool {
        var significant = tokens.reversed().lazy.map(\.token).filter { token in
            if case .comment = token { return false }
            return true
        }.makeIterator()
        guard case .word(let keyword) = significant.next(), keyword.uppercased() == "UESCAPE",
              case .stringLiteral(let literal) = significant.next() else { return false }
        return literal.hasPrefix("U&") || literal.hasPrefix("u&")
    }

    private mutating func readQuoted(until quote: Unicode.Scalar, usesBackslashEscapes: Bool) throws -> String {
        var startIndex = stringIndex
        let literalStart = stringIndex
        try advance()

        while let character = peek() {
            try advance()

            if character == quote {
                if peek() == quote {
                    try advance()
                    continue
                }
                if quote == "'", let nextQuote = try continuedStringOffset() {
                    var value = String(input.unicodeScalars[literalStart..<stringIndex])
                    try advance(nextQuote + 1)
                    startIndex = input.unicodeScalars.index(before: stringIndex)
                    // 仅跨行单引号续接场景回退逐段拼装，常规单段字符串直接零拷贝切片。
                    value.append("\n'")
                    return try finishContinuedQuoted(
                        assembled: value,
                        lastQuoteStart: startIndex,
                        usesBackslashEscapes: usesBackslashEscapes
                    )
                }
                return String(input.unicodeScalars[literalStart..<stringIndex])
            }

            if usesBackslashEscapes, character == "\\", peek() != nil {
                try advance()
            }
        }

        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: startIndex,
                message: "字符串字面量没有闭合",
                suggestion: "补上结尾的 \(quote)，或检查字符串内部的转义和引号。"
            )
        )
    }

    private mutating func finishContinuedQuoted(
        assembled initial: String,
        lastQuoteStart: String.Index,
        usesBackslashEscapes: Bool
    ) throws -> String {
        var startIndex = lastQuoteStart
        var value = initial
        var segmentStart = stringIndex

        while let character = peek() {
            try advance()

            if character == "'" {
                if peek() == "'" {
                    try advance()
                    continue
                }
                if let nextQuote = try continuedStringOffset() {
                    value += String(input.unicodeScalars[segmentStart..<stringIndex])
                    try advance(nextQuote + 1)
                    startIndex = input.unicodeScalars.index(before: stringIndex)
                    value.append("\n'")
                    segmentStart = stringIndex
                    continue
                }
                value += String(input.unicodeScalars[segmentStart..<stringIndex])
                return value
            }

            if usesBackslashEscapes, character == "\\", peek() != nil {
                try advance()
            }
        }

        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: startIndex,
                message: "字符串字面量没有闭合",
                suggestion: "补上结尾的 '，或检查字符串内部的转义和引号。"
            )
        )
    }

    private func continuedStringOffset() throws -> Int? {
        var offset = 0
        var containsLineBreak = false
        while let scalar = peek(offset: offset), isWhitespaceScalar(scalar) {
            try StructuredTextExecution.checkpoint(offset)
            containsLineBreak = containsLineBreak || scalar == "\n" || scalar == "\r"
            offset += 1
        }
        // PostgreSQL and standard SQL concatenate single-quoted literals
        // separated by whitespace containing a newline.
        return containsLineBreak && peek(offset: offset) == "'" ? offset : nil
    }

    private mutating func readBracketIdentifier() throws -> String {
        let startIndex = stringIndex
        try advance()

        while let character = peek() {
            try advance()

            if character == "]" {
                if peek() == "]" {
                    try advance()
                    continue
                }
                return String(input.unicodeScalars[startIndex..<stringIndex])
            }
        }

        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: startIndex,
                message: "方括号标识符没有闭合",
                suggestion: "补上 ]，或改用普通标识符。"
            )
        )
    }

    private mutating func readLineComment() throws -> String {
        let startIndex = stringIndex
        while let character = peek(), !isNewlineScalar(character) {
            try advance()
        }
        return String(input.unicodeScalars[startIndex..<stringIndex])
    }

    private mutating func readBlockComment() throws -> String {
        let startIndex = stringIndex
        try advance(2)

        while let character = peek() {
            if character == "*", peek(offset: 1) == "/" {
                try advance(2)
                return String(input.unicodeScalars[startIndex..<stringIndex])
            }
            try advance()
        }

        throw SQLFormatting.ValidationError.unterminatedBlockComment(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: startIndex,
                message: "块注释没有闭合",
                suggestion: "补上 */，或删除未完成的块注释。"
            )
        )
    }

    private mutating func readWord() throws -> String {
        let startIndex = stringIndex
        while let character = peek(), isWordContinuation(character) {
            try advance()
        }
        return String(input.unicodeScalars[startIndex..<stringIndex])
    }

    private func isWordContinuation(_ character: Unicode.Scalar) -> Bool {
        let v = character.value
        if v < 0x80 {
            if (v >= 0x61 && v <= 0x7A)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F || v == 0x24 || v == 0x40 {
                return true
            }
            return stringIndex.samePosition(in: input) == nil
        }
        let value = Character(character)
        return value.isLetter || value.isNumber || Self.cachedNonBaseCharacters.contains(character)
            || stringIndex.samePosition(in: input) == nil
    }

    private mutating func readPositionalParameter() throws -> String {
        let startIndex = stringIndex
        try advance()
        while let character = peek(), isASCIIDigit(character) {
            try advance()
        }
        return String(input.unicodeScalars[startIndex..<stringIndex])
    }

    private mutating func readNamedParameter() throws -> String {
        let startIndex = stringIndex
        try advance()
        while let character = peek(), isASCIIIdentifierContinuation(character) {
            try advance()
        }
        return String(input.unicodeScalars[startIndex..<stringIndex])
    }

    private mutating func readNumber() throws -> String {
        let startIndex = stringIndex

        if peek() == "0",
           let marker = peek(offset: 1), marker == "x" || marker == "X",
           let firstDigit = peek(offset: 2), isASCIIHexScalar(firstDigit) {
            try advance(2)
            while let character = peek(), isASCIIHexScalar(character) {
                try advance()
            }
            return String(input.unicodeScalars[startIndex..<stringIndex])
        }

        while let character = peek(), isASCIIDigit(character) || character == "." {
            try advance()
        }

        if let exponent = peek(), exponent == "e" || exponent == "E",
           hasValidExponent(at: index) {
            try advance()
            if let sign = peek(), sign == "+" || sign == "-" {
                try advance()
            }
            while let character = peek(), isASCIIDigit(character) {
                try advance()
            }
        }

        return String(input.unicodeScalars[startIndex..<stringIndex])
    }

    private func hasValidExponent(at exponentIndex: Int) -> Bool {
        var cursor = exponentIndex + 1
        if let sign = character(at: cursor), sign == "+" || sign == "-" {
            cursor += 1
        }
        guard let digit = character(at: cursor) else { return false }
        return isASCIIDigit(digit)
    }

    private func character(at position: Int) -> Unicode.Scalar? {
        guard characters.indices.contains(position) else { return nil }
        return characters[position]
    }

    private func isASCIIDigit(_ character: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(character)
    }

    private func isASCIIIdentifierStart(_ character: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(character)
            || ("A"..."Z").contains(character)
            || character == "_"
    }

    private func isASCIIIdentifierContinuation(_ character: Unicode.Scalar) -> Bool {
        isASCIIIdentifierStart(character) || isASCIIDigit(character)
    }

    private mutating func readSymbol() throws -> String {
        if let first = peek() {
            let f = first.value
            if let second = peek(offset: 1) {
                let s = second.value
                if let third = peek(offset: 2) {
                    let t = third.value
                    if f == 0x2D && s == 0x3E && t == 0x3E { // ->>
                        try advance(3)
                        return "->>"
                    }
                    if f == 0x23 && s == 0x3E && t == 0x3E { // #>>
                        try advance(3)
                        return "#>>"
                    }
                }
                let twoChar: String? = switch (f, s) {
                case (0x3C, 0x3D): "<="
                case (0x3E, 0x3D): ">="
                case (0x3C, 0x3E): "<>"
                case (0x21, 0x3D): "!="
                case (0x7C, 0x7C): "||"
                case (0x3A, 0x3A): "::"
                case (0x2D, 0x3E): "->"
                case (0x3D, 0x3E): "=>"
                case (0x40, 0x3E): "@>"
                case (0x3C, 0x40): "<@"
                case (0x23, 0x3E): "#>"
                case (0x3F, 0x26): "?&"
                case (0x3F, 0x7C): "?|"
                case (0x26, 0x26): "&&"
                case (0x3C, 0x3C): "<<"
                case (0x3E, 0x3E): ">>"
                default: nil
                }
                if let twoChar {
                    try advance(2)
                    return twoChar
                }
            }
            // 仅当后续标量不存在或同为 ASCII（不可能形成组合标记或 Keycap Emoji 扩展字素簇）
            // 时走单标量快路径，避免劈裂 "=\u{0338}" 或 "#️⃣"。
            if f < 0x80, (peek(offset: 1).map { $0.value < 0x80 } ?? true) {
                try advance(1)
                return String(first)
            }
        }

        let value = String(input[stringIndex...].first ?? " ")
        try advance(value.unicodeScalars.count)
        return value
    }
}
