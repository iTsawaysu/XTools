import Foundation

extension Collection where Element == UInt8 {
    func binaryString() -> String {
        guard !isEmpty else { return "" }
        return String(unsafeUninitializedCapacity: count * 9 - 1) { output in
            var offset = 0
            for byte in self {
                if offset > 0 {
                    output[offset] = UInt8(ascii: " ")
                    offset += 1
                }
                for bit in 0..<8 {
                    output[offset + bit] = UInt8(ascii: "0") + ((byte >> (7 - bit)) & 1)
                }
                offset += 8
            }
            return offset
        }
    }
}

extension Character {
    @inlinable
    var isASCIIHexDigit: Bool {
        isHexDigit && isASCII
    }
}
