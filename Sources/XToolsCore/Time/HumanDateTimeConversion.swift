import CoreFoundation
import Foundation

public struct HumanDateTimeComponents: Equatable, Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int
    public var second: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }
}

public enum HumanDateTimeConversion {
    package static let gregorianStartDate = Date.distantPast.addingTimeInterval(-366 * 86_400)

    public enum ParseFailure: Equatable, Sendable {
        case unrecognizedFormat
        case invalidComponents
        case nonexistentLocalTime
    }

    public enum ParseResult: Equatable, Sendable {
        case date(Date)
        case failure(ParseFailure)
    }

    public static func parseResult(fromText text: String, timeZone: TimeZone) -> ParseResult {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .failure(.unrecognizedFormat) }

        if let date = isoDate(from: value) {
            return .date(date)
        }

        guard let components = fixedFormatComponents(from: value) else {
            return .failure(.unrecognizedFormat)
        }

        switch parseResult(from: components, timeZone: timeZone) {
        case .date(let date):
            return .date(date)
        case .failure(.nonexistentLocalTime):
            return .failure(.nonexistentLocalTime)
        case .failure:
            return .failure(.unrecognizedFormat)
        }
    }

    public static func date(fromText text: String, timeZone: TimeZone) -> Date? {
        guard case .date(let date) = parseResult(fromText: text, timeZone: timeZone) else {
            return nil
        }
        return date
    }

    public static func parseResult(
        from components: HumanDateTimeComponents,
        timeZone: TimeZone
    ) -> ParseResult {
        guard (0...10000).contains(components.year),
              (1...12).contains(components.month),
              (1...31).contains(components.day),
              (0...23).contains(components.hour),
              (0...59).contains(components.minute),
              (0...59).contains(components.second) else {
            return .failure(.invalidComponents)
        }

        if components.year <= 1582 {
            let text = String(
                format: "%04d-%02d-%02d %02d:%02d:%02d",
                components.year, components.month, components.day, components.hour, components.minute, components.second
            )
            guard let date = fixedFormatter(timeZone: timeZone).date(from: text) else {
                return .failure(.invalidComponents)
            }
            return .date(date)
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var dateComponents = DateComponents()
        dateComponents.calendar = calendar
        dateComponents.timeZone = timeZone
        dateComponents.year = components.year
        dateComponents.month = components.month
        dateComponents.day = 1

        guard let firstOfMonth = calendar.date(from: dateComponents),
              let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth),
              dayRange.contains(components.day) else {
            return .failure(.invalidComponents)
        }

        dateComponents.day = components.day
        dateComponents.hour = components.hour
        dateComponents.minute = components.minute
        dateComponents.second = components.second

        guard dateComponents.isValidDate(in: calendar) else {
            return .failure(.nonexistentLocalTime)
        }

        guard let date = calendar.date(from: dateComponents) else {
            return .failure(.invalidComponents)
        }

        let resolved = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard resolved.year == components.year,
              resolved.month == components.month,
              resolved.day == components.day,
              resolved.hour == components.hour,
              resolved.minute == components.minute,
              resolved.second == components.second else {
            return .failure(.nonexistentLocalTime)
        }

        return .date(date)
    }

    public static func date(from components: HumanDateTimeComponents, timeZone: TimeZone) -> Date? {
        guard case .date(let date) = parseResult(from: components, timeZone: timeZone) else {
            return nil
        }
        return date
    }

    public static func components(from date: Date, timeZone: TimeZone) -> HumanDateTimeComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        if let year = components.year, year <= 1582,
           let historical = fixedFormatComponents(from: string(from: date, timeZone: timeZone)) {
            return historical
        }

        return HumanDateTimeComponents(
            year: components.year ?? 1,
            month: components.month ?? 1,
            day: components.day ?? 1,
            hour: components.hour ?? 0,
            minute: components.minute ?? 0,
            second: components.second ?? 0
        )
    }

    public static func string(from date: Date, timeZone: TimeZone) -> String {
        fixedFormatter(timeZone: timeZone).string(from: date)
    }

    private static func fixedFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.gregorianStartDate = gregorianStartDate
        formatter.dateFormat = "uuuu-MM-dd HH:mm:ss"
        formatter.isLenient = false
        return formatter
    }

    private static func fixedFormatComponents(from value: String) -> HumanDateTimeComponents? {
        let datePart: String
        var timePart: String?

        if let spaceIndex = value.firstIndex(of: " ") {
            datePart = String(value[..<spaceIndex])
            timePart = String(value[value.index(after: spaceIndex)...])
        } else if let separatorIndex = value.firstIndex(of: "T") {
            datePart = String(value[..<separatorIndex])
            timePart = String(value[value.index(after: separatorIndex)...])
        } else {
            datePart = value
        }

        let dateNumbers = datePart.split(separator: "-", omittingEmptySubsequences: false)
        guard dateNumbers.count == 3,
              dateNumbers[0].count == 4 || dateNumbers[0] == "10000",
              dateNumbers[1].count == 2,
              dateNumbers[2].count == 2,
              let year = Int(dateNumbers[0]),
              let month = Int(dateNumbers[1]),
              let day = Int(dateNumbers[2]) else {
            return nil
        }

        var hour = 0
        var minute = 0
        var second = 0
        if let timePart {
            let timeNumbers = timePart.split(separator: ":", omittingEmptySubsequences: false)
            guard timeNumbers.count == 3,
                  timeNumbers[0].count == 2,
                  timeNumbers[1].count == 2,
                  timeNumbers[2].count == 2,
                  let parsedHour = Int(timeNumbers[0]),
                  let parsedMinute = Int(timeNumbers[1]),
                  let parsedSecond = Int(timeNumbers[2]) else {
                return nil
            }
            hour = parsedHour
            minute = parsedMinute
            second = parsedSecond
        }

        return HumanDateTimeComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    }

    private static let isoCalendarDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.gregorianStartDate = gregorianStartDate
        formatter.dateFormat = "u-MM-dd"
        formatter.isLenient = false
        return formatter
    }()

    private static func isoDate(from value: String) -> Date? {
        guard let separator = value.firstIndex(of: "T") else { return nil }
        let clock = value[value.index(after: separator)...]
        guard isValidISOEndOfDay(clock) else { return nil }
        let source = value as CFString
        let date = parseCompleteISODate(source, options: .withInternetDateTime)
            ?? parseCompleteISODate(source, options: [.withInternetDateTime, .withFractionalSeconds])

        guard let date, isoCalendarDayFormatter.date(from: String(value[..<separator])) != nil else { return nil }
        return date
    }

    private static func isValidISOEndOfDay(_ clock: Substring) -> Bool {
        guard let colon = clock.firstIndex(of: ":"),
              clock[..<colon].lazy.compactMap(\.wholeNumberValue).drop(while: { $0 == 0 }).elementsEqual([2, 4])
        else { return true }
        let remainder = clock[clock.index(after: colon)...].prefix {
            $0.isNumber || $0.isWhitespace || ":.,".contains($0)
        }
        return !remainder.contains { character in
            character.wholeNumberValue.map { $0 != 0 } ?? false
        }
    }

    private static func parseCompleteISODate(_ source: CFString, options: CFISO8601DateFormatOptions) -> Date? {
        let length = CFStringGetLength(source)
        var consumed = CFRange(location: 0, length: length)
        guard let formatter = CFDateFormatterCreateISO8601Formatter(nil, options) else { return nil }
        CFDateFormatterSetProperty(formatter, CFDateFormatterKey.gregorianStartDate.rawValue, gregorianStartDate as CFDate)
        guard let date = CFDateFormatterCreateDateFromString(nil, formatter, source, &consumed),
              consumed.length == length else { return nil }
        return date as Date
    }
}
