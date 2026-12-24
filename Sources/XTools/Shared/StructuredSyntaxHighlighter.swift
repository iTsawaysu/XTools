enum StructuredSyntaxHighlighter {
    private static func withContiguousASCIIBytes<R>(_ line: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R? {
        line.utf8.withContiguousStorageIfAvailable { buffer -> R? in
            for byte in buffer where byte >= 0x80 || byte == 0x0D {
                return nil
            }
            return body(buffer)
        } ?? nil
    }

    @inline(__always)
    private static func isASCIINumber(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
        guard start < end else { return false }
        let first = bytes[start]
        guard (first >= 0x30 && first <= 0x39) || first == 0x2D || first == 0x2B || first == 0x2E else {
            return false
        }
        var decimalPoints = 0
        var i = start
        while i < end {
            if bytes[i] == 0x2E {
                decimalPoints += 1
                if i == start || i == end - 1 { return false }
            }
            i += 1
        }
        guard decimalPoints <= 1 else { return false }
        var bodyStart = start
        while bodyStart < end, bytes[bodyStart] == 0x2D || bytes[bodyStart] == 0x2B {
            bodyStart += 1
        }
        i = bodyStart
        while i < end {
            let b = bytes[i]
            guard (b >= 0x30 && b <= 0x39) || b == 0x2E else { return false }
            i += 1
        }
        return true
    }

    @inline(__always)
    private static func lowercaseASCIIWord(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        let len = end - start
        return String(unsafeUninitializedCapacity: len) { out in
            for i in 0..<len {
                let b = bytes[start + i]
                out[i] = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
            }
            return len
        }
    }

    private static let yamlLiterals: Set<String> = [
        "true", "false", "null", "yes", "no", "on", "off", "~"
    ]

    private static let sqlKeywords: Set<String> = [
        "select", "from", "where", "join", "left", "right", "inner", "outer", "full",
        "cross", "with", "recursive", "as", "insert", "update", "delete", "create",
        "alter", "drop", "group", "order", "by", "having", "limit", "offset", "values",
        "set", "and", "or", "not", "null", "is", "in", "case", "when", "then", "else",
        "end", "union", "all", "distinct", "on", "using", "exists", "between", "like",
        "asc", "desc", "truncate"
    ]

    private static let sqlLiteralWords: Set<String> = ["true", "false", "null"]

    static func yamlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { yamlTokensASCII($0) }) {
            return fast
        }
        return yamlTokensUnicode(Array(line))
    }

    private static func yamlTokensASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = bytes.count
        var commentStart: Int?
        var inSingle = false
        var inDouble = false
        var i = 0
        while i < count {
            let b = bytes[i]
            if b == 0x27 && !inDouble {
                inSingle.toggle()
            } else if b == 0x22 && !inSingle {
                inDouble.toggle()
            } else if b == 0x23 && !inSingle && !inDouble {
                if i == 0 || bytes[i - 1] == 0x20 || bytes[i - 1] == 0x09 {
                    commentStart = i
                    break
                }
            }
            i += 1
        }

        let limit = commentStart ?? count
        if limit > 0 {
            var idx = 0
            while idx < limit, bytes[idx] == 0x20 || bytes[idx] == 0x09 { idx += 1 }
            if idx < limit, bytes[idx] == 0x2D,
               idx + 1 < limit, bytes[idx + 1] == 0x20 || bytes[idx + 1] == 0x09 {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
                while idx < limit, bytes[idx] == 0x20 || bytes[idx] == 0x09 { idx += 1 }
            }
            if idx < limit {
                var colon: Int?
                var s = false, d = false
                var k = idx
                while k < limit {
                    let b = bytes[k]
                    if b == 0x27 && !d { s.toggle() }
                    else if b == 0x22 && !s { d.toggle() }
                    else if b == 0x3A && !s && !d {
                        if k + 1 == limit || bytes[k + 1] == 0x20 || bytes[k + 1] == 0x09 {
                            colon = k
                            break
                        }
                    }
                    k += 1
                }
                if let colon {
                    if colon > idx {
                        tokens.append(IndexSyntaxToken(start: idx, length: colon - idx, kind: .key))
                    }
                    tokens.append(IndexSyntaxToken(start: colon, length: 1, kind: .punctuation))
                    appendYamlScalarsASCII(bytes, from: colon + 1, end: limit, into: &tokens)
                } else {
                    appendYamlScalarsASCII(bytes, from: idx, end: limit, into: &tokens)
                }
            }
        }
        if let commentStart {
            tokens.append(IndexSyntaxToken(start: commentStart, length: count - commentStart, kind: .comment))
        }
        return tokens
    }

    private static func appendYamlScalarsASCII(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        end limit: Int,
        into tokens: inout [IndexSyntaxToken]
    ) {
        var idx = start
        var wordStart: Int?
        var quote: UInt8 = 0

        func flush(_ end: Int) {
            guard let begin = wordStart, end > begin else {
                wordStart = nil
                return
            }
            let len = end - begin
            if len <= 5, yamlLiterals.contains(lowercaseASCIIWord(bytes, start: begin, end: end)) {
                tokens.append(IndexSyntaxToken(start: begin, length: len, kind: .literal))
            } else if isASCIINumber(bytes, start: begin, end: end) {
                tokens.append(IndexSyntaxToken(start: begin, length: len, kind: .number))
            }
            wordStart = nil
        }

        while idx <= limit {
            let b: UInt8 = idx < limit ? bytes[idx] : 0
            if quote != 0 {
                if idx < limit && b == quote {
                    let begin = wordStart ?? idx
                    tokens.append(IndexSyntaxToken(start: begin, length: idx - begin + 1, kind: .string))
                    wordStart = nil
                    quote = 0
                }
            } else if idx == limit || b == 0x20 || b == 0x09 {
                flush(idx)
            } else if b == 0x27 || b == 0x22 {
                flush(idx)
                quote = b
                wordStart = idx
            } else if b == 0x2C || b == 0x5B || b == 0x5D || b == 0x7B || b == 0x7D {
                flush(idx)
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
            } else if wordStart == nil {
                wordStart = idx
            }
            idx += 1
        }
    }

    private static func yamlTokensUnicode(_ chars: [Character]) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = chars.count
        var commentStart: Int?
        var inSingle = false
        var inDouble = false
        for i in 0..<count {
            let c = chars[i]
            if c == "'" && !inDouble { inSingle.toggle() }
            else if c == "\"" && !inSingle { inDouble.toggle() }
            else if c == "#" && !inSingle && !inDouble {
                if i == 0 || chars[i - 1] == " " || chars[i - 1] == "\t" {
                    commentStart = i
                    break
                }
            }
        }
        let limit = commentStart ?? count
        if limit > 0 {
            var idx = 0
            while idx < limit && (chars[idx] == " " || chars[idx] == "\t") { idx += 1 }
            if idx < limit, chars[idx] == "-", idx + 1 < limit, chars[idx + 1] == " " || chars[idx + 1] == "\t" {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
                while idx < limit && (chars[idx] == " " || chars[idx] == "\t") { idx += 1 }
            }
            if idx < limit {
                var colon: Int?
                var s = false, d = false
                for k in idx..<limit {
                    let c = chars[k]
                    if c == "'" && !d { s.toggle() }
                    else if c == "\"" && !s { d.toggle() }
                    else if c == ":" && !s && !d {
                        if k + 1 == limit || chars[k + 1] == " " || chars[k + 1] == "\t" {
                            colon = k
                            break
                        }
                    }
                }
                let scalarStart: Int
                if let colon {
                    if colon > idx {
                        tokens.append(IndexSyntaxToken(start: idx, length: colon - idx, kind: .key))
                    }
                    tokens.append(IndexSyntaxToken(start: colon, length: 1, kind: .punctuation))
                    scalarStart = colon + 1
                } else {
                    scalarStart = idx
                }
                var i = scalarStart
                var wordStart: Int?
                var quote: Character?
                func flush(_ end: Int) {
                    guard let begin = wordStart, end > begin else { wordStart = nil; return }
                    let word = String(chars[begin..<end])
                    if yamlLiterals.contains(word.lowercased()) {
                        tokens.append(IndexSyntaxToken(start: begin, length: end - begin, kind: .literal))
                    } else if isNumberScalar(word) {
                        tokens.append(IndexSyntaxToken(start: begin, length: end - begin, kind: .number))
                    }
                    wordStart = nil
                }
                while i <= limit {
                    let c: Character? = i < limit ? chars[i] : nil
                    if let open = quote {
                        if c == open {
                            let begin = wordStart ?? i
                            tokens.append(IndexSyntaxToken(start: begin, length: i - begin + 1, kind: .string))
                            wordStart = nil
                            quote = nil
                        }
                    } else if c == nil || c == " " || c == "\t" {
                        flush(i)
                    } else if c == "'" || c == "\"" {
                        flush(i)
                        quote = c
                        wordStart = i
                    } else if c == "," || c == "[" || c == "]" || c == "{" || c == "}" {
                        flush(i)
                        tokens.append(IndexSyntaxToken(start: i, length: 1, kind: .punctuation))
                    } else if wordStart == nil {
                        wordStart = i
                    }
                    i += 1
                }
            }
        }
        if let commentStart {
            tokens.append(IndexSyntaxToken(start: commentStart, length: count - commentStart, kind: .comment))
        }
        return tokens
    }

    private static func isNumberScalar(_ word: String) -> Bool {
        guard let first = word.first, first.isNumber || first == "-" || first == "+" || first == "." else {
            return false
        }
        var decimalPoints = 0
        for (offset, scalar) in word.enumerated() where scalar == "." {
            decimalPoints += 1
            if offset == 0 || offset == word.count - 1 { return false }
        }
        guard decimalPoints <= 1 else { return false }
        return word.drop { $0 == "-" || $0 == "+" }.allSatisfy { $0.isNumber || $0 == "." }
    }

    static func sqlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { sqlTokensASCII($0) }) {
            return fast
        }
        return sqlTokensUnicode(Array(line))
    }

    private static func sqlTokensASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = bytes.count
        var idx = 0
        var wordStart: Int?
        var quote: UInt8 = 0

        func flush(_ end: Int) {
            guard let begin = wordStart, end > begin else {
                wordStart = nil
                return
            }
            let len = end - begin
            let first = bytes[begin]
            if (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) {
                if len <= 9 {
                    let lowered = lowercaseASCIIWord(bytes, start: begin, end: end)
                    if sqlKeywords.contains(lowered) {
                        tokens.append(IndexSyntaxToken(start: begin, length: len, kind: .key))
                    } else if sqlLiteralWords.contains(lowered) {
                        tokens.append(IndexSyntaxToken(start: begin, length: len, kind: .literal))
                    }
                }
            } else if isASCIINumber(bytes, start: begin, end: end) {
                tokens.append(IndexSyntaxToken(start: begin, length: len, kind: .number))
            }
            wordStart = nil
        }

        while idx < count {
            let b = bytes[idx]
            if quote != 0 {
                if b == quote {
                    let begin = wordStart ?? idx
                    tokens.append(IndexSyntaxToken(start: begin, length: idx - begin + 1, kind: .string))
                    wordStart = nil
                    quote = 0
                }
                idx += 1
                continue
            }
            if b == 0x27 || b == 0x22 {
                flush(idx)
                quote = b
                wordStart = idx
                idx += 1
                continue
            }
            if b == 0x2D, idx + 1 < count, bytes[idx + 1] == 0x2D {
                flush(idx)
                tokens.append(IndexSyntaxToken(start: idx, length: count - idx, kind: .comment))
                return tokens
            }
            if b == 0x2F, idx + 1 < count, bytes[idx + 1] == 0x2A {
                flush(idx)
                var end = idx + 2
                while end < count {
                    if bytes[end] == 0x2A, end + 1 < count, bytes[end + 1] == 0x2F {
                        end += 2
                        break
                    }
                    end += 1
                }
                let clamped = min(end, count)
                tokens.append(IndexSyntaxToken(start: idx, length: clamped - idx, kind: .comment))
                idx = clamped
                continue
            }
            if b == 0x2C || b == 0x28 || b == 0x29 || b == 0x2A || b == 0x3D || b == 0x3B || b == 0x2E {
                flush(idx)
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
                continue
            }
            if b == 0x20 || b == 0x09 {
                flush(idx)
                idx += 1
                continue
            }
            if wordStart == nil {
                wordStart = idx
            }
            idx += 1
        }
        flush(count)
        return tokens
    }

    private static func sqlTokensUnicode(_ chars: [Character]) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = chars.count
        var i = 0
        var wordStart: Int?
        var quote: Character?

        func flush(_ end: Int) {
            guard let begin = wordStart, end > begin else { wordStart = nil; return }
            let word = String(chars[begin..<end])
            let lower = word.lowercased()
            if sqlKeywords.contains(lower) {
                tokens.append(IndexSyntaxToken(start: begin, length: end - begin, kind: .key))
            } else if sqlLiteralWords.contains(lower) {
                tokens.append(IndexSyntaxToken(start: begin, length: end - begin, kind: .literal))
            } else if isNumberScalar(word) {
                tokens.append(IndexSyntaxToken(start: begin, length: end - begin, kind: .number))
            }
            wordStart = nil
        }

        while i < count {
            let c = chars[i]
            if let open = quote {
                if c == open {
                    let begin = wordStart ?? i
                    tokens.append(IndexSyntaxToken(start: begin, length: i - begin + 1, kind: .string))
                    wordStart = nil
                    quote = nil
                }
                i += 1
                continue
            }
            if c == "'" || c == "\"" {
                flush(i)
                quote = c
                wordStart = i
                i += 1
                continue
            }
            if c == "-", i + 1 < count, chars[i + 1] == "-" {
                flush(i)
                tokens.append(IndexSyntaxToken(start: i, length: count - i, kind: .comment))
                return tokens
            }
            if c == "/", i + 1 < count, chars[i + 1] == "*" {
                flush(i)
                var end = i + 2
                while end < count {
                    if chars[end] == "*", end + 1 < count, chars[end + 1] == "/" {
                        end += 2
                        break
                    }
                    end += 1
                }
                let clamped = min(end, count)
                tokens.append(IndexSyntaxToken(start: i, length: clamped - i, kind: .comment))
                i = clamped
                continue
            }
            if c == "," || c == "(" || c == ")" || c == "*" || c == "=" || c == ";" || c == "." {
                flush(i)
                tokens.append(IndexSyntaxToken(start: i, length: 1, kind: .punctuation))
                i += 1
                continue
            }
            if c == " " || c == "\t" {
                flush(i)
                i += 1
                continue
            }
            if wordStart == nil { wordStart = i }
            i += 1
        }
        flush(count)
        return tokens
    }

    static func xmlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { xmlTokensASCII($0) }) {
            return fast
        }
        return xmlTokensUnicode(Array(line))
    }

    private static func xmlTokensASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = bytes.count
        var idx = 0

        while idx < count {
            guard bytes[idx] == 0x3C else {
                idx += 1
                continue
            }
            if idx + 3 < count, bytes[idx + 1] == 0x21, bytes[idx + 2] == 0x2D, bytes[idx + 3] == 0x2D {
                let start = idx
                idx += 4
                while idx < count {
                    if idx + 2 < count, bytes[idx] == 0x2D, bytes[idx + 1] == 0x2D, bytes[idx + 2] == 0x3E {
                        break
                    }
                    idx += 1
                }
                let end = min(idx + 3, count)
                tokens.append(IndexSyntaxToken(start: start, length: end - start, kind: .comment))
                idx = end
                continue
            }

            let isClosing = idx + 1 < count && bytes[idx + 1] == 0x2F
            tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
            idx += 1
            if isClosing {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
            }
            if idx < count, bytes[idx] == 0x3F || bytes[idx] == 0x21 {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
            }

            let nameStart = idx
            while idx < count {
                let b = bytes[idx]
                let isName = (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                    || (b >= 0x30 && b <= 0x39)
                    || b == 0x5F || b == 0x2D || b == 0x3A || b == 0x2E
                if !isName { break }
                idx += 1
            }
            if idx > nameStart {
                tokens.append(IndexSyntaxToken(start: nameStart, length: idx - nameStart, kind: .key))
            }

            while idx < count {
                let b = bytes[idx]
                if b == 0x3E {
                    tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                    idx += 1
                    break
                }
                if (b == 0x2F || b == 0x3F), idx + 1 < count, bytes[idx + 1] == 0x3E {
                    tokens.append(IndexSyntaxToken(start: idx, length: 2, kind: .punctuation))
                    idx += 2
                    break
                }
                if b == 0x20 || b == 0x09 {
                    idx += 1
                    continue
                }
                if b == 0x3D {
                    tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                    idx += 1
                    continue
                }
                if b == 0x27 || b == 0x22 {
                    let quoteStart = idx
                    idx += 1
                    while idx < count, bytes[idx] != b { idx += 1 }
                    idx = min(idx + 1, count)
                    tokens.append(IndexSyntaxToken(start: quoteStart, length: idx - quoteStart, kind: .string))
                    continue
                }

                let attributeStart = idx
                while idx < count {
                    let c = bytes[idx]
                    if c == 0x20 || c == 0x09 || c == 0x3D || c == 0x3E
                        || (c == 0x2F && idx + 1 < count && bytes[idx + 1] == 0x3E) {
                        break
                    }
                    idx += 1
                }
                if idx > attributeStart {
                    tokens.append(IndexSyntaxToken(start: attributeStart, length: idx - attributeStart, kind: .attribute))
                }
            }
        }
        return tokens
    }

    private static func xmlTokensUnicode(_ chars: [Character]) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = chars.count
        var idx = 0

        while idx < count {
            guard chars[idx] == "<" else { idx += 1; continue }
            if idx + 3 < count, chars[idx + 1] == "!", chars[idx + 2] == "-", chars[idx + 3] == "-" {
                let start = idx
                idx += 4
                while idx < count {
                    if idx + 2 < count, chars[idx] == "-", chars[idx + 1] == "-", chars[idx + 2] == ">" { break }
                    idx += 1
                }
                let end = min(idx + 3, count)
                tokens.append(IndexSyntaxToken(start: start, length: end - start, kind: .comment))
                idx = end
                continue
            }

            let isClosing = idx + 1 < count && chars[idx + 1] == "/"
            tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
            idx += 1
            if isClosing {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
            }
            if idx < count, chars[idx] == "?" || chars[idx] == "!" {
                tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                idx += 1
            }

            let nameStart = idx
            while idx < count,
                  chars[idx].isLetter || chars[idx].isNumber
                    || chars[idx] == "_" || chars[idx] == "-"
                    || chars[idx] == ":" || chars[idx] == "." {
                idx += 1
            }
            if idx > nameStart {
                tokens.append(IndexSyntaxToken(start: nameStart, length: idx - nameStart, kind: .key))
            }

            while idx < count {
                let c = chars[idx]
                if c == ">" {
                    tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                    idx += 1
                    break
                }
                if (c == "/" || c == "?"), idx + 1 < count, chars[idx + 1] == ">" {
                    tokens.append(IndexSyntaxToken(start: idx, length: 2, kind: .punctuation))
                    idx += 2
                    break
                }
                if c == " " || c == "\t" { idx += 1; continue }
                if c == "=" {
                    tokens.append(IndexSyntaxToken(start: idx, length: 1, kind: .punctuation))
                    idx += 1
                    continue
                }
                if c == "'" || c == "\"" {
                    let quoteStart = idx
                    idx += 1
                    while idx < count, chars[idx] != c { idx += 1 }
                    idx = min(idx + 1, count)
                    tokens.append(IndexSyntaxToken(start: quoteStart, length: idx - quoteStart, kind: .string))
                    continue
                }
                let attrStart = idx
                while idx < count {
                    let s = chars[idx]
                    if s == " " || s == "\t" || s == "=" || s == ">"
                        || (s == "/" && idx + 1 < count && chars[idx + 1] == ">") {
                        break
                    }
                    idx += 1
                }
                if idx > attrStart {
                    tokens.append(IndexSyntaxToken(start: attrStart, length: idx - attrStart, kind: .attribute))
                }
            }
        }
        return tokens
    }
}
