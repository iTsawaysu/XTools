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
    let sourceByteOffset: Int
}

struct SQLLexer {
    private let input: String
    private let bytes: [UInt8]
    private var pos = 0
    private var trackedIndex: String.Index
    private var trackedOffset = 0
    private var cancellationSteps = 0

    private static let cachedNonBaseCharacters = CharacterSet.nonBaseCharacters

    init(_ input: String) {
        self.input = input
        self.bytes = Array(input.utf8)
        self.trackedIndex = input.utf8.startIndex
    }

    @inline(__always)
    private mutating func stringIndex(at byteOffset: Int) -> String.Index {
        if byteOffset == trackedOffset { return trackedIndex }
        let delta = byteOffset - trackedOffset
        trackedIndex = input.utf8.index(trackedIndex, offsetBy: delta)
        trackedOffset = byteOffset
        return trackedIndex
    }

    @inline(__always)
    private func readOnlyStringIndex(at byteOffset: Int) -> String.Index {
        if byteOffset == trackedOffset { return trackedIndex }
        return input.utf8.index(trackedIndex, offsetBy: byteOffset - trackedOffset)
    }

    @inline(__always)
    private func sliceString(_ start: Int, _ end: Int) -> String {
        String(decoding: bytes[start..<end], as: UTF8.self)
    }

    @inline(__always)
    private func peekByte(offset: Int = 0) -> UInt8? {
        let p = pos + offset
        return p < bytes.count ? bytes[p] : nil
    }

    private func decodeScalar(at byteOffset: Int) -> (scalar: Unicode.Scalar, length: Int)? {
        guard byteOffset < bytes.count else { return nil }
        let b0 = bytes[byteOffset]
        if b0 < 0x80 {
            return (Unicode.Scalar(b0), 1)
        }
        let idx = readOnlyStringIndex(at: byteOffset)
        let scalar = input.unicodeScalars[idx]
        let nextIdx = input.unicodeScalars.index(after: idx)
        let len = input.utf8.distance(from: idx, to: nextIdx)
        return (scalar, len)
    }

    mutating func tokenizeWithPositions() throws -> [SQLPositionedToken] {
        var tokens: [SQLPositionedToken] = []
        tokens.reserveCapacity(max(16, bytes.count / 5))
        try StructuredTextExecution.checkCancellation()

        let count = bytes.count
        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let startPos = pos
            let b = bytes[pos]

            if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                pos += 1
                while pos < count && (bytes[pos] == 0x20 || (bytes[pos] >= 0x09 && bytes[pos] <= 0x0D)) {
                    pos += 1
                }
                continue
            }

            if b >= 0x80, let (scalar, len) = decodeScalar(at: pos), Character(scalar).isWhitespace {
                pos += len
                while pos < count {
                    let nb = bytes[pos]
                    if nb == 0x20 || (nb >= 0x09 && nb <= 0x0D) {
                        pos += 1
                    } else if nb >= 0x80, let (ns, nl) = decodeScalar(at: pos), Character(ns).isWhitespace {
                        pos += nl
                    } else {
                        break
                    }
                }
                continue
            }

            if b == 0x27 || b == 0x22 || b == 0x60 {
                let usesBackslashEscapes = b != 0x27 || !followsUnicodeEscapeKeyword(tokens)
                let literal = try readQuoted(until: b, usesBackslashEscapes: usesBackslashEscapes)
                tokens.append(SQLPositionedToken(token: .stringLiteral(literal), sourceByteOffset: startPos))
            } else if b == 0x24, try startsDollarQuotedLiteral() {
                throw SQLFormatting.ValidationError.unsupportedDialectLiteral(
                    SQLFormatting.diagnostic(
                        input: input,
                        sourceIndex: stringIndex(at: startPos),
                        message: "暂不支持 PostgreSQL dollar-quoted 字符串",
                        suggestion: "改用普通单引号字符串后再格式化；本工具暂不解析 $$...$$ 或 $tag$...$tag$ 形式的字符串。"
                    )
                )
            } else if b == 0x24, let next = peekByte(offset: 1), isASCIIDigit(next) {
                pos += 2
                while pos < count && isASCIIDigit(bytes[pos]) { pos += 1 }
                tokens.append(SQLPositionedToken(token: .word(sliceString(startPos, pos)), sourceByteOffset: startPos))
            } else if b == 0x3A, let next = peekByte(offset: 1), isASCIIIdentStart(next) {
                pos += 2
                while pos < count && isASCIIIdentCont(bytes[pos]) { pos += 1 }
                tokens.append(SQLPositionedToken(token: .word(sliceString(startPos, pos)), sourceByteOffset: startPos))
            } else if b == 0x5B {
                tokens.append(SQLPositionedToken(token: .stringLiteral(try readBracketIdentifier()), sourceByteOffset: startPos))
            } else if b == 0x2D, peekByte(offset: 1) == 0x2D {
                tokens.append(SQLPositionedToken(token: .comment(try readLineComment()), sourceByteOffset: startPos))
            } else if b == 0x2F, peekByte(offset: 1) == 0x2A {
                tokens.append(SQLPositionedToken(token: .comment(try readBlockComment()), sourceByteOffset: startPos))
            } else if let (prefixLen, quote) = quotedLiteralPrefix() {
                pos += prefixLen
                let prefix = sliceString(startPos, pos)
                let literal = try readQuoted(until: quote, usesBackslashEscapes: prefixLen == 1)
                tokens.append(SQLPositionedToken(token: .stringLiteral(prefix + literal), sourceByteOffset: startPos))
            } else if isASCIIAlpha(b) || b == 0x5F || startsAtPrefixedWord()
                        || (b >= 0x80 && decodeScalar(at: pos).map({ Character($0.scalar).isLetter }) == true) {
                tokens.append(SQLPositionedToken(token: .word(try readWord()), sourceByteOffset: startPos))
            } else if isASCIIDigit(b) {
                tokens.append(SQLPositionedToken(token: .number(try readNumber()), sourceByteOffset: startPos))
            } else {
                tokens.append(SQLPositionedToken(token: .symbol(try readSymbol()), sourceByteOffset: startPos))
            }
        }

        try StructuredTextExecution.checkCancellation()
        return tokens
    }

    @inline(__always)
    private func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A)
    }

    @inline(__always)
    private func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private func isASCIIHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    @inline(__always)
    private func isASCIIIdentStart(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || b == 0x5F
    }

    @inline(__always)
    private func isASCIIIdentCont(_ b: UInt8) -> Bool {
        isASCIIIdentStart(b) || isASCIIDigit(b)
    }

    private func startsDollarQuotedLiteral() throws -> Bool {
        guard peekByte(offset: 0) == 0x24 else { return false }
        guard let second = peekByte(offset: 1) else { return false }
        if second == 0x24 { return true }
        var cursor = pos + 1
        if second < 0x80 {
            guard isASCIIAlpha(second) || second == 0x5F else { return false }
            cursor += 1
        } else {
            guard let (sc, len) = decodeScalar(at: cursor), Character(sc).isLetter else { return false }
            cursor += len
        }
        var steps = 0
        while cursor < bytes.count {
            try StructuredTextExecution.checkpoint(steps)
            steps += 1
            let c = bytes[cursor]
            if c == 0x24 { return true }
            if c < 0x80 {
                guard isASCIIIdentCont(c) else { return false }
                cursor += 1
            } else if let (sc, len) = decodeScalar(at: cursor) {
                let ch = Character(sc)
                guard ch.isLetter || ch.isNumber || Self.cachedNonBaseCharacters.contains(sc) else { return false }
                cursor += len
            } else {
                return false
            }
        }
        return false
    }

    private func startsAtPrefixedWord() -> Bool {
        guard bytes[pos] == 0x40, let next = peekByte(offset: 1) else { return false }
        if next < 0x80 {
            return isASCIIAlpha(next) || isASCIIDigit(next) || next == 0x5F || next == 0x40
        }
        guard let (sc, _) = decodeScalar(at: pos + 1) else { return false }
        let ch = Character(sc)
        return ch.isLetter || ch.isNumber
    }

    private func quotedLiteralPrefix() -> (Int, UInt8)? {
        let b = bytes[pos]
        if peekByte(offset: 1) == 0x27 {
            switch b {
            case 0x62, 0x42, 0x6E, 0x4E, 0x78, 0x58, 0x65, 0x45:
                return (1, 0x27)
            default:
                break
            }
        }
        if (b == 0x75 || b == 0x55), peekByte(offset: 1) == 0x26,
           let q = peekByte(offset: 2), q == 0x27 || q == 0x22 {
            return (2, q)
        }
        return nil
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

    private mutating func readQuoted(until quote: UInt8, usesBackslashEscapes: Bool) throws -> String {
        let literalStart = pos
        var lastQuotePos = pos
        let count = bytes.count
        pos += 1

        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let b = bytes[pos]
            pos += 1

            if b == quote {
                if pos < count && bytes[pos] == quote {
                    pos += 1
                    continue
                }
                if quote == 0x27, let nextQuotePos = try continuedStringQuotePos() {
                    var assembled = sliceString(literalStart, pos)
                    lastQuotePos = nextQuotePos
                    pos = nextQuotePos + 1
                    assembled.append("\n'")
                    return try finishContinuedQuoted(
                        assembled: assembled,
                        lastQuotePos: lastQuotePos,
                        usesBackslashEscapes: usesBackslashEscapes
                    )
                }
                return sliceString(literalStart, pos)
            }

            if usesBackslashEscapes && b == 0x5C && pos < count {
                if bytes[pos] < 0x80 {
                    pos += 1
                } else if let (_, len) = decodeScalar(at: pos) {
                    pos += len
                }
            }
        }

        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: stringIndex(at: lastQuotePos),
                message: "字符串字面量没有闭合",
                suggestion: "补上结尾的 \(Unicode.Scalar(quote))，或检查字符串内部的转义和引号。"
            )
        )
    }

    private mutating func finishContinuedQuoted(
        assembled initial: String,
        lastQuotePos initialQuotePos: Int,
        usesBackslashEscapes: Bool
    ) throws -> String {
        var lastQuotePos = initialQuotePos
        var value = initial
        var segStart = pos
        let count = bytes.count

        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let b = bytes[pos]
            pos += 1

            if b == 0x27 {
                if pos < count && bytes[pos] == 0x27 {
                    pos += 1
                    continue
                }
                if let nextQuotePos = try continuedStringQuotePos() {
                    value += sliceString(segStart, pos)
                    lastQuotePos = nextQuotePos
                    pos = nextQuotePos + 1
                    value.append("\n'")
                    segStart = pos
                    continue
                }
                value += sliceString(segStart, pos)
                return value
            }

            if usesBackslashEscapes && b == 0x5C && pos < count {
                if bytes[pos] < 0x80 {
                    pos += 1
                } else if let (_, len) = decodeScalar(at: pos) {
                    pos += len
                }
            }
        }

        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: stringIndex(at: lastQuotePos),
                message: "字符串字面量没有闭合",
                suggestion: "补上结尾的 '，或检查字符串内部的转义和引号。"
            )
        )
    }

    private func continuedStringQuotePos() throws -> Int? {
        var cursor = pos
        var containsLineBreak = false
        var steps = 0
        let count = bytes.count
        while cursor < count {
            try StructuredTextExecution.checkpoint(steps)
            steps += 1
            let b = bytes[cursor]
            if b == 0x20 || b == 0x09 || b == 0x0B || b == 0x0C {
                cursor += 1
            } else if b == 0x0A || b == 0x0D {
                containsLineBreak = true
                cursor += 1
            } else if b >= 0x80, let (sc, len) = decodeScalar(at: cursor), Character(sc).isWhitespace {
                cursor += len
            } else {
                break
            }
        }
        return (containsLineBreak && cursor < count && bytes[cursor] == 0x27) ? cursor : nil
    }

    private mutating func readBracketIdentifier() throws -> String {
        let startPos = pos
        let count = bytes.count
        pos += 1
        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let b = bytes[pos]
            pos += 1
            if b == 0x5D {
                if pos < count && bytes[pos] == 0x5D {
                    pos += 1
                    continue
                }
                return sliceString(startPos, pos)
            }
        }
        throw SQLFormatting.ValidationError.unterminatedString(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: stringIndex(at: startPos),
                message: "方括号标识符没有闭合",
                suggestion: "补上 ]，或改用普通标识符。"
            )
        )
    }

    private mutating func readLineComment() throws -> String {
        let startPos = pos
        let count = bytes.count
        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let b = bytes[pos]
            if b >= 0x0A && b <= 0x0D { break }
            if b < 0x80 {
                pos += 1
            } else if let (sc, len) = decodeScalar(at: pos) {
                if Character(sc).isNewline { break }
                pos += len
            } else {
                pos += 1
            }
        }
        return sliceString(startPos, pos)
    }

    private mutating func readBlockComment() throws -> String {
        let startPos = pos
        let count = bytes.count
        pos += 2
        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            if bytes[pos] == 0x2A, pos + 1 < count, bytes[pos + 1] == 0x2F {
                pos += 2
                return sliceString(startPos, pos)
            }
            pos += 1
        }
        throw SQLFormatting.ValidationError.unterminatedBlockComment(
            SQLFormatting.diagnostic(
                input: input,
                sourceIndex: stringIndex(at: startPos),
                message: "块注释没有闭合",
                suggestion: "补上 */，或删除未完成的块注释。"
            )
        )
    }

    private mutating func readWord() throws -> String {
        let startPos = pos
        let count = bytes.count
        while pos < count {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            let b = bytes[pos]
            if b < 0x80 {
                if isASCIIAlpha(b) || isASCIIDigit(b) || b == 0x5F || b == 0x24 || b == 0x40 {
                    pos += 1
                    continue
                }
                if pos > startPos, bytes[pos - 1] >= 0x80,
                   stringIndex(at: pos).samePosition(in: input) == nil {
                    pos += 1
                    continue
                }
                break
            }
            if let (sc, len) = decodeScalar(at: pos) {
                let ch = Character(sc)
                if ch.isLetter || ch.isNumber || Self.cachedNonBaseCharacters.contains(sc)
                    || stringIndex(at: pos).samePosition(in: input) == nil {
                    pos += len
                    continue
                }
            }
            break
        }
        return sliceString(startPos, pos)
    }

    private mutating func readNumber() throws -> String {
        let startPos = pos
        let count = bytes.count
        if bytes[pos] == 0x30,
           let m = peekByte(offset: 1), m == 0x78 || m == 0x58,
           let d = peekByte(offset: 2), isASCIIHex(d) {
            pos += 2
            while pos < count && isASCIIHex(bytes[pos]) {
                try StructuredTextExecution.checkpoint(cancellationSteps)
                cancellationSteps &+= 1
                pos += 1
            }
            return sliceString(startPos, pos)
        }

        while pos < count && (isASCIIDigit(bytes[pos]) || bytes[pos] == 0x2E) {
            try StructuredTextExecution.checkpoint(cancellationSteps)
            cancellationSteps &+= 1
            pos += 1
        }

        if pos < count && (bytes[pos] == 0x65 || bytes[pos] == 0x45) {
            var expCursor = pos + 1
            if expCursor < count && (bytes[expCursor] == 0x2B || bytes[expCursor] == 0x2D) {
                expCursor += 1
            }
            if expCursor < count && isASCIIDigit(bytes[expCursor]) {
                pos = expCursor + 1
                while pos < count && isASCIIDigit(bytes[pos]) {
                    try StructuredTextExecution.checkpoint(cancellationSteps)
                    cancellationSteps &+= 1
                    pos += 1
                }
            }
        }
        return sliceString(startPos, pos)
    }

    private mutating func readSymbol() throws -> String {
        let f = bytes[pos]
        if let s = peekByte(offset: 1) {
            if let t = peekByte(offset: 2) {
                if f == 0x2D && s == 0x3E && t == 0x3E {
                    pos += 3
                    return "->>"
                }
                if f == 0x23 && s == 0x3E && t == 0x3E {
                    pos += 3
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
                pos += 2
                return twoChar
            }
        }
        if f < 0x80, (peekByte(offset: 1).map { $0 < 0x80 } ?? true) {
            pos += 1
            switch f {
            case 0x28: return "("
            case 0x29: return ")"
            case 0x2C: return ","
            case 0x3B: return ";"
            case 0x2E: return "."
            case 0x3D: return "="
            case 0x2B: return "+"
            case 0x2D: return "-"
            case 0x2A: return "*"
            case 0x2F: return "/"
            case 0x3C: return "<"
            case 0x3E: return ">"
            default: return String(Unicode.Scalar(f))
            }
        }

        let idx = stringIndex(at: pos)
        let ch = input[idx]
        let nextIdx = input.index(after: idx)
        let byteLen = input.utf8.distance(from: idx, to: nextIdx)
        pos += byteLen
        return String(ch)
    }
}
