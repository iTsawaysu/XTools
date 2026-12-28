import Foundation

public struct ExactUTF8Identity: Hashable, Comparable, Sendable {
    private let text: String
    package var rawString: String { text }

    public init(_ text: String) {
        self.text = text
    }

    public static func isExactlyEqual(_ left: String, _ right: String) -> Bool {
        guard left.utf8.count == right.utf8.count else { return false }
        guard left.isContiguousUTF8, right.isContiguousUTF8 else {
            return left.utf8.elementsEqual(right.utf8)
        }
        var lhs = left
        var rhs = right
        return lhs.withUTF8 { a in
            rhs.withUTF8 { b in
                guard !a.isEmpty, a.baseAddress != b.baseAddress else { return true }
                return memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0
            }
        }
    }

    public static func == (left: Self, right: Self) -> Bool {
        isExactlyEqual(left.text, right.text)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text.utf8.count)
        var value = text
        value.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }

    public static func < (left: Self, right: Self) -> Bool {
        left.text.utf8.lexicographicallyPrecedes(right.text.utf8)
    }
}

private let cachedNonWhitespaceCharacterSet = CharacterSet.whitespacesAndNewlines

public extension String {
    var hasNonWhitespaceContent: Bool {
        var mutable = self
        return mutable.withUTF8 { bytes in
            var i = 0
            let count = bytes.count
            while i < count {
                let b = bytes[i]
                if b < 0x80 {
                    if b != 0x20 && (b < 0x09 || b > 0x0D) {
                        return true
                    }
                    i += 1
                } else {
                    return self.unicodeScalars.contains { !cachedNonWhitespaceCharacterSet.contains($0) }
                }
            }
            return false
        }
    }
}
