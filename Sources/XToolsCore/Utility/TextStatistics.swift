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
        try! analyze(input, shouldCancel: { false })
    }

    private static let cachedAlphanumerics = CharacterSet.alphanumerics

    private struct ASCIIScanResult {
        let characters: Int
        let nonWhitespace: Int
        let lineBreaks: Int
        let endsWithLineBreak: Bool
        let fastWords: Int?
        let fastSentences: Int?
    }

    public static func analyze(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> Stats {
        if shouldCancel() { throw CancellationError() }
        let bytes = input.utf8.count
        guard !input.isEmpty else { return .zero }

        var mutable = input
        if let ascii = try mutable.withUTF8({ try scanASCII($0, shouldCancel: shouldCancel) }) {
            if shouldCancel() { throw CancellationError() }
            let words: Int
            let sentences: Int
            if let fw = ascii.fastWords, let fs = ascii.fastSentences {
                words = fw
                sentences = fs
            } else if let fw = ascii.fastWords {
                words = fw
                sentences = try countTokensParallel(in: input, unit: .sentence, shouldCancel: shouldCancel)
            } else if let fs = ascii.fastSentences {
                words = try countTokensParallel(in: input, unit: .word, shouldCancel: shouldCancel)
                sentences = fs
            } else {
                (words, sentences) = try countWordsAndSentences(in: input, bytes: bytes, shouldCancel: shouldCancel)
            }
            if shouldCancel() { throw CancellationError() }
            return Stats(
                characters: ascii.characters,
                nonWhitespaceCharacters: ascii.nonWhitespace,
                words: words,
                lines: wcStyleLineCount(
                    isEmpty: false,
                    inputCount: ascii.characters,
                    lineBreaks: ascii.lineBreaks,
                    endsWithLineBreak: ascii.endsWithLineBreak
                ),
                sentences: sentences,
                bytes: bytes
            )
        }

        let (characters, nonWhitespaceCharacters, lineBreaks, endsWithLineBreak) = try scanUnicodeCharacterMetrics(
            input,
            shouldCancel: shouldCancel
        )
        if shouldCancel() { throw CancellationError() }

        let (words, sentences) = try countWordsAndSentences(in: input, bytes: bytes, shouldCancel: shouldCancel)
        if shouldCancel() { throw CancellationError() }
        return Stats(
            characters: characters,
            nonWhitespaceCharacters: nonWhitespaceCharacters,
            words: words,
            lines: wcStyleLineCount(
                isEmpty: false,
                inputCount: characters,
                lineBreaks: lineBreaks,
                endsWithLineBreak: endsWithLineBreak
            ),
            sentences: sentences,
            bytes: bytes
        )
    }

    @inline(__always)
    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || isASCIIDigit(b)
    }

    private static func scanASCII(
        _ bytes: UnsafeBufferPointer<UInt8>,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> ASCIIScanResult? {
        let count = bytes.count
        var i = 0
        var characters = 0
        var nonWhitespace = 0
        var lineBreaks = 0
        var endsWithLineBreak = false

        var wordCount = 0
        var inWord = false
        var wordFastValid = true

        var sentenceCount = 0
        var sentenceHasAlnum = false
        var sentenceFastValid = true

        while i < count {
            if (characters & 4_095) == 0, shouldCancel() { throw CancellationError() }
            let b = bytes[i]
            if b >= 0x80 {
                return nil
            }
            characters += 1

            let isAlnum = isASCIIAlnum(b)
            if isAlnum {
                nonWhitespace += 1
                endsWithLineBreak = false
                if !inWord {
                    wordCount += 1
                    inWord = true
                }
                sentenceHasAlnum = true
                i += 1
                continue
            }

            if b > 0x20 {
                nonWhitespace += 1
                endsWithLineBreak = false
                if inWord && wordFastValid {
                    if b == 0x27 {
                        let prev = i > 0 ? bytes[i - 1] : 0
                        let next = i + 1 < count ? bytes[i + 1] : 0
                        if isASCIIAlpha(prev) && isASCIIAlpha(next) {
                            i += 1
                            continue
                        }
                        wordFastValid = false
                    } else if b == 0x2E || b == 0x2C {
                        let prev = i > 0 ? bytes[i - 1] : 0
                        let next = i + 1 < count ? bytes[i + 1] : 0
                        if isASCIIDigit(prev) && isASCIIDigit(next) {
                            i += 1
                            continue
                        }
                    } else if b == 0x3A {
                        let prev = i > 0 ? bytes[i - 1] : 0
                        let next = i + 1 < count ? bytes[i + 1] : 0
                        if isASCIIAlnum(prev) && isASCIIAlnum(next) {
                            wordFastValid = false
                        }
                    }
                }
                inWord = false

                if sentenceFastValid {
                    if b == 0x21 || b == 0x3F {
                        let next = i + 1 < count ? bytes[i + 1] : 0x0A
                        if next == 0x20 || next == 0x09 || (next >= 0x0A && next <= 0x0D) {
                            if sentenceHasAlnum {
                                sentenceCount += 1
                                sentenceHasAlnum = false
                            }
                        } else if next != 0x21 && next != 0x3F && next != 0x2E {
                            sentenceFastValid = false
                        }
                    } else if b == 0x2E {
                        let next = i + 1 < count ? bytes[i + 1] : 0x0A
                        if next == 0x0A || next == 0x0D {
                            if sentenceHasAlnum {
                                sentenceCount += 1
                                sentenceHasAlnum = false
                            }
                        } else if next == 0x20 || next == 0x09 {
                            sentenceFastValid = false
                        } else if next != 0x2E {
                            let prev = i > 0 ? bytes[i - 1] : 0
                            if !(isASCIIDigit(prev) && isASCIIDigit(next)) {
                                sentenceFastValid = false
                            }
                        }
                    } else if b == 0x22 || b == 0x29 || b == 0x5D {
                        if i > 0 && (bytes[i - 1] == 0x2E || bytes[i - 1] == 0x21 || bytes[i - 1] == 0x3F) {
                            sentenceFastValid = false
                        }
                    }
                }
                i += 1
            } else if b == 0x20 || b == 0x09 {
                inWord = false
                endsWithLineBreak = false
                i += 1
            } else if b >= 0x0A && b <= 0x0D {
                inWord = false
                lineBreaks += 1
                endsWithLineBreak = true
                if b == 0x0B || b == 0x0C {
                    sentenceFastValid = false
                } else if sentenceFastValid && sentenceHasAlnum {
                    sentenceCount += 1
                    sentenceHasAlnum = false
                }
                if b == 0x0D && i + 1 < count && bytes[i + 1] == 0x0A {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                inWord = false
                nonWhitespace += 1
                endsWithLineBreak = false
                i += 1
            }
        }

        if sentenceFastValid && sentenceHasAlnum {
            sentenceCount += 1
        }

        return ASCIIScanResult(
            characters: characters,
            nonWhitespace: nonWhitespace,
            lineBreaks: lineBreaks,
            endsWithLineBreak: endsWithLineBreak,
            fastWords: wordFastValid ? wordCount : nil,
            fastSentences: sentenceFastValid ? sentenceCount : nil
        )
    }

    private static func scanUnicodeCharacterMetrics(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> (characters: Int, nonWhitespace: Int, lineBreaks: Int, endsWithLineBreak: Bool) {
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

    private static func newlineChunkRanges(in input: String, targetChunks: Int) -> [Range<String.Index>] {
        let utf8 = input.utf8
        let total = utf8.count
        guard targetChunks > 1, total >= 65_536 else {
            return [input.startIndex..<input.endIndex]
        }
        let step = total / targetChunks
        var ranges: [Range<String.Index>] = []
        ranges.reserveCapacity(targetChunks)
        var start = input.startIndex
        var approxOffset = step
        while approxOffset < total && ranges.count < targetChunks - 1 {
            let probe = utf8.index(utf8.startIndex, offsetBy: approxOffset)
            var cursor = probe
            while cursor < utf8.endIndex && utf8[cursor] != 0x0A {
                cursor = utf8.index(after: cursor)
            }
            guard cursor < utf8.endIndex else { break }
            let splitEnd = utf8.index(after: cursor)
            if splitEnd > start {
                ranges.append(start..<splitEnd)
                start = splitEnd
            }
            let currentOffset = utf8.distance(from: utf8.startIndex, to: splitEnd)
            approxOffset = currentOffset + step
        }
        if start < input.endIndex {
            ranges.append(start..<input.endIndex)
        }
        return ranges
    }

    private static func countWordsAndSentences(
        in input: String,
        bytes: Int,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> (words: Int, sentences: Int) {
        if bytes >= 65_536 {
            let cores = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
            let chunks = newlineChunkRanges(in: input, targetChunks: cores)
            if chunks.count > 1 {
                final class Slot: @unchecked Sendable {
                    var words: Int = 0
                    var sentences: Int = 0
                    var cancelled = false
                }
                let slots = (0..<chunks.count).map { _ in Slot() }
                DispatchQueue.concurrentPerform(iterations: chunks.count) { idx in
                    let slice = String(input[chunks[idx]])
                    do {
                        let w = try countTokens(in: slice, unit: .word, shouldCancel: shouldCancel)
                        let s = try countTokens(in: slice, unit: .sentence, shouldCancel: shouldCancel)
                        slots[idx].words = w
                        slots[idx].sentences = s
                    } catch {
                        slots[idx].cancelled = true
                    }
                }
                var totalWords = 0
                var totalSentences = 0
                for slot in slots {
                    if slot.cancelled { throw CancellationError() }
                    totalWords += slot.words
                    totalSentences += slot.sentences
                }
                if shouldCancel() { throw CancellationError() }
                return (totalWords, totalSentences)
            }
        }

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
            return (wordSlot.value, sentenceSlot.value)
        }

        let words = try countTokens(in: input, unit: .word, shouldCancel: shouldCancel)
        let sentences = try countTokens(in: input, unit: .sentence, shouldCancel: shouldCancel)
        return (words, sentences)
    }

    private static func countTokensParallel(
        in input: String,
        unit: NLTokenUnit,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> Int {
        let bytes = input.utf8.count
        if bytes >= 65_536 {
            let cores = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
            let chunks = newlineChunkRanges(in: input, targetChunks: cores)
            if chunks.count > 1 {
                final class Slot: @unchecked Sendable {
                    var value: Int = 0
                    var cancelled = false
                }
                let slots = (0..<chunks.count).map { _ in Slot() }
                DispatchQueue.concurrentPerform(iterations: chunks.count) { idx in
                    let slice = String(input[chunks[idx]])
                    do {
                        slots[idx].value = try countTokens(in: slice, unit: unit, shouldCancel: shouldCancel)
                    } catch {
                        slots[idx].cancelled = true
                    }
                }
                var total = 0
                for slot in slots {
                    if slot.cancelled { throw CancellationError() }
                    total += slot.value
                }
                if shouldCancel() { throw CancellationError() }
                return total
            }
        }
        return try countTokens(in: input, unit: unit, shouldCancel: shouldCancel)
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
