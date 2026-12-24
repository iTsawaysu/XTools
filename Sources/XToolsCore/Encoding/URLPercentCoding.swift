import Foundation

public enum URLPercentCoding {
    public enum CodingError: LocalizedError, Equatable, Sendable {
        case incompletePercentEscape
        case invalidPercentEscape
        case invalidUTF8

        public var errorDescription: String? {
            switch self {
            case .incompletePercentEscape:
                return "百分号后缺少两位十六进制数字。"
            case .invalidPercentEscape:
                return "百分号后只能使用两位十六进制数字。"
            case .invalidUTF8:
                return "百分号编码后的字节不是 UTF-8 文本。"
            }
        }
    }

    private static let uppercaseHexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    private static let unreservedTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for b in UInt8(ascii: "A")...UInt8(ascii: "Z") { table[Int(b)] = 1 }
        for b in UInt8(ascii: "a")...UInt8(ascii: "z") { table[Int(b)] = 1 }
        for b in UInt8(ascii: "0")...UInt8(ascii: "9") { table[Int(b)] = 1 }
        table[Int(UInt8(ascii: "-"))] = 1
        table[Int(UInt8(ascii: "."))] = 1
        table[Int(UInt8(ascii: "_"))] = 1
        table[Int(UInt8(ascii: "~"))] = 1
        return table
    }()

    private static let hexDecodeTable: [UInt8] = {
        var table = [UInt8](repeating: 0xFF, count: 256)
        for b in UInt8(ascii: "0")...UInt8(ascii: "9") { table[Int(b)] = b - UInt8(ascii: "0") }
        for b in UInt8(ascii: "A")...UInt8(ascii: "F") { table[Int(b)] = b - UInt8(ascii: "A") + 10 }
        for b in UInt8(ascii: "a")...UInt8(ascii: "f") { table[Int(b)] = b - UInt8(ascii: "a") + 10 }
        return table
    }()

    public static func encodeComponent(_ value: String) -> String {
        guard !value.isEmpty else { return "" }
        var mutable = value
        return mutable.withUTF8 { bytes in
            let count = bytes.count
            var encodedCount = 0
            unreservedTable.withUnsafeBufferPointer { table in
                for i in 0..<count {
                    encodedCount += table[Int(bytes[i])] == 1 ? 1 : 3
                }
            }
            if encodedCount == count {
                return value
            }
            return String(unsafeUninitializedCapacity: encodedCount) { out in
                var pos = 0
                unreservedTable.withUnsafeBufferPointer { table in
                    uppercaseHexDigits.withUnsafeBufferPointer { hex in
                        for i in 0..<count {
                            let b = bytes[i]
                            if table[Int(b)] == 1 {
                                out[pos] = b
                                pos += 1
                            } else {
                                out[pos] = 0x25
                                out[pos + 1] = hex[Int(b >> 4)]
                                out[pos + 2] = hex[Int(b & 0x0F)]
                                pos += 3
                            }
                        }
                    }
                }
                return pos
            }
        }
    }

    public static func decode(_ value: String) throws -> String {
        guard !value.isEmpty else { return "" }
        var mutable = value
        return try mutable.withUTF8 { bytes in
            let count = bytes.count
            var firstPercent = -1
            for i in 0..<count {
                if bytes[i] == 0x25 {
                    firstPercent = i
                    break
                }
            }
            if firstPercent == -1 {
                return value
            }

            var output = [UInt8]()
            output.reserveCapacity(count)
            if firstPercent > 0 {
                output.append(contentsOf: bytes[0..<firstPercent])
            }
            var index = firstPercent
            try hexDecodeTable.withUnsafeBufferPointer { table in
                while index < count {
                    let b = bytes[index]
                    if b == 0x25 {
                        guard index + 2 < count else {
                            throw CodingError.incompletePercentEscape
                        }
                        let high = table[Int(bytes[index + 1])]
                        let low = table[Int(bytes[index + 2])]
                        guard high != 0xFF, low != 0xFF else {
                            throw CodingError.invalidPercentEscape
                        }
                        output.append((high << 4) | low)
                        index += 3
                    } else {
                        let start = index
                        index += 1
                        while index < count && bytes[index] != 0x25 {
                            index += 1
                        }
                        output.append(contentsOf: bytes[start..<index])
                    }
                }
            }

            guard let decoded = String(bytes: output, encoding: .utf8) else {
                throw CodingError.invalidUTF8
            }
            return decoded
        }
    }
}
