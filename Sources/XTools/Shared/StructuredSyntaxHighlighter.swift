/// Stateless per-line YAML, SQL and XML tokenizers for the native code viewer.
enum StructuredSyntaxHighlighter {
    // MARK: - ASCII fast-path helper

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

    // MARK: - YAML tokens

    static func yamlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { yamlTokensASCII($0) }) {
            return fast
        }
        var tokens: [IndexSyntaxToken] = []
        let characters = Array(line)

        // A comment starts at `#` only when it opens the line or follows
        // whitespace, outside quotes.
        if let commentStart = yamlCommentStart(in: characters) {
            if commentStart > 0 {
                appendYamlContent(in: Array(characters[..<commentStart]), into: &tokens)
            }
            tokens.append(IndexSyntaxToken(
                start: commentStart,
                length: characters.count - commentStart,
                kind: .comment
            ))
            return tokens
        }

        appendYamlContent(in: characters, into: &tokens)
        return tokens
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

    private static func appendYamlContent(in characters: [Character], into tokens: inout [IndexSyntaxToken]) {
        var index = skipIndent(characters, from: 0)

        // List marker: leading `-` followed by whitespace.
        if index < characters.count, characters[index] == "-",
           index + 1 < characters.count, characters[index + 1] == " " || characters[index + 1] == "\t" {
            tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
            index = skipIndent(characters, from: index + 1)
        }

        guard index < characters.count else { return }

        // Key: the content before the first top-level `:` followed by
        // whitespace or end of line. `- 8080:80` has no such colon, so the
        // port pair never colors as a key.
        if let colon = yamlKeyColon(in: characters, from: index) {
            let keyLength = colon - index
            if keyLength > 0 {
                tokens.append(IndexSyntaxToken(start: index, length: keyLength, kind: .key))
            }
            tokens.append(IndexSyntaxToken(start: colon, length: 1, kind: .punctuation))
            appendScalarTokens(in: characters, from: colon + 1, into: &tokens)
        } else {
            appendScalarTokens(in: characters, from: index, into: &tokens)
        }
    }

    private static func yamlCommentStart(in characters: [Character]) -> Int? {
        var inSingleQuote = false
        var inDoubleQuote = false

        for (offset, character) in characters.enumerated() {
            switch character {
            case "'" where !inDoubleQuote:
                inSingleQuote.toggle()
            case "\"" where !inSingleQuote:
                inDoubleQuote.toggle()
            case "#" where !inSingleQuote && !inDoubleQuote:
                if offset == 0 || characters[offset - 1] == " " || characters[offset - 1] == "\t" {
                    return offset
                }
            default:
                break
            }
        }
        return nil
    }

    private static func skipIndent(_ characters: [Character], from start: Int) -> Int {
        var index = start
        while index < characters.count, characters[index] == " " || characters[index] == "\t" {
            index += 1
        }
        return index
    }

    private static func yamlKeyColon(in characters: [Character], from start: Int) -> Int? {
        var inSingleQuote = false
        var inDoubleQuote = false

        var index = start
        while index < characters.count {
            let character = characters[index]
            if character == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
            } else if character == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
            } else if character == ":" && !inSingleQuote && !inDoubleQuote {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if next == nil || next == " " || next == "\t" {
                    return index
                }
            }
            index += 1
        }
        return nil
    }

    private static let yamlFlowPunctuation: Set<Character> = [",", "[", "]", "{", "}"]

    /// Scans a value region for quoted strings, literals, numbers, and flow
    /// punctuation.
    private static func appendScalarTokens(
        in characters: [Character],
        from start: Int,
        into tokens: inout [IndexSyntaxToken]
    ) {
        var index = start
        var wordStart: Int?
        var quote: Character?

        func flushWord(endingAt end: Int) {
            guard let begin = wordStart, end > begin else {
                wordStart = nil
                return
            }
            let word = String(characters[begin..<end])
            let length = end - begin
            if yamlLiterals.contains(word.lowercased()) {
                tokens.append(IndexSyntaxToken(start: begin, length: length, kind: .literal))
            } else if isNumberScalar(word) {
                tokens.append(IndexSyntaxToken(start: begin, length: length, kind: .number))
            }
            wordStart = nil
        }

        while index <= characters.count {
            let character: Character? = index < characters.count ? characters[index] : nil

            if let open = quote {
                if character == open {
                    tokens.append(IndexSyntaxToken(
                        start: wordStart ?? index,
                        length: index - (wordStart ?? index) + 1,
                        kind: .string
                    ))
                    wordStart = nil
                    quote = nil
                }
            } else if character == "'" || character == "\"" {
                flushWord(endingAt: index)
                quote = character
                wordStart = index
            } else if character == nil || character == " " || character == "\t" {
                flushWord(endingAt: index)
            } else if let scalar = character, yamlFlowPunctuation.contains(scalar) {
                flushWord(endingAt: index)
                tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
            } else if wordStart == nil {
                wordStart = index
            }
            index += 1
        }
    }

    private static let yamlLiterals: Set<String> = [
        "true", "false", "null", "yes", "no", "on", "off", "~"
    ]

    private static func isNumberScalar(_ word: String) -> Bool {
        guard let first = word.first, first.isNumber || first == "-" || first == "+" || first == "." else {
            return false
        }
        var decimalPoints = 0
        for (offset, scalar) in word.enumerated() where scalar == "." {
            decimalPoints += 1
            if offset == 0 || offset == word.count - 1 {
                return false
            }
        }
        guard decimalPoints <= 1 else { return false }
        return word.drop { $0 == "-" || $0 == "+" }.allSatisfy { $0.isNumber || $0 == "." }
    }

    // MARK: - SQL tokens

    static func sqlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { sqlTokensASCII($0) }) {
            return fast
        }
        var tokens: [IndexSyntaxToken] = []
        appendSqlContent(in: Array(line), into: &tokens)
        return tokens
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

    private static let sqlKeywords: Set<String> = [
        "select", "from", "where", "join", "left", "right", "inner", "outer", "full",
        "cross", "with", "recursive", "as", "insert", "update", "delete", "create",
        "alter", "drop", "group", "order", "by", "having", "limit", "offset", "values",
        "set", "and", "or", "not", "null", "is", "in", "case", "when", "then", "else",
        "end", "union", "all", "distinct", "on", "using", "exists", "between", "like",
        "asc", "desc", "truncate"
    ]

    private static let sqlPunctuation: Set<Character> = [",", "(", ")", "*", "=", ";", "."]

    private static let sqlLiteralWords: Set<String> = ["true", "false", "null"]

    private static func appendSqlContent(in characters: [Character], into tokens: inout [IndexSyntaxToken]) {
        // Line-local SQL scanning: quotes switch to string tokens, `--` and
        // `/*` open comments (block comments stay line-local), words classify
        // against the keyword/literal sets, digits form numbers.
        var index = 0
        var wordStart: Int?
        var quote: Character?

        func flushWord(endingAt end: Int) {
            guard let begin = wordStart, end > begin else {
                wordStart = nil
                return
            }
            let word = String(characters[begin..<end])
            let length = end - begin
            let lowercased = word.lowercased()
            if sqlKeywords.contains(lowercased) {
                tokens.append(IndexSyntaxToken(start: begin, length: length, kind: .key))
            } else if sqlLiteralWords.contains(lowercased) {
                tokens.append(IndexSyntaxToken(start: begin, length: length, kind: .literal))
            } else if isNumberScalar(word) {
                tokens.append(IndexSyntaxToken(start: begin, length: length, kind: .number))
            }
            wordStart = nil
        }

        while index < characters.count {
            let character = characters[index]

            if let open = quote {
                if character == open {
                    tokens.append(IndexSyntaxToken(
                        start: wordStart ?? index,
                        length: index - (wordStart ?? index) + 1,
                        kind: .string
                    ))
                    wordStart = nil
                    quote = nil
                }
                index += 1
                continue
            }

            if character == "'" || character == "\"" {
                flushWord(endingAt: index)
                quote = character
                wordStart = index
                index += 1
                continue
            }

            if character == "-", index + 1 < characters.count, characters[index + 1] == "-" {
                flushWord(endingAt: index)
                tokens.append(IndexSyntaxToken(
                    start: index,
                    length: characters.count - index,
                    kind: .comment
                ))
                return
            }

            if character == "/", index + 1 < characters.count, characters[index + 1] == "*" {
                flushWord(endingAt: index)
                var end = index + 2
                while end < characters.count {
                    if characters[end] == "*", end + 1 < characters.count, characters[end + 1] == "/" {
                        end += 2
                        break
                    }
                    end += 1
                }
                tokens.append(IndexSyntaxToken(
                    start: index,
                    length: min(end, characters.count) - index,
                    kind: .comment
                ))
                index = min(end, characters.count)
                continue
            }

            if sqlPunctuation.contains(character) {
                flushWord(endingAt: index)
                tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
                index += 1
                continue
            }

            if character == " " || character == "\t" {
                flushWord(endingAt: index)
                index += 1
                continue
            }

            if wordStart == nil {
                wordStart = index
            }
            index += 1
        }
        flushWord(endingAt: characters.count)
    }

    // MARK: - XML tokens

    private static let commentOpenChars: [Character] = ["!", "-", "-"]
    private static let commentCloseChars: [Character] = ["-", "-", ">"]

    static func xmlTokens(line: String) -> [IndexSyntaxToken] {
        if let fast = withContiguousASCIIBytes(line, { xmlTokensASCII($0) }) {
            return fast
        }
        var tokens: [IndexSyntaxToken] = []
        let characters = Array(line)
        var index = 0

        while index < characters.count {
            guard characters[index] == "<" else {
                index += 1
                continue
            }

            if matches(characters, at: index + 1, commentOpenChars) {
                let start = index
                index += 4
                while index < characters.count, !matches(characters, at: index, commentCloseChars) {
                    index += 1
                }
                let end = min(index + 3, characters.count)
                tokens.append(IndexSyntaxToken(start: start, length: end - start, kind: .comment))
                index = end
                continue
            }

            let isClosing = index + 1 < characters.count && characters[index + 1] == "/"

            tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
            index += 1
            if isClosing {
                tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
                index += 1
            }
            if index < characters.count, characters[index] == "?" || characters[index] == "!" {
                tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
                index += 1
            }

            // Tag or declaration name.
            let nameStart = index
            while index < characters.count,
                  characters[index].isLetter || characters[index].isNumber
                    || characters[index] == "_" || characters[index] == "-"
                    || characters[index] == ":" || characters[index] == "." {
                index += 1
            }
            if index > nameStart {
                tokens.append(IndexSyntaxToken(
                    start: nameStart,
                    length: index - nameStart,
                    kind: .key
                ))
            }

            // Attributes until the tag closes. `>` inside quoted values never
            // terminates the tag.
            while index < characters.count {
                let character = characters[index]
                if character == ">" {
                    tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
                    index += 1
                    break
                }
                if character == "/" && index + 1 < characters.count && characters[index + 1] == ">" {
                    tokens.append(IndexSyntaxToken(start: index, length: 2, kind: .punctuation))
                    index += 2
                    break
                }
                if character == "?" && index + 1 < characters.count && characters[index + 1] == ">" {
                    tokens.append(IndexSyntaxToken(start: index, length: 2, kind: .punctuation))
                    index += 2
                    break
                }
                if character == " " || character == "\t" {
                    index += 1
                    continue
                }
                if character == "=" {
                    tokens.append(IndexSyntaxToken(start: index, length: 1, kind: .punctuation))
                    index += 1
                    continue
                }
                if character == "'" || character == "\"" {
                    let quoteStart = index
                    index += 1
                    while index < characters.count, characters[index] != character {
                        index += 1
                    }
                    index = min(index + 1, characters.count)
                    tokens.append(IndexSyntaxToken(start: quoteStart, length: index - quoteStart, kind: .string))
                    continue
                }

                let attributeStart = index
                while index < characters.count {
                    let scalar = characters[index]
                    if scalar == " " || scalar == "\t" || scalar == "=" || scalar == ">"
                        || (scalar == "/" && index + 1 < characters.count && characters[index + 1] == ">") {
                        break
                    }
                    index += 1
                }
                if index > attributeStart {
                    tokens.append(IndexSyntaxToken(start: attributeStart, length: index - attributeStart, kind: .attribute))
                }
            }
        }

        return tokens
    }

    private static func xmlTokensASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> [IndexSyntaxToken] {
        var tokens: [IndexSyntaxToken] = []
        let count = bytes.count
        var idx = 0

        while idx < count {
            guard bytes[idx] == 0x3C else { // <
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
                if b == 0x3E { // >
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
                if b == 0x3D { // =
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

    private static func matches(_ characters: [Character], at index: Int, _ pattern: [Character]) -> Bool {
        guard index + pattern.count <= characters.count else { return false }
        for offset in pattern.indices where characters[index + offset] != pattern[offset] {
            return false
        }
        return true
    }
}
