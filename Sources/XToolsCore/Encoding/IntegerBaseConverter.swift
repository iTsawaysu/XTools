import Foundation

public enum IntegerBaseConverter {
    public static let maximumInputDigitCount = 4_096

    public enum InputBase: Int, CaseIterable, Sendable {
        case binary = 2
        case octal = 8
        case decimal = 10
        case hexadecimal = 16
    }

    public struct Conversions: Equatable, Sendable {
        public let binary: String
        public let octal: String
        public let decimal: String
        public let hex: String

        public init(binary: String, octal: String, decimal: String, hex: String) {
            self.binary = binary
            self.octal = octal
            self.decimal = decimal
            self.hex = hex
        }
    }

    public struct PreparedInput: Equatable, Sendable {
        public let digitCount: Int

        fileprivate let isNegative: Bool
        fileprivate let digits: [Int]
        fileprivate let base: Int
    }

    public enum ValidationIssue: LocalizedError, Equatable, Sendable {
        case unsupportedBase
        case emptyInput
        case signWithoutDigits
        case invalidDigit(base: Int)
        case inputTooLong(maxDigits: Int)

        public var errorDescription: String? {
            switch self {
            case .unsupportedBase:
                return "只支持二进制、八进制、十进制和十六进制。"
            case .emptyInput:
                return "输入中没有可转换的数字。"
            case .signWithoutDigits:
                return "正负号后缺少数字。"
            case .invalidDigit(base: 2):
                return "二进制数只能包含 0 和 1，可在开头使用正负号。"
            case .invalidDigit(base: 8):
                return "八进制数只能包含 0–7，可在开头使用正负号。"
            case .invalidDigit(base: 10):
                return "十进制数只能包含 0–9，可在开头使用正负号。"
            case .invalidDigit(base: 16):
                return "十六进制数只能包含 0–9、A–F，可在开头使用正负号。"
            case .invalidDigit:
                return "输入包含当前进制不支持的字符。"
            case .inputTooLong(let maxDigits):
                return "输入数值最多支持 \(maxDigits) 位数字。"
            }
        }
    }

    public static func conversions(
        input: String,
        fromBase: Int
    ) -> Conversions? {
        try? validatedConversions(input: input, fromBase: fromBase)
    }

    public static func validatedConversions(
        input: String,
        fromBase: Int
    ) throws -> Conversions {
        conversions(from: try prepare(input: input, fromBase: fromBase))
    }

    public static func prepare(
        input: String,
        fromBase: Int
    ) throws -> PreparedInput {
        guard InputBase(rawValue: fromBase) != nil else {
            throw ValidationIssue.unsupportedBase
        }

        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ValidationIssue.emptyInput
        }

        var isNegative = false
        if let first = trimmed.first, first == "-" || first == "+" {
            isNegative = first == "-"
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else {
            throw ValidationIssue.signWithoutDigits
        }

        var digits: [Int] = []
        digits.reserveCapacity(min(trimmed.utf8.count, maximumInputDigitCount))
        var digitCount = 0

        for character in trimmed {
            guard let digit = digitValue(character), digit < fromBase else {
                throw ValidationIssue.invalidDigit(base: fromBase)
            }

            digitCount += 1
            guard digitCount <= maximumInputDigitCount else {
                throw ValidationIssue.inputTooLong(maxDigits: maximumInputDigitCount)
            }
            if digit != 0 || !digits.isEmpty { digits.append(digit) }
        }

        return PreparedInput(
            digitCount: digitCount,
            isNegative: isNegative && !digits.isEmpty,
            digits: digits,
            base: fromBase
        )
    }

    public static func conversions(from prepared: PreparedInput) -> Conversions {
        // 36 位恰好对应 12 位八进制、9 位十六进制。只需在二进制和十进制间换基一次。
        let binaryRadix = 1 << 36
        let decimalRadix = 100_000_000
        let isDecimal = prepared.base == 10
        let width = isDecimal ? 8 : 36 / prepared.base.trailingZeroBitCount
        var words: [Int] = []
        for end in stride(from: prepared.digits.count, to: 0, by: -width) {
            let chunk = prepared.digits[max(0, end - width)..<end]
            words.append(chunk.reduce(0) { $0 * prepared.base + $1 })
        }

        let binary = isDecimal ? convert(words, from: decimalRadix, to: binaryRadix) : words
        let decimal = isDecimal ? words : convert(words, from: binaryRadix, to: decimalRadix)
        let sign = prepared.isNegative ? "-" : ""
        func render(_ chunks: [Int], base: Int, width: Int) -> String {
            guard let first = chunks.last else { return "0" }
            var result = sign + String(first, radix: base, uppercase: true)
            result.reserveCapacity(chunks.count * width + sign.utf8.count)
            for chunk in chunks.dropLast().reversed() {
                let part = String(chunk, radix: base, uppercase: true)
                result += String(repeating: "0", count: width - part.utf8.count)
                result += part
            }
            return result
        }

        return Conversions(
            binary: render(binary, base: 2, width: 36),
            octal: render(binary, base: 8, width: 12),
            decimal: render(decimal, base: 10, width: 8),
            hex: render(binary, base: 16, width: 9)
        )
    }

    // 低位块在前。逐块乘加的最大中间值为 2^36 × 10^8 − 1，小于 Int64.max。
    private static func convert(_ words: [Int], from source: Int, to target: Int) -> [Int] {
        var result: [Int] = []
        for word in words.reversed() {
            var carry = word
            // 内层乘加不改变数组长度，进位在归还缓冲区后追加。
            result.withUnsafeMutableBufferPointer { digits in
                var i = 0
                while i < digits.count {
                    let value = digits[i] * source + carry
                    digits[i] = value % target
                    carry = value / target
                    i += 1
                }
            }
            while carry > 0 {
                result.append(carry % target)
                carry /= target
            }
        }
        return result
    }

    private static func digitValue(_ character: Character) -> Int? {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1 else {
            return nil
        }

        switch scalar.value {
        case 48...57:
            return Int(scalar.value - 48)
        case 65...70:
            return Int(scalar.value - 65 + 10)
        case 97...102:
            return Int(scalar.value - 97 + 10)
        default:
            return nil
        }
    }
}
