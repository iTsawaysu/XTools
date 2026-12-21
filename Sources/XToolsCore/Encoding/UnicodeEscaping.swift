import Foundation

public enum UnicodeEscaping {
    public enum DecodingError: LocalizedError, Equatable, Sendable {
        case incompleteEscape
        case invalidHexEscape
        case isolatedHighSurrogate
        case isolatedLowSurrogate

        public var errorDescription: String? {
            switch self {
            case .incompleteEscape:
                return "Unicode 转义必须写成 \\u 后跟四位十六进制数字。"
            case .invalidHexEscape:
                return "Unicode 转义只能包含 0–9、A–F 的十六进制数字。"
            case .isolatedHighSurrogate:
                return "高位代理转义后缺少对应的低位代理转义。"
            case .isolatedLowSurrogate:
                return "低位代理转义前缺少对应的高位代理转义。"
            }
        }
    }

    private static let hexDecodeTable: [UInt8] = {
        var table = [UInt8](repeating: 0xFF, count: 256)
        for b in UInt8(ascii: "0")...UInt8(ascii: "9") { table[Int(b)] = b - UInt8(ascii: "0") }
        for b in UInt8(ascii: "A")...UInt8(ascii: "F") { table[Int(b)] = b - UInt8(ascii: "A") + 10 }
        for b in UInt8(ascii: "a")...UInt8(ascii: "f") { table[Int(b)] = b - UInt8(ascii: "a") + 10 }
        return table
    }()

    public static func encode(_ input: String) -> String {
        let digits = [UInt8].hexDigits
        let length = input.utf16.count * 6
        return String(unsafeUninitializedCapacity: length) { output in
            var offset = 0
            for unit in input.utf16 {
                output[offset] = 0x5C
                output[offset + 1] = 0x75
                output[offset + 2] = digits[Int(unit >> 12)]
                output[offset + 3] = digits[Int(unit >> 8 & 15)]
                output[offset + 4] = digits[Int(unit >> 4 & 15)]
                output[offset + 5] = digits[Int(unit & 15)]
                offset += 6
            }
            return offset
        }
    }

    public static func decode(_ value: String) -> String {
        decode(value) { _ in }
    }

    public static func decodeValidated(_ value: String) throws -> String {
        try decode(value) { throw $0 }
    }

    @inline(__always)
    private static func parseHex4(
        _ bytes: UnsafeBufferPointer<UInt8>,
        source: String,
        at index: Int,
        table: UnsafeBufferPointer<UInt8>,
        report: (DecodingError) throws -> Void
    ) rethrows -> UInt16? {
        let count = bytes.count
        guard index + 1 < count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
            return nil
        }
        var unit: UInt16 = 0
        var cursor = index + 2
        for _ in 0..<4 {
            guard cursor < count else {
                try report(.incompleteEscape)
                return nil
            }
            let b = bytes[cursor]
            let h = table[Int(b)]
            if h == 0xFF {
                return nil
            }
            unit = (unit << 4) | UInt16(h)
            cursor += 1
        }
        if cursor < count && bytes[cursor] >= 0x80 {
            let boundary = source.utf8.index(source.utf8.startIndex, offsetBy: cursor)
            if boundary.samePosition(in: source) == nil {
                return nil
            }
        }
        return unit
    }

    @inline(__always)
    private static func appendUTF8(_ scalarValue: UInt32, to out: inout [UInt8]) {
        if scalarValue < 0x80 {
            out.append(UInt8(scalarValue))
        } else if scalarValue < 0x800 {
            out.append(0xC0 | UInt8(scalarValue >> 6))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        } else if scalarValue < 0x10000 {
            out.append(0xE0 | UInt8(scalarValue >> 12))
            out.append(0x80 | UInt8((scalarValue >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        } else {
            out.append(0xF0 | UInt8(scalarValue >> 18))
            out.append(0x80 | UInt8((scalarValue >> 12) & 0x3F))
            out.append(0x80 | UInt8((scalarValue >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        }
    }

    private static func decode(_ value: String, report: (DecodingError) throws -> Void) rethrows -> String {
        var mutable = value
        return try mutable.withUTF8 { bytes in
            let count = bytes.count
            var firstBackslash = -1
            for i in 0..<count {
                if bytes[i] == 0x5C {
                    firstBackslash = i
                    break
                }
            }
            if firstBackslash == -1 {
                return value
            }

            var out: [UInt8] = []
            out.reserveCapacity(count)
            var literalStart = 0
            var i = firstBackslash

            try hexDecodeTable.withUnsafeBufferPointer { table in
                while i < count {
                    if bytes[i] != 0x5C {
                        i += 1
                        continue
                    }
                    guard let unit = try parseHex4(bytes, source: value, at: i, table: table, report: report) else {
                        i += 1
                        continue
                    }

                    if i > literalStart {
                        out.append(contentsOf: bytes[literalStart..<i])
                    }

                    if unit < 0xD800 || unit > 0xDFFF {
                        appendUTF8(UInt32(unit), to: &out)
                        i += 6
                        literalStart = i
                    } else if unit < 0xDC00 {
                        if let low = parseHex4(bytes, source: value, at: i + 6, table: table, report: { _ in }),
                           low >= 0xDC00 && low <= 0xDFFF {
                            let code = 0x10000 + (UInt32(unit - 0xD800) << 10) + UInt32(low - 0xDC00)
                            appendUTF8(code, to: &out)
                            i += 12
                            literalStart = i
                        } else {
                            try report(.isolatedHighSurrogate)
                            out.append(contentsOf: bytes[i..<(i + 6)])
                            i += 6
                            literalStart = i
                        }
                    } else {
                        try report(.isolatedLowSurrogate)
                        out.append(contentsOf: bytes[i..<(i + 6)])
                        i += 6
                        literalStart = i
                    }
                }
            }

            if literalStart == 0 {
                return value
            }
            if literalStart < count {
                out.append(contentsOf: bytes[literalStart..<count])
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
