import Foundation

public enum CronScheduler {

    public struct CronFieldExplanation: Equatable, Sendable {
        public let label: String
        public let token: String
        public let explanation: String
        public let isWildcard: Bool

        public init(label: String, token: String, explanation: String, isWildcard: Bool) {
            self.label = label
            self.token = token
            self.explanation = explanation
            self.isWildcard = isWildcard
        }
    }

    public struct ScheduleFields {
        public let minutes: Set<Int>
        public let hours: Set<Int>
        public let daysOfMonth: Set<Int>
        public let months: Set<Int>
        public let weekdays: Set<Int>

        public init(minutes: Set<Int>, hours: Set<Int>, daysOfMonth: Set<Int>, months: Set<Int>, weekdays: Set<Int>) {
            self.minutes = minutes
            self.hours = hours
            self.daysOfMonth = daysOfMonth
            self.months = months
            self.weekdays = weekdays
        }
    }

    public static func resolveExpression(_ expression: String) -> String {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "@yearly", "@annually": return "0 0 1 1 *"
        case "@monthly": return "0 0 1 * *"
        case "@weekly": return "0 0 * * 0"
        case "@daily", "@midnight": return "0 0 * * *"
        case "@hourly": return "0 * * * *"
        case "@reboot": return ""
        default: return expression.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func parseFields(_ expression: String) -> ScheduleFields? {
        let parts = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5 else { return nil }

        guard let minutes = expandField(parts[0], min: 0, max: 59),
              let hours = expandField(parts[1], min: 0, max: 23),
              let daysOfMonth = expandField(parts[2], min: 1, max: 31),
              let months = expandField(parts[3], min: 1, max: 12, aliases: monthAliases),
              let weekdays = expandField(parts[4], min: 0, max: 7, aliases: weekdayAliases, field: .weekday)
        else { return nil }

        return ScheduleFields(
            minutes: minutes,
            hours: hours,
            daysOfMonth: daysOfMonth,
            months: months,
            weekdays: weekdays
        )
    }

    public static func validationMessage(_ expression: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "@reboot" {
            return nil
        }

        guard !trimmed.isEmpty else {
            return "请输入 cron 表达式。"
        }

        let resolved = resolveExpression(expression)

        if trimmed.hasPrefix("@"), resolved == trimmed {
            return "不支持的 @ 预设；可用 @yearly、@annually、@monthly、@weekly、@daily、@midnight、@hourly、@reboot。"
        }

        let parts = resolved.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5 else {
            return parts.count > 5
                ? "cron 表达式最多 5 个字段：分钟 小时 日 月 星期。"
                : "cron 表达式需要 5 个字段：分钟 小时 日 月 星期。"
        }

        let fieldSpecs: [(name: String, sample: String, min: Int, max: Int, values: Set<Int>?)] = [
            ("分钟", "0-59、*、列表、范围或 */步长", 0, 59, expandField(parts[0], min: 0, max: 59)),
            ("小时", "0-23、*、列表、范围或 */步长", 0, 23, expandField(parts[1], min: 0, max: 23)),
            ("日", "1-31、*、列表、范围或 */步长", 1, 31, expandField(parts[2], min: 1, max: 31)),
            ("月", "1-12 或 JAN-DEC", 1, 12, expandField(parts[3], min: 1, max: 12, aliases: monthAliases)),
            ("星期", "0-7 或 SUN-SAT，0 和 7 都表示周日", 0, 7, expandField(parts[4], min: 0, max: 7, aliases: weekdayAliases, field: .weekday))
        ]

        for (index, spec) in fieldSpecs.enumerated() where spec.values == nil {
            return invalidFieldMessage(
                value: parts[index],
                name: spec.name,
                sample: spec.sample,
                min: spec.min,
                max: spec.max
            )
        }

        return nil
    }

    private static func invalidFieldMessage(
        value: String,
        name: String,
        sample: String,
        min: Int,
        max: Int
    ) -> String {
        let stepParts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        if stepParts.count == 2,
           let step = Int(stepParts[1]),
           step <= 0 {
            return "\(name)字段的步长必须大于 0。"
        }

        for component in value.split(separator: ",") {
            let base = component.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let bounds = base.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            if bounds.count == 2,
               let lower = Int(bounds[0]),
               let upper = Int(bounds[1]),
               lower > upper {
                return "\(name)字段的范围起点不能大于终点。"
            }
        }

        let numericValues = value
            .split { !$0.isNumber }
            .compactMap { Int($0) }
        if numericValues.contains(where: { $0 < min || $0 > max }) {
            return "\(name)字段只支持 \(min)–\(max)。"
        }

        return "\(name)字段格式无效；支持 \(sample)。"
    }

    public static func nextRuns(
        _ expression: String,
        count: Int,
        after: Date,
        calendar localCalendar: Calendar
    ) -> [Date] {
        guard count > 0 else { return [] }
        guard let schedule = parseFastSchedule(expression) else { return [] }
        guard schedule.hourMask != 0, schedule.minuteMask != 0, schedule.monthMask != 0 else { return [] }

        var results: [Date] = []
        results.reserveCapacity(min(count, 256))

        let timeZone = localCalendar.timeZone
        let afterEpoch = after.timeIntervalSince1970
        let gregorianFastFloorDayIndex: Int64 = -141_000
        let gregorianFastCeilingDay = Double(Int64.max / 86_400 - 1)

        var currentOffsetSeconds = timeZone.secondsFromGMT(for: after)
        var nextOffsetChangeEpoch = timeZone.nextDaylightSavingTimeTransition(after: after)?.timeIntervalSince1970

        let horizonEpoch: Double
        let afterLocalUnix = afterEpoch + Double(currentOffsetSeconds)
        let afterDayFloat = floor(afterLocalUnix / 86_400.0)
        if nextOffsetChangeEpoch == nil,
           afterDayFloat.isFinite,
           afterDayFloat >= Double(gregorianFastFloorDayIndex),
           afterDayFloat <= gregorianFastCeilingDay {
            let afterDayIndex = Int64(afterDayFloat)
            let timeOfDay = afterLocalUnix - Double(afterDayIndex) * 86_400.0
            let civil = civilFromDays(afterDayIndex)
            let targetYear = civil.year + 5
            let targetDay = min(civil.day, daysInGregorianMonth(year: targetYear, month: civil.month))
            let horizonDayIndex = daysFromCivil(year: targetYear, month: civil.month, day: targetDay)
            horizonEpoch = Double(horizonDayIndex) * 86_400.0 - Double(currentOffsetSeconds) + timeOfDay
        } else {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            horizonEpoch = (calendar.date(byAdding: .year, value: 5, to: after) ?? after).timeIntervalSince1970
        }

        var localClock: Calendar?
        var cursorEpoch = afterEpoch
        let monthMask = schedule.monthMask
        let domMask = schedule.domMask
        let dowMask = schedule.dowMask
        let domWild = schedule.domWild
        let dowWild = schedule.dowWild
        let hourMask = schedule.hourMask
        let minuteMask = schedule.minuteMask

        while results.count < count, cursorEpoch < horizonEpoch {
            if let change = nextOffsetChangeEpoch, cursorEpoch >= change {
                let cursorDate = Date(timeIntervalSince1970: cursorEpoch)
                currentOffsetSeconds = timeZone.secondsFromGMT(for: cursorDate)
                if var clock = localClock {
                    guard let offsetZone = TimeZone(secondsFromGMT: currentOffsetSeconds) else { break }
                    clock.timeZone = offsetZone
                    localClock = clock
                }
                nextOffsetChangeEpoch = timeZone.nextDaylightSavingTimeTransition(after: cursorDate)?.timeIntervalSince1970
            }

            let intervalLimit = min(nextOffsetChangeEpoch ?? horizonEpoch, horizonEpoch)
            let localUnix = cursorEpoch + Double(currentOffsetSeconds)
            let dayFloat = floor(localUnix / 86_400.0)

            let dayStartEpoch: Double
            let dayEndEpoch: Double
            let month: Int
            let day: Int
            let weekday: Int
            var yearForMonthJump: Int?

            if dayFloat.isFinite,
               dayFloat >= Double(gregorianFastFloorDayIndex),
               dayFloat <= gregorianFastCeilingDay {
                let dayIndex = Int64(dayFloat)
                dayStartEpoch = Double(dayIndex * 86_400 - Int64(currentOffsetSeconds))
                dayEndEpoch = dayStartEpoch + 86_400.0
                let civil = civilFromDays(dayIndex)
                yearForMonthJump = civil.year
                month = civil.month
                day = civil.day
                let rawMod = (dayIndex + 4) % 7
                weekday = Int(rawMod >= 0 ? rawMod : rawMod + 7) + 1
            } else {
                if localClock == nil {
                    var clock = Calendar(identifier: .gregorian)
                    guard let offsetZone = TimeZone(secondsFromGMT: currentOffsetSeconds) else { break }
                    clock.timeZone = offsetZone
                    localClock = clock
                }
                let cursorDate = Date(timeIntervalSince1970: cursorEpoch)
                guard let clock = localClock,
                      let dayInterval = clock.dateInterval(of: .day, for: cursorDate) else { break }
                dayStartEpoch = dayInterval.start.timeIntervalSince1970
                dayEndEpoch = dayInterval.end.timeIntervalSince1970
                let comps = clock.dateComponents([.month, .day, .weekday], from: cursorDate)
                guard let m = comps.month, let d = comps.day, let w = comps.weekday else { break }
                month = m
                day = d
                weekday = w
            }

            let endEpoch = min(dayEndEpoch, intervalLimit)
            guard endEpoch > cursorEpoch else { break }

            if (monthMask & (1 << month)) == 0 {
                if let year = yearForMonthJump {
                    let remainingDays = daysInGregorianMonth(year: year, month: month) - day + 1
                    let nextMonthStart = dayStartEpoch + Double(remainingDays) * 86_400.0
                    cursorEpoch = min(nextMonthStart, intervalLimit)
                } else {
                    cursorEpoch = endEpoch
                }
                continue
            }

            let domHit = (domMask & (1 << day)) != 0
            let dowHit = (dowMask & (1 << weekday)) != 0
            let dayMatches: Bool
            if !domWild && !dowWild {
                dayMatches = domHit || dowHit
            } else {
                dayMatches = domHit && dowHit
            }

            if !dayMatches {
                cursorEpoch = endEpoch
                continue
            }

            let elapsed = cursorEpoch - dayStartEpoch
            let startHour = elapsed <= 0 ? 0 : Int(floor(elapsed / 3600.0))
            if startHour < 24 {
                var hBits = hourMask >> UInt32(startHour)
                while hBits != 0 {
                    let hour = startHour + hBits.trailingZeroBitCount
                    hBits &= hBits &- 1
                    let hourBase = dayStartEpoch + Double(hour * 3600)
                    if hourBase >= endEpoch { break }
                    var mBits = minuteMask
                    if hourBase < cursorEpoch {
                        let minNeeded = Int(floor((cursorEpoch - hourBase) / 60.0))
                        if minNeeded >= 60 { continue }
                        if minNeeded > 0 {
                            mBits &= ~((UInt64(1) << UInt64(minNeeded)) &- 1)
                        }
                    }
                    while mBits != 0 {
                        let minute = mBits.trailingZeroBitCount
                        mBits &= mBits &- 1
                        let dateEpoch = hourBase + Double(minute * 60)
                        if dateEpoch < cursorEpoch || dateEpoch <= afterEpoch { continue }
                        if dateEpoch >= endEpoch { break }
                        results.append(Date(timeIntervalSince1970: dateEpoch))
                        if results.count == count { return results }
                    }
                }
            }
            cursorEpoch = endEpoch
        }

        return results
    }

    private struct FastSchedule {
        let minuteMask: UInt64
        let hourMask: UInt32
        let domMask: UInt32
        let monthMask: UInt16
        let dowMask: UInt8
        let domWild: Bool
        let dowWild: Bool
    }

    private static func parseFastSchedule(_ expression: String) -> FastSchedule? {
        var mutable = expression
        let fastResult: FastSchedule?? = mutable.withUTF8 { bytes in
            let count = bytes.count
            var i = 0
            while i < count {
                if bytes[i] >= 0x80 { return nil }
                i += 1
            }

            var start = 0
            var end = count
            while start < end && isASCIIWhitespaceByte(bytes[start]) { start += 1 }
            while end > start && isASCIIWhitespaceByte(bytes[end - 1]) { end -= 1 }
            guard start < end else { return .some(nil) }

            if bytes[start] == UInt8(ascii: "@") {
                return .some(parseFastPreset(bytes, start: start, end: end))
            }

            var s0 = 0, e0 = 0, s1 = 0, e1 = 0, s2 = 0, e2 = 0, s3 = 0, e3 = 0, s4 = 0, e4 = 0
            var fieldIdx = 0
            var cur = start
            while cur < end {
                while cur < end && isASCIIWhitespaceByte(bytes[cur]) { cur += 1 }
                if cur >= end { break }
                let tokStart = cur
                while cur < end && !isASCIIWhitespaceByte(bytes[cur]) { cur += 1 }
                switch fieldIdx {
                case 0: s0 = tokStart; e0 = cur
                case 1: s1 = tokStart; e1 = cur
                case 2: s2 = tokStart; e2 = cur
                case 3: s3 = tokStart; e3 = cur
                case 4: s4 = tokStart; e4 = cur
                default: return .some(nil)
                }
                fieldIdx += 1
            }
            guard fieldIdx == 5 else { return .some(nil) }

            guard let minMask = parseFieldBitmask(bytes, start: s0, end: e0, min: 0, max: 59, aliasKind: 0),
                  let hrMask = parseFieldBitmask(bytes, start: s1, end: e1, min: 0, max: 23, aliasKind: 0),
                  let domMask64 = parseFieldBitmask(bytes, start: s2, end: e2, min: 1, max: 31, aliasKind: 0),
                  let monMask64 = parseFieldBitmask(bytes, start: s3, end: e3, min: 1, max: 12, aliasKind: 1),
                  let rawDowMask64 = parseFieldBitmask(bytes, start: s4, end: e4, min: 0, max: 7, aliasKind: 2)
            else { return .some(nil) }

            var dowMask: UInt8 = 0
            var tmpDow = rawDowMask64
            while tmpDow != 0 {
                let w = tmpDow.trailingZeroBitCount
                tmpDow &= tmpDow &- 1
                let normalized = (w == 0 || w == 7) ? 1 : (w + 1)
                if normalized >= 1 && normalized <= 7 {
                    dowMask |= UInt8(1 << normalized)
                }
            }

            return .some(FastSchedule(
                minuteMask: minMask,
                hourMask: UInt32(truncatingIfNeeded: hrMask),
                domMask: UInt32(truncatingIfNeeded: domMask64),
                monthMask: UInt16(truncatingIfNeeded: monMask64),
                dowMask: dowMask,
                domWild: bytes[s2] == UInt8(ascii: "*"),
                dowWild: bytes[s4] == UInt8(ascii: "*")
            ))
        }

        if let resolvedFast = fastResult {
            return resolvedFast
        }

        let resolved = resolveExpression(expression)
        guard !resolved.isEmpty else { return nil }
        let parts = resolved.split(whereSeparator: \.isWhitespace)
        guard parts.count == 5, let fields = parseFields(parts: parts) else { return nil }

        var minMask: UInt64 = 0
        for m in fields.minutes where (0...59).contains(m) { minMask |= UInt64(1) << UInt64(m) }
        var hrMask: UInt32 = 0
        for h in fields.hours where (0...23).contains(h) { hrMask |= UInt32(1) << UInt32(h) }
        var domMask: UInt32 = 0
        for d in fields.daysOfMonth where (1...31).contains(d) { domMask |= UInt32(1) << UInt32(d) }
        var monMask: UInt16 = 0
        for m in fields.months where (1...12).contains(m) { monMask |= UInt16(1) << UInt16(m) }
        var dowMask: UInt8 = 0
        for w in fields.weekdays {
            let normalized = (w == 0 || w == 7) ? 1 : (w + 1)
            if (1...7).contains(normalized) { dowMask |= UInt8(1 << normalized) }
        }
        return FastSchedule(
            minuteMask: minMask,
            hourMask: hrMask,
            domMask: domMask,
            monthMask: monMask,
            dowMask: dowMask,
            domWild: parts[2].hasPrefix("*"),
            dowWild: parts[4].hasPrefix("*")
        )
    }

    @inline(__always)
    private static func isASCIIWhitespaceByte(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    @inline(__always)
    private static func matchesASCIIPreset(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int, _ expected: StaticString) -> Bool {
        let len = expected.utf8CodeUnitCount
        guard end - start == len else { return false }
        return expected.withUTF8Buffer { exp in
            for k in 0..<len {
                let raw = bytes[start + k]
                let lower = (raw >= 0x41 && raw <= 0x5A) ? (raw | 0x20) : raw
                if lower != exp[k] { return false }
            }
            return true
        }
    }

    private static func parseFastPreset(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> FastSchedule? {
        let allDom: UInt32 = ((UInt32(1) << 31) &- 1) << 1
        let allMon: UInt16 = ((UInt16(1) << 12) &- 1) << 1
        let allDow: UInt8 = 0b1111_1110
        let allHours: UInt32 = (UInt32(1) << 24) &- 1
        if matchesASCIIPreset(bytes, start: start, end: end, "@yearly")
            || matchesASCIIPreset(bytes, start: start, end: end, "@annually") {
            return FastSchedule(minuteMask: 1, hourMask: 1, domMask: 1 << 1, monthMask: 1 << 1, dowMask: allDow, domWild: false, dowWild: true)
        }
        if matchesASCIIPreset(bytes, start: start, end: end, "@monthly") {
            return FastSchedule(minuteMask: 1, hourMask: 1, domMask: 1 << 1, monthMask: allMon, dowMask: allDow, domWild: false, dowWild: true)
        }
        if matchesASCIIPreset(bytes, start: start, end: end, "@weekly") {
            return FastSchedule(minuteMask: 1, hourMask: 1, domMask: allDom, monthMask: allMon, dowMask: 1 << 1, domWild: true, dowWild: false)
        }
        if matchesASCIIPreset(bytes, start: start, end: end, "@daily")
            || matchesASCIIPreset(bytes, start: start, end: end, "@midnight") {
            return FastSchedule(minuteMask: 1, hourMask: 1, domMask: allDom, monthMask: allMon, dowMask: allDow, domWild: true, dowWild: true)
        }
        if matchesASCIIPreset(bytes, start: start, end: end, "@hourly") {
            return FastSchedule(minuteMask: 1, hourMask: allHours, domMask: allDom, monthMask: allMon, dowMask: allDow, domWild: true, dowWild: true)
        }
        return nil
    }

    @inline(__always)
    private static func parseUnsignedASCIIInt(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Int? {
        guard start < end else { return nil }
        var value = 0
        var i = start
        while i < end {
            let b = bytes[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let d = Int(b - 0x30)
            if value > (Int.max - d) / 10 { return nil }
            value = value * 10 + d
            i += 1
        }
        return value
    }

    @inline(__always)
    private static func parseFieldTokenValue(
        _ bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        aliasKind: Int
    ) -> (value: Int, isSunAlias: Bool)? {
        let len = end - start
        if len == 3 && aliasKind != 0 {
            let c0 = bytes[start] & 0xDF
            let c1 = bytes[start + 1] & 0xDF
            let c2 = bytes[start + 2] & 0xDF
            let code = (UInt32(c0) << 16) | (UInt32(c1) << 8) | UInt32(c2)
            if aliasKind == 1 {
                switch code {
                case 0x4A414E: return (1, false)  // JAN
                case 0x464542: return (2, false)  // FEB
                case 0x4D4152: return (3, false)  // MAR
                case 0x415052: return (4, false)  // APR
                case 0x4D4159: return (5, false)  // MAY
                case 0x4A554E: return (6, false)  // JUN
                case 0x4A554C: return (7, false)  // JUL
                case 0x415547: return (8, false)  // AUG
                case 0x534550: return (9, false)  // SEP
                case 0x4F4354: return (10, false) // OCT
                case 0x4E4F56: return (11, false) // NOV
                case 0x444543: return (12, false) // DEC
                default: break
                }
            } else if aliasKind == 2 {
                switch code {
                case 0x53554E: return (0, true)   // SUN
                case 0x4D4F4E: return (1, false)  // MON
                case 0x545545: return (2, false)  // TUE
                case 0x574544: return (3, false)  // WED
                case 0x544855: return (4, false)  // THU
                case 0x465249: return (5, false)  // FRI
                case 0x534154: return (6, false)  // SAT
                default: break
                }
            }
        }
        guard let v = parseUnsignedASCIIInt(bytes, start: start, end: end) else { return nil }
        return (v, false)
    }

    private static func parseFieldBitmask(
        _ bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        min minVal: Int,
        max maxVal: Int,
        aliasKind: Int
    ) -> UInt64? {
        guard start < end else { return nil }
        if end - start == 1 && bytes[start] == UInt8(ascii: "*") {
            let width = maxVal - minVal + 1
            return ((UInt64(1) << UInt64(width)) &- 1) << UInt64(minVal)
        }

        var mask: UInt64 = 0
        var segStart = start
        while true {
            var segEnd = segStart
            while segEnd < end && bytes[segEnd] != UInt8(ascii: ",") { segEnd += 1 }
            guard segEnd > segStart else { return nil }

            var slashPos = -1
            var k = segStart
            while k < segEnd {
                if bytes[k] == UInt8(ascii: "/") { slashPos = k; break }
                k += 1
            }

            let baseEnd: Int
            let step: Int
            let hasStep: Bool
            if slashPos >= 0 {
                baseEnd = slashPos
                guard baseEnd > segStart else { return nil }
                guard let parsedStep = parseUnsignedASCIIInt(bytes, start: slashPos + 1, end: segEnd),
                      parsedStep > 0 else { return nil }
                step = parsedStep
                hasStep = true
            } else {
                baseEnd = segEnd
                step = 1
                hasStep = false
            }

            let rs: Int
            let re: Int
            if baseEnd - segStart == 1 && bytes[segStart] == UInt8(ascii: "*") {
                rs = minVal
                re = maxVal
            } else {
                var dashPos = -1
                var d = segStart
                while d < baseEnd {
                    if bytes[d] == UInt8(ascii: "-") { dashPos = d; break }
                    d += 1
                }
                if dashPos >= 0 {
                    guard let lo = parseFieldTokenValue(bytes, start: segStart, end: dashPos, aliasKind: aliasKind),
                          let hi = parseFieldTokenValue(bytes, start: dashPos + 1, end: baseEnd, aliasKind: aliasKind)
                    else { return nil }
                    var hiVal = hi.value
                    if aliasKind == 2 && hi.isSunAlias && lo.value > 0 {
                        hiVal = 7
                    }
                    guard lo.value <= hiVal else { return nil }
                    rs = lo.value
                    re = hiVal
                } else {
                    guard let single = parseFieldTokenValue(bytes, start: segStart, end: baseEnd, aliasKind: aliasKind)
                    else { return nil }
                    rs = single.value
                    re = hasStep ? maxVal : single.value
                }
            }

            guard rs >= minVal && re <= maxVal && rs <= re else { return nil }
            var c = rs
            while c <= re {
                mask |= UInt64(1) << UInt64(c)
                if step > re - c { break }
                c += step
            }

            if segEnd == end { break }
            segStart = segEnd + 1
        }

        return mask == 0 ? nil : mask
    }

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = UInt64(y - era * 400)
        let mp = UInt64(month > 2 ? month - 3 : month + 9)
        let doy = (153 * mp + 2) / 5 + UInt64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + Int64(doe) - 719_468
    }

    private static func parseFields(parts: [Substring]) -> ScheduleFields? {
        guard parts.count == 5,
              let minutes = expandField(String(parts[0]), min: 0, max: 59),
              let hours = expandField(String(parts[1]), min: 0, max: 23),
              let daysOfMonth = expandField(String(parts[2]), min: 1, max: 31),
              let months = expandField(String(parts[3]), min: 1, max: 12, aliases: monthAliases),
              let weekdays = expandField(String(parts[4]), min: 0, max: 7, aliases: weekdayAliases, field: .weekday)
        else { return nil }
        return ScheduleFields(
            minutes: minutes,
            hours: hours,
            daysOfMonth: daysOfMonth,
            months: months,
            weekdays: weekdays
        )
    }

    private static func civilFromDays(_ daysSinceEpoch: Int64) -> (year: Int, month: Int, day: Int) {
        let z = daysSinceEpoch + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = UInt64(z - era * 146_097)
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = Int64(yoe) + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (Int(y + (m <= 2 ? 1 : 0)), Int(m), Int(d))
    }

    private static func daysInGregorianMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0) && (year % 100 != 0 || year % 400 == 0)
            return leap ? 29 : 28
        default: return 30
        }
    }

    public static func explainField(_ part: String, index: Int) -> String {
        let unit = ["分钟", "小时", "日", "月", "星期"][index]

        if part == "*" {
            return index == 4 ? "每天" : "每\(unit)"
        }

        if part.hasPrefix("*/"), let step = Int(part.dropFirst(2)) {
            switch index {
            case 2: return "每月从 1 日起按 \(step) 日步长"
            case 3: return "每年从 1 月起按 \(step) 月步长"
            case 4: return "每周从周日起按 \(step) 日步长"
            default: return "每隔 \(step) \(unit)"
            }
        }

        if part.contains("/"), let slash = part.firstIndex(of: "/"),
           let step = Int(part[part.index(after: slash)...]) {
            let base = String(part[..<slash])
            let start = describeFieldExpression(base, index: index)
            switch index {
            case 2: return "每月从 \(start)起按 \(step) 日步长"
            case 3: return "每年从 \(start)起按 \(step) 月步长"
            case 4: return "每周从 \(start)起按 \(step) 日步长"
            default: return "从 \(start) 起，每隔 \(step) \(unit)"
            }
        }

        if part.contains("-"), let dash = part.firstIndex(of: "-") {
            let lo = String(part[..<dash])
            let hi = String(part[part.index(after: dash)...])
            return "\(describeFieldValue(lo, index: index)) 到 \(describeFieldValue(hi, index: index))"
        }

        if part.contains(",") {
            let items = part.split(separator: ",").map { describeFieldValue(String($0), index: index) }
            return items.joined(separator: "、")
        }

        return describeFieldValue(part, index: index)
    }

    public static func dayMatchingExplanation(_ expression: String) -> String? {
        let resolved = resolveExpression(expression)
        guard !resolved.isEmpty, validationMessage(expression) == nil else { return nil }

        let parts = resolved.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5,
              !isWildcard(parts[2]),
              !isWildcard(parts[4])
        else { return nil }

        return "日与星期字段同时受限时，任一字段匹配即运行"
    }

    public static func describeFieldValue(_ raw: String, index: Int) -> String {
        let normalizedRaw = raw.uppercased()

        if index == 3, let value = monthAliases[normalizedRaw] {
            return describeFieldValue(String(value), index: index)
        }

        if index == 4, let value = weekdayAliases[normalizedRaw] {
            return describeFieldValue(String(value), index: index)
        }

        guard let value = Int(raw) else { return raw }
        switch index {
        case 0: return "第 \(value) 分钟"
        case 1: return "\(value) 点"
        case 2: return "\(value) 号"
        case 3: return "\(value) 月"
        case 4:
            let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let normalized = value == 7 ? 0 : value
            return (0...6).contains(normalized) ? names[normalized] : raw
        default: return raw
        }
    }

    private static let fieldLabels = ["分钟 (0-59)", "小时 (0-23)", "日 (1-31)", "月 (1-12)", "星期 (0-7)"]

    public static func fieldExplanations(_ expression: String) -> [CronFieldExplanation]? {
        let resolved = resolveExpression(expression)
        guard !resolved.isEmpty, validationMessage(expression) == nil else { return nil }
        let parts = resolved.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5 else { return nil }
        return parts.enumerated().map { index, token in
            CronFieldExplanation(
                label: fieldLabels[index],
                token: token,
                explanation: explainField(token, index: index),
                isWildcard: token == "*"
            )
        }
    }

    public static func expressionSummary(_ expression: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "@reboot" else { return nil }
        guard validationMessage(expression) == nil else { return nil }
        let resolved = resolveExpression(expression)
        let parts = resolved.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5, let fields = parseFields(resolved) else { return nil }

        guard let time = describeTimeOfDay(
            rawHours: parts[1],
            rawMinutes: parts[0],
            hours: fields.hours,
            minutes: fields.minutes
        ) else { return nil }

        let domWildcard = isWildcard(parts[2])
        let dowWildcard = isWildcard(parts[4])
        let domCoverAll = fields.daysOfMonth.count == 31
        let dowCoverAll = Set(fields.weekdays.map { $0 == 7 ? 0 : $0 }).count == 7
        let month: String?
        if parts[3] == "*" || fields.months.count == 12 {
            month = nil
        } else if let described = describeMonth(months: fields.months) {
            month = described
        } else {
            return nil
        }

        if (domWildcard && !domCoverAll) || (dowWildcard && !dowCoverAll) {
            return nil
        }

        if let m = fields.months.first, fields.months.count == 1,
           dowWildcard, let d = fields.daysOfMonth.first, fields.daysOfMonth.count == 1 {
            return String(format: "每年 %d 月 %d 号 %@%@运行", m, d, time, time.contains(":") ? " " : "")
        }

        let day: String
        if domWildcard && dowWildcard {
            day = "每天"
        } else if domWildcard {
            if dowCoverAll {
                day = "每天"
            } else {
                guard let dowText = describeDayOfWeek(weekdays: fields.weekdays) else { return nil }
                day = dowText
            }
        } else if dowWildcard {
            if domCoverAll {
                day = "每天"
            } else {
                guard let domText = describeDayOfMonth(days: fields.daysOfMonth) else { return nil }
                day = month == nil ? "每月 \(domText)" : domText
            }
        } else if domCoverAll || dowCoverAll {
            day = "每天"
        } else {
            guard let domText = describeDayOfMonth(days: fields.daysOfMonth),
                  let dowText = describeDayOfWeek(weekdays: fields.weekdays) else { return nil }
            day = month == nil ? "每月 \(domText)或\(dowText)" : "\(domText)或\(dowText)"
        }

        let needsDaily = time.contains(":")
        let effectiveDay = needsDaily ? day : (day == "每天" ? nil : day)

        let spacing = time.contains(":") && !time.hasSuffix("每小时") ? " " : ""
        let dayConnector = day.hasPrefix("每") ? "" : " "
        switch (effectiveDay, month) {
        case (nil, nil):
            return "\(time)运行"
        case (let day?, nil):
            return "\(day) \(time)\(spacing)运行"
        case (nil, let month?):
            return "\(month)的\(time)\(spacing)运行"
        case (let day?, let month?):
            return "\(month)的\(dayConnector)\(day) \(time)\(spacing)运行"
        }
    }

    private static func describeTimeOfDay(
        rawHours: String,
        rawMinutes: String,
        hours: Set<Int>,
        minutes: Set<Int>
    ) -> String? {
        let hoursCoverAll = hours.count == 24
        let minutesCoverAll = minutes.count == 60

        if hoursCoverAll && minutesCoverAll { return "每分钟" }
        if hoursCoverAll {
            if let step = stepAfterStar(rawMinutes) { return "每隔 \(step) 分钟" }
            if minutes == [0] { return "每小时整点" }
            if minutes.count <= 4 {
                return "每小时第 \(numberList(minutes.sorted(), unit: "分"))"
            }
            return nil
        }
        if minutesCoverAll {
            guard let step = stepAfterStar(rawHours) else { return nil }
            return "每隔 \(step) 小时"
        }
        if minutes == [0], let step = stepAfterStar(rawHours) {
            return "每隔 \(step) 小时"
        }
        if minutes.count == 1, let minute = minutes.first {
            if hours.count <= 4 {
                return hours.sorted().map { String(format: "%02d:%02d", $0, minute) }.joined(separator: "、")
            }
            if minute == 0, isContiguous(hours) {
                return String(format: "%02d:00 至 %02d:00 每小时", hours.min() ?? 0, hours.max() ?? 0)
            }
            return nil
        }
        if hours.count * minutes.count <= 4 {
            var times: [String] = []
            for hour in hours.sorted() {
                for minute in minutes.sorted() {
                    times.append(String(format: "%02d:%02d", hour, minute))
                }
            }
            return times.joined(separator: "、")
        }
        return nil
    }

    private static func describeDayOfMonth(days: Set<Int>) -> String? {
        if days.count == 1, let only = days.first { return "\(only) 号" }
        if isContiguous(days) {
            return "\(days.min() ?? 0) 至 \(days.max() ?? 0) 号"
        }
        if days.count <= 4 {
            return days.sorted().map(String.init).joined(separator: "、") + " 号"
        }
        return nil
    }

    private static func describeDayOfWeek(weekdays: Set<Int>) -> String? {
        let shortNames = ["日", "一", "二", "三", "四", "五", "六"]
        let normalized = Set(weekdays.map { $0 == 7 ? 0 : $0 }).sorted()
        guard !normalized.isEmpty else { return nil }
        if normalized == [0, 6] { return "每周六、日" }
        if normalized.count == 1 { return "每周\(shortNames[normalized[0]])" }
        if isContiguous(Set(normalized)) {
            return "每周\(shortNames[normalized[0]])至周\(shortNames[normalized.last!])"
        }
        if normalized.count <= 3 {
            return "每周" + normalized.map { shortNames[$0] }.joined(separator: "、")
        }
        return nil
    }

    private static func describeMonth(months: Set<Int>) -> String? {
        if months.count == 1, let only = months.first { return "\(only) 月" }
        if isContiguous(months) {
            return "\(months.min() ?? 0) 至 \(months.max() ?? 0) 月"
        }
        if months.count <= 4 {
            return months.sorted().map(String.init).joined(separator: "、") + " 月"
        }
        return nil
    }

    private static func stepAfterStar(_ raw: String) -> Int? {
        guard raw.hasPrefix("*/") else { return nil }
        guard let step = Int(raw.dropFirst(2)) else { return nil }
        return step > 0 ? step : nil
    }

    private static func isContiguous(_ values: Set<Int>) -> Bool {
        guard let lowerBound = values.min(), let upperBound = values.max() else { return false }
        return upperBound - lowerBound + 1 == values.count
    }

    private static func numberList(_ values: [Int], unit: String) -> String {
        values.map(String.init).joined(separator: "、") + " " + unit
    }

    private enum CronFieldKind {
        case standard
        case weekday
    }

    private static func expandField(
        _ raw: String,
        min: Int,
        max: Int,
        aliases: [String: Int] = [:],
        field: CronFieldKind = .standard
    ) -> Set<Int>? {
        if raw == "*" { return Set(min...max) }
        var values: Set<Int> = []
        let segments = raw.uppercased().split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        for segment in segments {
            guard !segment.isEmpty else { return nil }
            let parts = segment.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard (1...2).contains(parts.count), !parts[0].isEmpty else { return nil }
            let step: Int
            if parts.count == 2 {
                guard let parsedStep = Int(parts[1]), parsedStep > 0 else { return nil }
                step = parsedStep
            } else {
                step = 1
            }
            let base = parts[0]
            let rs: Int, re: Int
            if base == "*" {
                rs = min; re = max
            } else if base.contains("-") {
                let b = base.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard b.count == 2,
                      let s = fieldValue(b[0], aliases: aliases),
                      var e = fieldValue(b[1], aliases: aliases) else { return nil }
                if field == .weekday, b[1] == "SUN", s > 0 {
                    e = 7
                }
                guard s <= e else { return nil }
                rs = s; re = e
            } else {
                guard let single = fieldValue(base, aliases: aliases) else { return nil }
                rs = single; re = parts.count == 2 ? max : single
            }
            guard rs >= min, re <= max, rs <= re else { return nil }
            var c = rs
            while c <= re {
                values.insert(c)
                guard step <= re - c else { break }
                c += step
            }
        }
        return values.isEmpty ? nil : values
    }

    private static func fieldValue(_ raw: String, aliases: [String: Int]) -> Int? {
        aliases[raw] ?? Int(raw)
    }

    private static func describeFieldExpression(_ raw: String, index: Int) -> String {
        if raw.contains("-"), let dash = raw.firstIndex(of: "-") {
            let lo = String(raw[..<dash])
            let hi = String(raw[raw.index(after: dash)...])
            return "\(describeFieldValue(lo, index: index)) 到 \(describeFieldValue(hi, index: index))"
        }

        return describeFieldValue(raw, index: index)
    }

    private static func isWildcard(_ raw: String) -> Bool {
        raw.hasPrefix("*")
    }

    private static let monthAliases: [String: Int] = [
        "JAN": 1,
        "FEB": 2,
        "MAR": 3,
        "APR": 4,
        "MAY": 5,
        "JUN": 6,
        "JUL": 7,
        "AUG": 8,
        "SEP": 9,
        "OCT": 10,
        "NOV": 11,
        "DEC": 12
    ]

    private static let weekdayAliases: [String: Int] = [
        "SUN": 0,
        "MON": 1,
        "TUE": 2,
        "WED": 3,
        "THU": 4,
        "FRI": 5,
        "SAT": 6
    ]
}
