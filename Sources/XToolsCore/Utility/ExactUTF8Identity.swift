import Foundation

/// 字节级 UTF-8 标识与快速等价性比较。
/// 与构造两个 identity 后 `==` 完全等价的字节级比较，零分配且支持 O(1) 长度早退。
public struct ExactUTF8Identity: Hashable, Comparable, Sendable {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    /// 与构造两个 identity 后 `==` 完全等价的字节级比较，但不做任何拷贝。
    /// 大文本的"是否需要 setText"守卫应走这条零分配路径。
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
    /// 零拷贝判非空（跳过 ASCII 与 Unicode 空白，遇到首个非空白字符即 O(1) 早停），
    /// 用于替代大文本 UI 热路径中的 `!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`。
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
                    // 罕见非 ASCII 首字节：精确按缓存的 Unicode 空白集判断。
                    return self.unicodeScalars.contains { !cachedNonWhitespaceCharacterSet.contains($0) }
                }
            }
            return false
        }
    }
}
