import Foundation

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
        guard !input.isEmpty else { return .zero }
        let raw = RustCoreBridge.textStats(input, cancel: nil)
        return Stats(
            characters: raw.characters,
            nonWhitespaceCharacters: raw.non_whitespace,
            words: raw.words,
            lines: raw.lines,
            sentences: raw.sentences,
            bytes: raw.bytes
        )
    }

    public static func analyze(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> Stats {
        if shouldCancel() { throw CancellationError() }
        guard !input.isEmpty else { return .zero }

        let raw = RustCoreBridge.textStatsCancellable(input, shouldCancel: shouldCancel)
        if raw.status < 0 || shouldCancel() {
            throw CancellationError()
        }
        return Stats(
            characters: raw.characters,
            nonWhitespaceCharacters: raw.non_whitespace,
            words: raw.words,
            lines: raw.lines,
            sentences: raw.sentences,
            bytes: raw.bytes
        )
    }
}
