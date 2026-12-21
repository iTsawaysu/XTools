import Foundation

public enum TimestampInterpreter {
    private static let minimumSupportedEpochSeconds = -62_135_596_800.0
    private static let maximumSupportedEpochSeconds = 253_402_300_799.0
    private static let decimalLocale = Locale(identifier: "en_US_POSIX")

    public enum InputState: Equatable {
        case empty
        case incomplete
        case valid(Double)
        case invalid(ValidationIssue)
    }

    public enum ValidationIssue: LocalizedError, Equatable {
        case nonIntegerFormat
        case outOfRange
        case outOfRangePossiblyMilliseconds

        public var errorDescription: String? {
            switch self {
            case .nonIntegerFormat:
                return "Unix 时间戳只能包含整数秒，可在开头使用负号。"
            case .outOfRange:
                return "Unix 时间戳超出公元 1 年至 9999 年的支持范围。"
            case .outOfRangePossiblyMilliseconds:
                return "Unix 时间戳超出公元 1 年至 9999 年的支持范围；这可能是毫秒时间戳（本工具接受秒）。"
            }
        }
    }

    public static func evaluate(_ value: String) -> InputState {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed != "-" else { return .incomplete }
        guard isIntegerSecondsTimestamp(trimmed),
              let decimal = Decimal(string: trimmed, locale: decimalLocale) else {
            return .invalid(.nonIntegerFormat)
        }

        let seconds = NSDecimalNumber(decimal: decimal).doubleValue
        guard isSupportedEpochSeconds(seconds) else {
            return .invalid(
                looksLikeMillisecondTimestamp(trimmed)
                    ? .outOfRangePossiblyMilliseconds
                    : .outOfRange
            )
        }
        return .valid(seconds)
    }

    public static func wholeSecondText(for date: Date) -> String? {
        integerText(date.timeIntervalSince1970)
    }

    public static func millisecondText(for date: Date) -> String? {
        integerText(date.timeIntervalSince1970 * 1000)
    }

    public static func canonicalWholeSecondDate(for date: Date) -> Date? {
        let wholeSeconds = date.timeIntervalSince1970.rounded(.towardZero)
        guard isSupportedEpochSeconds(wholeSeconds) else { return nil }
        return Date(timeIntervalSince1970: wholeSeconds)
    }

    private static func isIntegerSecondsTimestamp(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        var index = value.utf8.startIndex
        if value.utf8[index] == UInt8(ascii: "-") {
            value.utf8.formIndex(after: &index)
            guard index < value.utf8.endIndex else { return false }
        }
        while index < value.utf8.endIndex {
            let byte = value.utf8[index]
            guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else {
                return false
            }
            value.utf8.formIndex(after: &index)
        }
        return true
    }

    private static func looksLikeMillisecondTimestamp(_ value: String) -> Bool {
        let digits = value.hasPrefix("-") ? String(value.dropFirst()) : value
        return (12...14).contains(digits.count)
    }

    private static func isSupportedEpochSeconds(_ value: Double) -> Bool {
        value.isFinite
            && value >= minimumSupportedEpochSeconds
            && value <= maximumSupportedEpochSeconds
    }

    private static func integerText(_ value: Double) -> String? {
        guard let integer = Int64(exactly: value.rounded(.towardZero)) else {
            return nil
        }
        return String(integer)
    }
}
