import Foundation

public enum ASCIIBinaryConversion {
    public enum ConversionError: LocalizedError, Equatable, Sendable {
        case nonASCIIText
        case emptyASCIIInput
        case invalidASCIIToken
        case asciiOutOfRange
        case invalidBinaryCharacter
        case incompleteBinaryByte
        case invalidUTF8

        public var errorDescription: String? {
            switch self {
            case .nonASCIIText:
                return "ASCII 只能表示 U+0000–U+007F 范围内的字符。"
            case .emptyASCIIInput:
                return "输入中没有 ASCII 十进制数值。"
            case .invalidASCIIToken:
                return "ASCII 输入包含非十进制整数。"
            case .asciiOutOfRange:
                return "ASCII 十进制数值必须在 0–127 之间。"
            case .invalidBinaryCharacter:
                return "二进制输入只能包含 0 和 1，以空白或逗号分隔。"
            case .incompleteBinaryByte:
                return "二进制输入的有效位数必须是 8 的倍数。"
            case .invalidUTF8:
                return "这些二进制字节不是 UTF-8 文本。"
            }
        }
    }

    public static func textToBinary(_ input: String) -> String {
        input.utf8.binaryString()
    }

    public static func validatedTextToASCII(_ input: String) throws -> String {
        guard !input.isEmpty else { return "" }
        var mutable = input
        return try mutable.withUTF8 { bytes in
            let count = bytes.count
            var totalLen = count - 1
            for i in 0..<count {
                let b = bytes[i]
                guard b <= 0x7F else { throw ConversionError.nonASCIIText }
                if b >= 100 {
                    totalLen += 3
                } else if b >= 10 {
                    totalLen += 2
                } else {
                    totalLen += 1
                }
            }
            return String(unsafeUninitializedCapacity: totalLen) { out in
                var pos = 0
                for i in 0..<count {
                    if i > 0 {
                        out[pos] = 0x20
                        pos += 1
                    }
                    let b = bytes[i]
                    if b >= 100 {
                        out[pos] = 0x31
                        let rem = b - 100
                        out[pos + 1] = 0x30 &+ (rem / 10)
                        out[pos + 2] = 0x30 &+ (rem % 10)
                        pos += 3
                    } else if b >= 10 {
                        out[pos] = 0x30 &+ (b / 10)
                        out[pos + 1] = 0x30 &+ (b % 10)
                        pos += 2
                    } else {
                        out[pos] = 0x30 &+ b
                        pos += 1
                    }
                }
                return pos
            }
        }
    }

    public static func validatedASCIIToText(_ input: String) throws -> String {
        var mutable = input
        let asciiResult: String? = try mutable.withUTF8 { bytes -> String? in
            let count = bytes.count
            var out: [UInt8] = []
            out.reserveCapacity(count / 3 + 1)
            var i = 0
            while i < count {
                let b = bytes[i]
                if b == 0x20 || b == 0x2C || (b >= 0x09 && b <= 0x0D) {
                    i += 1
                    continue
                }
                if b >= 0x80 {
                    return nil
                }
                var value = 0
                var overflow = false
                var sawDigit = false
                while i < count {
                    let c = bytes[i]
                    if c == 0x20 || c == 0x2C || (c >= 0x09 && c <= 0x0D) {
                        break
                    }
                    if c >= 0x80 {
                        return nil
                    }
                    guard c >= 0x30 && c <= 0x39 else {
                        throw ConversionError.invalidASCIIToken
                    }
                    sawDigit = true
                    if !overflow {
                        value = value * 10 + Int(c - 0x30)
                        if value > 0x7F {
                            overflow = true
                        }
                    }
                    i += 1
                }
                if sawDigit {
                    guard !overflow, value <= 0x7F else {
                        throw ConversionError.asciiOutOfRange
                    }
                    out.append(UInt8(value))
                }
            }
            guard !out.isEmpty else {
                throw ConversionError.emptyASCIIInput
            }
            return String(decoding: out, as: UTF8.self)
        }
        if let asciiResult { return asciiResult }
        return try validatedASCIIToTextUnicode(input)
    }

    private static func validatedASCIIToTextUnicode(_ input: String) throws -> String {
        let tokens = input.split { character in
            character.isWhitespace || character == ","
        }
        guard !tokens.isEmpty else {
            throw ConversionError.emptyASCIIInput
        }
        var out: [UInt8] = []
        out.reserveCapacity(tokens.count)
        for token in tokens {
            var value = 0
            var overflow = false
            for b in token.utf8 {
                guard b >= 0x30 && b <= 0x39 else {
                    throw ConversionError.invalidASCIIToken
                }
                if !overflow {
                    value = value * 10 + Int(b - 0x30)
                    if value > 0x7F { overflow = true }
                }
            }
            guard !overflow, value <= 0x7F else {
                throw ConversionError.asciiOutOfRange
            }
            out.append(UInt8(value))
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func validatedBinaryToText(_ input: String) throws -> String {
        var mutable = input
        let fastResult: String? = try mutable.withUTF8 { bytes -> String? in
            let count = bytes.count
            var out: [UInt8] = []
            out.reserveCapacity(count / 8)
            var currentByte: UInt8 = 0
            var bitCount = 0
            var i = 0
            while i < count {
                let b = bytes[i]
                if b == 0x30 || b == 0x31 {
                    currentByte = (currentByte << 1) | (b & 1)
                    bitCount += 1
                    if bitCount == 8 {
                        out.append(currentByte)
                        currentByte = 0
                        bitCount = 0
                    }
                    i += 1
                } else if b == 0x20 || b == 0x2C || (b >= 0x09 && b <= 0x0D) {
                    i += 1
                } else if b >= 0x80 {
                    return nil
                } else {
                    throw ConversionError.invalidBinaryCharacter
                }
            }
            guard bitCount == 0 else { throw ConversionError.incompleteBinaryByte }
            guard let text = String(bytes: out, encoding: .utf8) else {
                throw ConversionError.invalidUTF8
            }
            return text
        }
        if let fastResult { return fastResult }
        return try validatedBinaryToTextUnicode(input)
    }

    private static func validatedBinaryToTextUnicode(_ input: String) throws -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(input.utf8.count / 8)
        var byte: UInt8 = 0
        var bitCount = 0
        for character in input {
            if character.isWhitespace || character == "," { continue }
            guard character == "0" || character == "1" else {
                throw ConversionError.invalidBinaryCharacter
            }
            byte = byte << 1 | (character == "1" ? 1 : 0)
            bitCount += 1
            if bitCount == 8 {
                bytes.append(byte)
                bitCount = 0
            }
        }
        guard bitCount == 0 else { throw ConversionError.incompleteBinaryByte }
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw ConversionError.invalidUTF8
        }
        return text
    }
}
