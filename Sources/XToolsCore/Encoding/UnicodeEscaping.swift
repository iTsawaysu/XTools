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
        decode(value) { _ in } // 宽松模式保留不完整的转义和单独的代理项。
    }

    public static func decodeValidated(_ value: String) throws -> String {
        try decode(value) { throw $0 }
    }

    private static func decode(_ value: String, report: (DecodingError) throws -> Void) rethrows -> String {
        guard value.utf8.contains(0x5C) else { return value }
        var output = ""
        output.reserveCapacity(value.utf8.count)
        var index = value.startIndex
        while index < value.endIndex {
            guard let escape = try parseEscape(in: value, at: index, report: report) else {
                output.append(value[index])
                value.formIndex(after: &index)
                continue
            }

            let unit = escape.codeUnit
            if let scalar = UnicodeScalar(unit) {
                output.unicodeScalars.append(scalar)
            } else if unit < 0xDC00 {
                // 高代理项后的不完整转义，优先报告前一个代理项缺少配对。
                if let low = parseEscape(in: value, at: escape.endIndex, report: { _ in }),
                   (0xDC00...0xDFFF).contains(low.codeUnit) {
                    let code = 0x10000 + (UInt32(unit - 0xD800) << 10) + UInt32(low.codeUnit - 0xDC00)
                    output.unicodeScalars.append(UnicodeScalar(code)!)
                    index = low.endIndex
                    continue
                }
                try report(.isolatedHighSurrogate)
                output.append(contentsOf: value[index..<escape.endIndex])
            } else {
                try report(.isolatedLowSurrogate)
                output.append(contentsOf: value[index..<escape.endIndex])
            }
            index = escape.endIndex
        }
        return output
    }

    private static func parseEscape(
        in value: String,
        at index: String.Index,
        report: (DecodingError) throws -> Void
    ) rethrows -> (codeUnit: UInt16, endIndex: String.Index)? {
        guard index < value.endIndex, value[index] == "\\" else { return nil }
        var cursor = value.index(after: index)
        guard cursor < value.endIndex, value[cursor] == "u" else { return nil }
        value.formIndex(after: &cursor)
        var unit: UInt16 = 0
        for _ in 0..<4 {
            guard cursor < value.endIndex else {
                try report(.incompleteEscape)
                return nil
            }
            // 非十六进制内容按字面量保留，例如 Windows 路径中的 \u。
            let digit = value[cursor]
            guard digit.isASCII, let hex = digit.hexDigitValue else { return nil }
            unit = unit << 4 | UInt16(hex)
            value.formIndex(after: &cursor)
        }
        return (unit, cursor)
    }
}
