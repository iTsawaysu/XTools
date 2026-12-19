import Foundation
import NaturalLanguage

public enum TextStatistics {
    public struct Stats: Equatable, Sendable {
        public let characters: Int
        public let nonWhitespaceCharacters: Int
        public let words: Int
        public let lines: Int
        public let sentences: Int
        public let bytes: Int

        public static let zero = Stats(
            characters: 0,
            nonWhitespaceCharacters: 0,
            words: 0,
            lines: 0,
            sentences: 0,
            bytes: 0
        )

        public init(
            characters: Int,
            nonWhitespaceCharacters: Int,
            words: Int,
            lines: Int,
            sentences: Int,
            bytes: Int
        ) {
            self.characters = characters
            self.nonWhitespaceCharacters = nonWhitespaceCharacters
            self.words = words
            self.lines = lines
            self.sentences = sentences
            self.bytes = bytes
        }
    }

    public static func analyze(_ input: String) -> Stats {
        // The non-cancelling public path cannot throw CancellationError.
        try! analyze(input, shouldCancel: { false })
    }

    private static let cachedAlphanumerics = CharacterSet.alphanumerics

    public static func analyze(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> Stats {
        if shouldCancel() { throw CancellationError() }
        let bytes = input.utf8.count
        let (characters, nonWhitespaceCharacters, lineBreaks, endsWithLineBreak) = try scanCharacterMetrics(
            input,
            shouldCancel: shouldCancel
        )
        if shouldCancel() { throw CancellationError() }

        let words: Int
        let sentences: Int
        if bytes >= 32_768 {
            final class TokenSlot: @unchecked Sendable {
                var value: Int = 0
                var cancelled = false
            }
            let wordSlot = TokenSlot()
            let sentenceSlot = TokenSlot()
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    if index == 0 {
                        wordSlot.value = try countTokens(in: input, unit: .word, shouldCancel: shouldCancel)
                    } else {
                        sentenceSlot.value = try countTokens(in: input, unit: .sentence, shouldCancel: shouldCancel)
                    }
                } catch {
                    if index == 0 { wordSlot.cancelled = true } else { sentenceSlot.cancelled = true }
                }
            }
            if wordSlot.cancelled || sentenceSlot.cancelled || shouldCancel() {
                throw CancellationError()
            }
            words = wordSlot.value
            sentences = sentenceSlot.value
        } else {
            words = try countTokens(in: input, unit: .word, shouldCancel: shouldCancel)
            sentences = try countTokens(in: input, unit: .sentence, shouldCancel: shouldCancel)
        }
        if shouldCancel() { throw CancellationError() }
        return Stats(
            characters: characters,
            nonWhitespaceCharacters: nonWhitespaceCharacters,
            words: words,
            // 对齐 wc：末尾换行是行终止符而非新行（"a\n" = 1 行、"\n" = 0 行、
            // 空文本 = 0 行）；无末尾换行时最后一行仍需计数。
            lines: wcStyleLineCount(isEmpty: input.isEmpty, inputCount: characters, lineBreaks: lineBreaks, endsWithLineBreak: endsWithLineBreak),
            sentences: sentences,
            bytes: bytes
        )
    }

    private static func scanCharacterMetrics(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> (characters: Int, nonWhitespace: Int, lineBreaks: Int, endsWithLineBreak: Bool) {
        guard !input.isEmpty else { return (0, 0, 0, false) }
        var mutable = input
        if let ascii = try mutable.withUTF8({ bytes -> (Int, Int, Int, Bool)? in
            let count = bytes.count
            var i = 0
            var characters = 0
            var nonWhitespace = 0
            var lineBreaks = 0
            var endsWithLineBreak = false
            while i < count {
                if (characters & 4_095) == 0, shouldCancel() { throw CancellationError() }
                let b = bytes[i]
                if b >= 0x80 {
                    return nil
                }
                characters += 1
                if b > 0x20 {
                    nonWhitespace += 1
                    endsWithLineBreak = false
                    i += 1
                } else if b == 0x20 || b == 0x09 {
                    endsWithLineBreak = false
                    i += 1
                } else if b >= 0x0A && b <= 0x0D {
                    lineBreaks += 1
                    endsWithLineBreak = true
                    if b == 0x0D && i + 1 < count && bytes[i + 1] == 0x0A {
                        // Swift 将 CRLF 合并为单个 Character（既是空白也是换行）。
                        i += 2
                    } else {
                        i += 1
                    }
                } else {
                    nonWhitespace += 1
                    endsWithLineBreak = false
                    i += 1
                }
            }
            return (characters, nonWhitespace, lineBreaks, endsWithLineBreak)
        }) {
            return ascii
        }

        var characters = 0
        var nonWhitespaceCharacters = 0
        var lineBreaks = 0
        var endsWithLineBreak = false
        for character in input {
            if characters.isMultiple(of: 1_024), shouldCancel() { throw CancellationError() }
            characters += 1
            if !character.isWhitespace { nonWhitespaceCharacters += 1 }
            if character.isNewline { lineBreaks += 1 }
            endsWithLineBreak = character.isNewline
        }
        return (characters, nonWhitespaceCharacters, lineBreaks, endsWithLineBreak)
    }

    /// wc 风格行数：仅一个换行符的输入（空行内容）为 0 行；以换行结尾时
    /// 末尾换行不另起一行；不以换行结尾时最后一行仍计数。
    private static func wcStyleLineCount(
        isEmpty: Bool,
        inputCount: Int,
        lineBreaks: Int,
        endsWithLineBreak: Bool
    ) -> Int {
        if isEmpty { return 0 }
        if !endsWithLineBreak { return lineBreaks + 1 }
        return inputCount == 1 ? 0 : lineBreaks
    }

    private static func countTokens(
        in input: String,
        unit: NLTokenUnit,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> Int {
        guard !input.isEmpty else { return 0 }
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = input

        let alphanumerics = Self.cachedAlphanumerics
        var count = 0
        var visited = 0
        var cancelled = false
        tokenizer.enumerateTokens(in: input.startIndex..<input.endIndex) { range, _ in
            if (visited & 255) == 0, shouldCancel() {
                cancelled = true
                return false
            }
            visited += 1
            let token = input[range]
            if Self.containsAlphanumeric(token, alphanumerics: alphanumerics) {
                count += 1
            }
            return true
        }
        if cancelled || shouldCancel() { throw CancellationError() }
        return count
    }

    @inline(__always)
    private static func containsAlphanumeric(_ token: Substring, alphanumerics: CharacterSet) -> Bool {
        var sawNonASCII = false
        for byte in token.utf8 {
            if (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) {
                return true
            }
            if byte >= 0x80 {
                sawNonASCII = true
                break
            }
        }
        guard sawNonASCII else { return false }
        return token.unicodeScalars.contains(where: { alphanumerics.contains($0) })
    }
}
