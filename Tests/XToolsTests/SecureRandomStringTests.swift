import XToolsCore
import Testing

struct SecureRandomStringTests {

    @Test func mapsWordBelowLimitByModulo() throws {
        let out = try SecureRandomString.generate(
            length: 1, quantity: 1, characters: "abcd",
            nextWord: constant(6)
        )
        #expect(out == ["c"])
    }

    @Test func rejectsWordsAtOrAboveLimit() throws {
        let upperBound: UInt32 = 4
        let limit = UInt32.max - (UInt32.max % upperBound)

        var words = [limit, 5]
        let out = try SecureRandomString.generate(
            length: 1, quantity: 1, characters: "abcd",
            nextWord: { words.removeFirst() }
        )
        #expect(out == ["b"])
    }

    @Test func producesRequestedQuantityAndLength() throws {
        var counter: UInt32 = 0
        let out = try SecureRandomString.generate(
            length: 8, quantity: 3, characters: "abcdef",
            nextWord: { defer { counter += 1 }; return counter }
        )
        #expect(out.count == 3)
        #expect(out.allSatisfy { $0.count == 8 })
        let pool = Set("abcdef")
        #expect(out.allSatisfy { $0.allSatisfy { pool.contains($0) } })
    }

    @Test func requiredCharacterPoolsAreRepresentedInEveryGeneratedString() throws {
        var counter: UInt32 = 0
        let out = try SecureRandomString.generate(
            length: 8,
            quantity: 3,
            characters: "abCD12!?",
            requiredCharacters: ["ab", "CD", "12", "!?"],
            nextWord: { defer { counter += 1 }; return counter }
        )

        #expect(out.count == 3)
        #expect(out.allSatisfy { $0.count == 8 })
        #expect(out.allSatisfy { value in value.contains { "ab".contains($0) } })
        #expect(out.allSatisfy { value in value.contains { "CD".contains($0) } })
        #expect(out.allSatisfy { value in value.contains { "12".contains($0) } })
        #expect(out.allSatisfy { value in value.contains { "!?".contains($0) } })
    }

    @Test func emptyPoolThrows() {
        #expect(throws: SecureRandomString.GenerationError.emptyCharacterPool) {
            _ = try SecureRandomString.generate(
                length: 4, quantity: 1, characters: "",
                nextWord: constant(0)
            )
        }
    }

    @Test func requiredPoolsCannotExceedLength() {
        #expect(throws: SecureRandomString.GenerationError.requiredCharactersExceedLength) {
            _ = try SecureRandomString.generate(
                length: 2,
                quantity: 1,
                characters: "abc",
                requiredCharacters: ["a", "b", "c"],
                nextWord: constant(0)
            )
        }
    }

    @Test func randomSourceFailurePropagates() {
        #expect(throws: SecureRandomString.GenerationError.randomSourceUnavailable) {
            _ = try SecureRandomString.generate(
                length: 4, quantity: 1, characters: "abc",
                nextWord: { throw SecureRandomString.GenerationError.randomSourceUnavailable }
            )
        }
    }

    @Test func zeroLengthAndZeroQuantityAreBenign() throws {
        let emptyStrings = try SecureRandomString.generate(
            length: 0, quantity: 2, characters: "abc", nextWord: throwingSource
        )
        #expect(emptyStrings == ["", ""])

        let noRows = try SecureRandomString.generate(
            length: 8, quantity: 0, characters: "abc", nextWord: throwingSource
        )
        #expect(noRows == [])
    }

    private func constant(_ value: UInt32) -> SecureRandomString.WordSource {
        { value }
    }

    private var throwingSource: SecureRandomString.WordSource {
        { throw SecureRandomString.GenerationError.randomSourceUnavailable }
    }
}
