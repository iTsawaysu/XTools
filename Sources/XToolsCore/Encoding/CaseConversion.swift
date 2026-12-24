import Foundation

public enum CaseConversion {
    public static func words(_ value: String) -> [String] {
        var mutable = value
        if let asciiWords = mutable.withUTF8({ bytes -> [String]? in
            guard let spans = asciiWordSpans(in: bytes) else { return nil }
            var result: [String] = []
            result.reserveCapacity(spans.count)
            for (start, end) in spans {
                let len = end - start
                let word = String(unsafeUninitializedCapacity: len) { out in
                    for i in 0..<len {
                        let b = bytes[start + i]
                        out[i] = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
                    }
                    return len
                }
                result.append(word)
            }
            return result
        }) {
            return asciiWords
        }

        return rawTokens(in: value)
            .flatMap(splitToken)
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
    }

    public static func styles(_ input: String) -> [(label: String, value: String)] {
        var mutable = input
        if let asciiResult = mutable.withUTF8({ bytes -> [(label: String, value: String)]? in
            guard let spans = asciiWordSpans(in: bytes) else { return nil }
            guard !spans.isEmpty else { return [] }
            return renderASCIIStyles(bytes: bytes, spans: spans)
        }) {
            return asciiResult
        }

        let w = words(input)
        guard !w.isEmpty else { return [] }
        let cap = { (s: String) in s.prefix(1).uppercased() + s.dropFirst() }
        return [
            ("camelCase", w.enumerated().map { $0.offset == 0 ? $0.element : cap($0.element) }.joined()),
            ("PascalCase", w.map(cap).joined()),
            ("snake_case", w.joined(separator: "_")),
            ("kebab-case", w.joined(separator: "-")),
            ("CONSTANT", w.joined(separator: "_").uppercased()),
            ("Title Case", w.map(cap).joined(separator: " ")),
            ("UPPER", w.joined(separator: " ").uppercased()),
            ("lower", w.joined(separator: " "))
        ]
    }

    @inline(__always)
    private static func asciiKind(_ b: UInt8) -> UInt8 {
        if b >= 0x61 && b <= 0x7A { return 1 }
        if b >= 0x41 && b <= 0x5A { return 2 }
        if b >= 0x30 && b <= 0x39 { return 3 }
        return 0
    }

    private static func asciiWordSpans(in bytes: UnsafeBufferPointer<UInt8>) -> [(Int, Int)]? {
        let count = bytes.count
        for i in 0..<count where bytes[i] >= 0x80 {
            return nil
        }
        var spans: [(Int, Int)] = []
        spans.reserveCapacity(max(8, count / 8))
        var wordStart = -1
        var prevKind: UInt8 = 0
        var i = 0
        while i < count {
            let k = asciiKind(bytes[i])
            if k == 0 {
                if wordStart >= 0 {
                    spans.append((wordStart, i))
                    wordStart = -1
                }
                prevKind = 0
            } else {
                if wordStart < 0 {
                    wordStart = i
                } else if k == 2 && (prevKind == 1 || prevKind == 3) {
                    spans.append((wordStart, i))
                    wordStart = i
                } else if k == 1 && prevKind == 2 && (i - wordStart) > 1 {
                    spans.append((wordStart, i - 1))
                    wordStart = i - 1
                }
                prevKind = k
            }
            i += 1
        }
        if wordStart >= 0 {
            spans.append((wordStart, count))
        }
        return spans
    }

    private static func renderASCIIStyles(
        bytes: UnsafeBufferPointer<UInt8>,
        spans: [(Int, Int)]
    ) -> [(label: String, value: String)] {
        var totalLetters = 0
        for (s, e) in spans { totalLetters += e - s }
        let sepCount = spans.count - 1
        let withSepLen = totalLetters + sepCount

        @inline(__always)
        func toLower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b }
        @inline(__always)
        func toUpper(_ b: UInt8) -> UInt8 { (b >= 0x61 && b <= 0x7A) ? (b & ~0x20) : b }

        let camel = String(unsafeUninitializedCapacity: totalLetters) { out in
            var pos = 0
            for (idx, span) in spans.enumerated() {
                let first = bytes[span.0]
                out[pos] = idx == 0 ? toLower(first) : toUpper(first)
                pos += 1
                var j = span.0 + 1
                while j < span.1 {
                    out[pos] = toLower(bytes[j])
                    pos += 1
                    j += 1
                }
            }
            return pos
        }

        let pascal = String(unsafeUninitializedCapacity: totalLetters) { out in
            var pos = 0
            for span in spans {
                out[pos] = toUpper(bytes[span.0])
                pos += 1
                var j = span.0 + 1
                while j < span.1 {
                    out[pos] = toLower(bytes[j])
                    pos += 1
                    j += 1
                }
            }
            return pos
        }

        func joinedLower(sep: UInt8) -> String {
            String(unsafeUninitializedCapacity: withSepLen) { out in
                var pos = 0
                for (idx, span) in spans.enumerated() {
                    if idx > 0 {
                        out[pos] = sep
                        pos += 1
                    }
                    var j = span.0
                    while j < span.1 {
                        out[pos] = toLower(bytes[j])
                        pos += 1
                        j += 1
                    }
                }
                return pos
            }
        }

        func joinedUpper(sep: UInt8) -> String {
            String(unsafeUninitializedCapacity: withSepLen) { out in
                var pos = 0
                for (idx, span) in spans.enumerated() {
                    if idx > 0 {
                        out[pos] = sep
                        pos += 1
                    }
                    var j = span.0
                    while j < span.1 {
                        out[pos] = toUpper(bytes[j])
                        pos += 1
                        j += 1
                    }
                }
                return pos
            }
        }

        let title = String(unsafeUninitializedCapacity: withSepLen) { out in
            var pos = 0
            for (idx, span) in spans.enumerated() {
                if idx > 0 {
                    out[pos] = 0x20
                    pos += 1
                }
                out[pos] = toUpper(bytes[span.0])
                pos += 1
                var j = span.0 + 1
                while j < span.1 {
                    out[pos] = toLower(bytes[j])
                    pos += 1
                    j += 1
                }
            }
            return pos
        }

        return [
            ("camelCase", camel),
            ("PascalCase", pascal),
            ("snake_case", joinedLower(sep: 0x5F)),
            ("kebab-case", joinedLower(sep: 0x2D)),
            ("CONSTANT", joinedUpper(sep: 0x5F)),
            ("Title Case", title),
            ("UPPER", joinedUpper(sep: 0x20)),
            ("lower", joinedLower(sep: 0x20))
        ]
    }

    fileprivate enum CharacterKind {
        case uppercase
        case lowercase
        case digit
        case other
    }

    fileprivate static let cachedAlphanumerics = CharacterSet.alphanumerics
    fileprivate static let cachedDecimalDigits = CharacterSet.decimalDigits

    private static func rawTokens(in value: String) -> [String] {
        var tokens: [String] = []
        var current = ""

        for character in value {
            if character.isLetterOrNumber {
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }

        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func splitToken(_ token: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousKind: CharacterKind?

        for character in token {
            let kind = character.caseConversionKind

            if shouldSplitBefore(kind: kind, previousKind: previousKind) && !current.isEmpty {
                words.append(current)
                current = ""
            } else if kind == .lowercase,
                      previousKind == .uppercase,
                      current.count > 1,
                      let last = current.popLast() {
                words.append(current)
                current = String(last)
            }

            current.append(character)
            previousKind = kind
        }

        if !current.isEmpty {
            words.append(current)
        }
        return words
    }

    private static func shouldSplitBefore(kind: CharacterKind, previousKind: CharacterKind?) -> Bool {
        guard let previousKind else { return false }

        switch (previousKind, kind) {
        case (.lowercase, .uppercase), (.digit, .uppercase):
            return true
        default:
            return false
        }
    }
}

private extension Character {
    var isLetterOrNumber: Bool {
        unicodeScalars.allSatisfy { CaseConversion.cachedAlphanumerics.contains($0) }
    }

    var caseConversionKind: CaseConversion.CharacterKind {
        guard isLetterOrNumber else { return .other }

        if unicodeScalars.allSatisfy({ CaseConversion.cachedDecimalDigits.contains($0) }) {
            return .digit
        }

        let string = String(self)
        if string.uppercased() == string, string.lowercased() != string {
            return .uppercase
        }
        if string.lowercased() == string, string.uppercased() != string {
            return .lowercase
        }
        return .other
    }
}
