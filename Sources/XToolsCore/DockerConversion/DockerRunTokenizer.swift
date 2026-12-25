import Foundation

extension DockerRunToDockerComposeService {
    struct ShellToken {
        struct Evaluation {
            let offset: Int
            let currentDirectorySpelling: String?
        }

        let value: String
        let evaluations: [Evaluation]

        func resolvedValue(for field: String, droppingPrefix prefix: Int = 0) throws -> String {
            guard !evaluations.isEmpty else {
                if prefix == 0 { return value }
                return String(value.unicodeScalars.dropFirst(prefix))
            }
            let scalars = Array(value.unicodeScalars)
            var result = ""
            var cursor = prefix
            for evaluation in evaluations {
                guard evaluation.offset >= cursor,
                      let spelling = evaluation.currentDirectorySpelling else {
                    throw DockerRunToDockerComposeError.unresolvedShellExpression(field)
                }
                let start = evaluation.offset
                let end = start + spelling.unicodeScalars.count
                let before = String(String.UnicodeScalarView(scalars[prefix..<start]))
                let suffix = end < scalars.count ? scalars[end] : nil
                let isSourcePrefix = field == "--volume" && before.isEmpty
                    || field == "--mount" && ["source=", "src="].contains(
                        before.split(separator: ",", omittingEmptySubsequences: false).last
                            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    )
                guard isSourcePrefix, suffix == nil || suffix == "/" || suffix == ":" || suffix == "," else {
                    throw DockerRunToDockerComposeError.unresolvedShellExpression(field)
                }
                result += String(String.UnicodeScalarView(scalars[cursor..<start]))
                result += suffix == "/" ? "." : "./"
                cursor = end
            }
            result += String(String.UnicodeScalarView(scalars[cursor...]))
            return result
        }
    }

    static func tokenize(_ command: String, composeShellwords: Bool = false) throws -> [String] {
        try tokenizeWithOrigins(command, composeShellwords: composeShellwords).map(\.value)
    }

    static func tokenizeWithOrigins(_ command: String, composeShellwords: Bool = false) throws -> [ShellToken] {
        var mutable = command
        if let fastTokens = try mutable.withUTF8({ bytes -> [ShellToken]? in
            try tokenizeASCIIFast(bytes, composeShellwords: composeShellwords)
        }) {
            return fastTokens
        }

        var state = TokenizerState(chars: Array(command.unicodeScalars), composeShellwords: composeShellwords)

        while state.index < state.chars.count {
            let character = state.chars[state.index]

            if state.quote != nil {
                try consumeQuotedScalar(character, into: &state)
            } else if character == "\\" {
                try consumeUnquotedBackslash(character, into: &state)
            } else if character == "\"" || character == "'" {
                state.tokenStarted = true
                state.quote = character
                state.index += 1
            } else if isTokenSeparator(character, composeShellwords: state.composeShellwords) {
                state.finishStartedToken()
                state.index += 1
            } else {
                state.recordEvaluation()
                state.append(character)
                state.tokenStarted = true
                state.index += 1
            }
        }

        if state.quote != nil {
            throw DockerRunToDockerComposeError.unterminatedQuote
        }

        state.finishTrailingToken()

        return state.tokens
    }

    private struct TokenizerState {
        let chars: [Unicode.Scalar]
        let composeShellwords: Bool
        var tokens: [ShellToken] = []
        var current = ""
        var scalarCount = 0
        var evaluations: [ShellToken.Evaluation] = []
        var quote: Unicode.Scalar?
        var tokenStarted = false
        var index = 0

        mutating func append(_ scalar: Unicode.Scalar) {
            current.unicodeScalars.append(scalar)
            scalarCount += 1
        }

        mutating func recordEvaluation() {
            guard !composeShellwords, quote != "'" else { return }
            let scalar = chars[index]
            if scalar == "`" {
                evaluations.append(.init(offset: scalarCount, currentDirectorySpelling: nil))
                return
            }
            guard scalar == "$", index + 1 < chars.count else { return }
            let next = chars[index + 1]
            let startsName = isShellNameStart(next)
            let startsShellQuote = quote == nil && (next == "\"" || next == "'")
            guard startsName || startsShellQuote || "{($?!#@*-0123456789".unicodeScalars.contains(next) else { return }
            var spelling: String?
            for candidate in ["$(pwd)", "${PWD}", "$PWD"] {
                let expected = Array(candidate.unicodeScalars)
                guard chars[index...].starts(with: expected) else { continue }
                let end = index + expected.count
                if candidate == "$PWD", end < chars.count,
                   isShellNameStart(chars[end]) || ("0"..."9").contains(chars[end]) { continue }
                spelling = candidate
                break
            }
            evaluations.append(.init(offset: scalarCount, currentDirectorySpelling: spelling))
        }

        mutating func finishStartedToken() {
            guard tokenStarted else { return }
            tokens.append(ShellToken(value: current, evaluations: evaluations))
            current = ""
            scalarCount = 0
            evaluations = []
            tokenStarted = false
        }

        mutating func finishTrailingToken() {
            if tokenStarted {
                tokens.append(ShellToken(value: current, evaluations: evaluations))
            }
        }
    }

    private static func consumeQuotedScalar(_ character: Unicode.Scalar, into state: inout TokenizerState) throws {
        guard let activeQuote = state.quote else { return }
        if character == activeQuote {
            state.quote = nil
        } else if activeQuote == "\"", character == "\\" {
            let next = state.index + 1 < state.chars.count ? state.chars[state.index + 1] : nil
            if state.composeShellwords, let next {
                state.append(next)
                state.index += 2
                return
            }
            if let next, next == "$" || next == "`" || next == "\"" || next == "\\" {
                state.append(next)
                state.index += 2
                return
            }
            if next == "\n" {
                state.index += 2
                return
            }
            state.append(character)
        } else {
            state.recordEvaluation()
            state.append(character)
        }
        state.index += 1
    }

    private static func consumeUnquotedBackslash(_ character: Unicode.Scalar, into state: inout TokenizerState) throws {
        state.tokenStarted = true
        let next = state.index + 1 < state.chars.count ? state.chars[state.index + 1] : nil

        if state.composeShellwords {
            guard let next else { throw DockerRunToDockerComposeError.unterminatedQuote }
            state.append(next)
            state.index += 2
            return
        }

        if next == "\n" {
            state.index += 2
            return
        }
        if let next, next == "\"" || next == "'" || next == "\\" || next == "$" || next == "`" || Character(next).isWhitespace {
            state.append(next)
            state.index += 2
            return
        }
        state.append(character)
        state.index += 1
    }

    private static func isTokenSeparator(_ character: Unicode.Scalar, composeShellwords: Bool) -> Bool {
        composeShellwords
            ? (character == " " || character == "\t" || character == "\n" || character == "\r")
            : Character(character).isWhitespace
    }

    static func isShellNameStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    @inline(__always)
    private static func isASCIIShellNameStart(_ b: UInt8) -> Bool {
        b == 0x5F || (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A)
    }

    @inline(__always)
    private static func isASCIITokenSeparator(_ b: UInt8, composeShellwords: Bool) -> Bool {
        if composeShellwords {
            return b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
        }
        return b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    private static func tokenizeASCIIFast(
        _ bytes: UnsafeBufferPointer<UInt8>,
        composeShellwords: Bool
    ) throws -> [ShellToken]? {
        let count = bytes.count
        for i in 0..<count {
            if bytes[i] >= 0x80 { return nil }
        }

        var tokens: [ShellToken] = []
        tokens.reserveCapacity(16)
        var current: [UInt8] = []
        current.reserveCapacity(64)
        var evaluations: [ShellToken.Evaluation] = []
        var quote: UInt8 = 0
        var tokenStarted = false
        var index = 0

        @inline(__always)
        func recordASCIIEvaluation(_ b: UInt8) {
            guard !composeShellwords, quote != 0x27 else { return }
            if b == 0x60 {
                evaluations.append(.init(offset: current.count, currentDirectorySpelling: nil))
                return
            }
            guard b == 0x24, index + 1 < count else { return }
            let next = bytes[index + 1]
            let startsName = isASCIIShellNameStart(next)
            let startsShellQuote = quote == 0 && (next == 0x22 || next == 0x27)
            let isSpecial = next == 0x7B || next == 0x28 || next == 0x24 || next == 0x3F
                || next == 0x21 || next == 0x23 || next == 0x40 || next == 0x2A
                || next == 0x2D || (next >= 0x30 && next <= 0x39)
            guard startsName || startsShellQuote || isSpecial else { return }
            var spelling: String?
            if index + 6 <= count
                && next == 0x28 && bytes[index + 2] == 0x70 && bytes[index + 3] == 0x77
                && bytes[index + 4] == 0x64 && bytes[index + 5] == 0x29 {
                spelling = "$(pwd)"
            } else if index + 6 <= count
                && next == 0x7B && bytes[index + 2] == 0x50 && bytes[index + 3] == 0x57
                && bytes[index + 4] == 0x44 && bytes[index + 5] == 0x7D {
                spelling = "${PWD}"
            } else if index + 4 <= count
                && next == 0x50 && bytes[index + 2] == 0x57 && bytes[index + 3] == 0x44 {
                let end = index + 4
                let trailingIdent = end < count && (isASCIIShellNameStart(bytes[end]) || (bytes[end] >= 0x30 && bytes[end] <= 0x39))
                if !trailingIdent {
                    spelling = "$PWD"
                }
            }
            evaluations.append(.init(offset: current.count, currentDirectorySpelling: spelling))
        }

        while index < count {
            let b = bytes[index]
            if quote != 0 {
                if b == quote {
                    quote = 0
                    index += 1
                } else if quote == 0x22 && b == 0x5C {
                    if index + 1 < count {
                        let next = bytes[index + 1]
                        if composeShellwords || next == 0x24 || next == 0x60 || next == 0x22 || next == 0x5C {
                            current.append(next)
                            index += 2
                            continue
                        }
                        if next == 0x0A {
                            index += 2
                            continue
                        }
                    }
                    current.append(b)
                    index += 1
                } else {
                    recordASCIIEvaluation(b)
                    current.append(b)
                    index += 1
                }
            } else if b == 0x5C {
                tokenStarted = true
                if composeShellwords {
                    guard index + 1 < count else { throw DockerRunToDockerComposeError.unterminatedQuote }
                    current.append(bytes[index + 1])
                    index += 2
                    continue
                }
                if index + 1 < count {
                    let next = bytes[index + 1]
                    if next == 0x0A {
                        index += 2
                        continue
                    }
                    if next == 0x22 || next == 0x27 || next == 0x5C || next == 0x24 || next == 0x60
                        || isASCIITokenSeparator(next, composeShellwords: false) {
                        current.append(next)
                        index += 2
                        continue
                    }
                }
                current.append(b)
                index += 1
            } else if b == 0x22 || b == 0x27 {
                tokenStarted = true
                quote = b
                index += 1
            } else if isASCIITokenSeparator(b, composeShellwords: composeShellwords) {
                if tokenStarted {
                    tokens.append(ShellToken(value: String(decoding: current, as: UTF8.self), evaluations: evaluations))
                    current.removeAll(keepingCapacity: true)
                    if !evaluations.isEmpty { evaluations.removeAll(keepingCapacity: true) }
                    tokenStarted = false
                }
                index += 1
            } else {
                // Fast unquoted plain-run scan when no quotes/escapes/evals yet
                if !tokenStarted && b != 0x24 && b != 0x60 {
                    let runStart = index
                    index += 1
                    while index < count {
                        let c = bytes[index]
                        if isASCIITokenSeparator(c, composeShellwords: composeShellwords)
                            || c == 0x22 || c == 0x27 || c == 0x5C || c == 0x24 || c == 0x60 {
                            break
                        }
                        index += 1
                    }
                    if index == count || isASCIITokenSeparator(bytes[index], composeShellwords: composeShellwords) {
                        tokens.append(ShellToken(value: String(decoding: bytes[runStart..<index], as: UTF8.self), evaluations: []))
                        continue
                    }
                    current.append(contentsOf: bytes[runStart..<index])
                    tokenStarted = true
                    continue
                }
                recordASCIIEvaluation(b)
                current.append(b)
                tokenStarted = true
                index += 1
            }
        }

        if quote != 0 {
            throw DockerRunToDockerComposeError.unterminatedQuote
        }
        if tokenStarted {
            tokens.append(ShellToken(value: String(decoding: current, as: UTF8.self), evaluations: evaluations))
        }
        return tokens
    }
}
