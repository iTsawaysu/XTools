import Foundation
import ICU

private struct ICURegexMatchContext {
    let totalStepLimit: Int32
    let shouldCancel: @Sendable () -> Bool
    var totalSteps: Int32 = 0
    var currentOperationSteps: Int32 = 0
    var cancelled = false

    mutating func canContinue() -> Bool {
        cancelled = shouldCancel()
        return !cancelled
    }
}

private func icuRegexMatchCallback(_ rawContext: UnsafeRawPointer?, _ steps: Int32) -> Int8 {
    guard let rawContext else {
        return 0
    }

    let context = UnsafeMutableRawPointer(mutating: rawContext)
        .assumingMemoryBound(to: ICURegexMatchContext.self)
    guard context.pointee.canContinue(), steps >= context.pointee.currentOperationSteps else {
        return 0
    }

    let delta = steps - context.pointee.currentOperationSteps
    context.pointee.currentOperationSteps = steps
    guard delta <= context.pointee.totalStepLimit - context.pointee.totalSteps else {
        return 0
    }

    context.pointee.totalSteps += delta
    return 1
}

private func icuRegexFindProgressCallback(_ rawContext: UnsafeRawPointer?, _: Int64) -> Int8 {
    guard let rawContext else { return 0 }
    let context = UnsafeMutableRawPointer(mutating: rawContext)
        .assumingMemoryBound(to: ICURegexMatchContext.self)
    return context.pointee.canContinue() ? 1 : 0
}

public enum RegexMatcher {
    public struct Preset: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let pattern: String
        public let flags: String
        public let examples: [Example]

        public var exampleText: String {
            examples.map(\.text).joined(separator: "\n")
        }

        public init(id: String, title: String, pattern: String, flags: String = "g", examples: [Example]) {
            self.id = id
            self.title = title
            self.pattern = pattern
            self.flags = flags
            self.examples = examples
        }
    }

    public struct Example: Equatable, Sendable {
        public let text: String
        public let shouldMatch: Bool

        public init(_ text: String, shouldMatch: Bool) {
            self.text = text
            self.shouldMatch = shouldMatch
        }
    }

    public struct Report: Equatable, Sendable {
        public let pattern: String
        public let flags: String
        public let matches: [Match]
        public let statistics: Statistics
    }

    public struct DisplayRange: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let usesUTF16: Bool

        public var unitSuffix: String { usesUTF16 ? " UTF-16" : "" }
        public var label: String { "[\(start), \(end))\(unitSuffix)" }

        fileprivate init(start: Int, end: Int, utf16Range: NSRange?, hasPartialCharacterBoundary: Bool) {
            if hasPartialCharacterBoundary, let utf16Range {
                self.start = utf16Range.location
                self.end = NSMaxRange(utf16Range)
                usesUTF16 = true
            } else {
                self.start = start
                self.end = end
                usesUTF16 = false
            }
        }
    }

    public struct Match: Equatable, Sendable {
        public let value: String
        public let index: Int
        public let end: Int
        public let captures: [Capture]
        public let groups: [Capture]
        public let utf16Range: NSRange?
        public let hasPartialCharacterBoundary: Bool

        public var displayRange: DisplayRange {
            DisplayRange(start: index, end: end, utf16Range: utf16Range,
                         hasPartialCharacterBoundary: hasPartialCharacterBoundary)
        }

        init(value: String, index: Int, end: Int, captures: [Capture], groups: [Capture],
             utf16Range: NSRange? = nil, hasPartialCharacterBoundary: Bool = false) {
            self.value = value
            self.index = index
            self.end = end
            self.captures = captures
            self.groups = groups
            self.utf16Range = utf16Range
            self.hasPartialCharacterBoundary = hasPartialCharacterBoundary
        }
    }

    public struct Capture: Equatable, Sendable {
        public let name: String
        public let value: String
        public let start: Int
        public let end: Int
        public let utf16Range: NSRange?
        public let hasPartialCharacterBoundary: Bool

        public var displayRange: DisplayRange {
            DisplayRange(start: start, end: end, utf16Range: utf16Range,
                         hasPartialCharacterBoundary: hasPartialCharacterBoundary)
        }

        public init(name: String, value: String, start: Int, end: Int, utf16Range: NSRange? = nil,
                    hasPartialCharacterBoundary: Bool = false) {
            self.name = name
            self.value = value
            self.start = start
            self.end = end
            self.utf16Range = utf16Range
            self.hasPartialCharacterBoundary = hasPartialCharacterBoundary
        }
    }

    public struct Statistics: Equatable, Sendable {
        public let matchCount: Int
        public let captureCount: Int
        public let namedGroupCount: Int
        public let matchedCharacterCount: Int
    }

    public struct Budget: Equatable, Sendable {
        public static let standard = Budget(
            maxPatternUTF16Length: 16_384,
            maxTextUTF16Length: 500_000,
            matchTimeLimit: 500,
            backtrackStackLimitBytes: 8 * 1_024 * 1_024,
            maxMatchCount: 10_000,
            maxCaptureCount: 50_000,
            maxResultUTF16Length: 2_000_000
        )

        public let maxPatternUTF16Length: Int
        public let maxTextUTF16Length: Int
        public let matchTimeLimit: Int32
        public let backtrackStackLimitBytes: Int32
        public let maxMatchCount: Int
        public let maxCaptureCount: Int
        public let maxResultUTF16Length: Int

        public init(
            maxPatternUTF16Length: Int,
            maxTextUTF16Length: Int,
            matchTimeLimit: Int32,
            backtrackStackLimitBytes: Int32,
            maxMatchCount: Int,
            maxCaptureCount: Int = 50_000,
            maxResultUTF16Length: Int = 2_000_000
        ) {
            precondition(maxPatternUTF16Length > 0)
            precondition(maxTextUTF16Length > 0)
            precondition(matchTimeLimit > 0)
            precondition(backtrackStackLimitBytes > 0)
            precondition(maxMatchCount > 0)
            precondition(maxCaptureCount > 0)
            precondition(maxResultUTF16Length > 0)

            self.maxPatternUTF16Length = maxPatternUTF16Length
            self.maxTextUTF16Length = maxTextUTF16Length
            self.matchTimeLimit = matchTimeLimit
            self.backtrackStackLimitBytes = backtrackStackLimitBytes
            self.maxMatchCount = maxMatchCount
            self.maxCaptureCount = maxCaptureCount
            self.maxResultUTF16Length = maxResultUTF16Length
        }
    }

    public enum MatcherError: Error, Equatable, LocalizedError, Sendable {
        case unsupportedFlag(String)
        case compatibilityBoundary(String)
        case invalidPattern(String)
        case patternTooLong
        case textTooLong
        case timeLimitExceeded
        case stackLimitExceeded
        case resourceLimitExceeded
        case matchCountLimitExceeded
        case captureCountLimitExceeded
        case resultSizeLimitExceeded
        case internalFailure

        public var errorDescription: String? {
            switch self {
            case .unsupportedFlag(let flag):
                return "不支持的正则标志：\(flag)。当前支持 g、i、m、s、x。"
            case .compatibilityBoundary(let message):
                return message
            case .invalidPattern(let message):
                return message
            case .patternTooLong:
                return "正则表达式过长。"
            case .textTooLong:
                return "测试文本过长。"
            case .timeLimitExceeded:
                return "正则表达式计算量过大。"
            case .stackLimitExceeded, .resourceLimitExceeded:
                return "正则表达式计算量过大。"
            case .matchCountLimitExceeded:
                return "匹配结果过多。"
            case .captureCountLimitExceeded:
                return "捕获结果过多。"
            case .resultSizeLimitExceeded:
                return "匹配结果内容过多。"
            case .internalFailure:
                return "正则匹配失败。"
            }
        }
    }

    public static func analyze(
        pattern: String,
        in text: String,
        flags: String = "g",
        budget: Budget = .standard
    ) throws -> Report {
        try analyze(pattern: pattern, in: text, flags: flags, budget: budget, cancelMatching: { Task.isCancelled })
    }

    static func analyze(
        pattern: String,
        in text: String,
        flags: String = "g",
        budget: Budget = .standard,
        cancelMatching: @escaping @Sendable () -> Bool
    ) throws -> Report {
        try Task.checkCancellation()
        let normalizedFlags = try normalizeFlags(flags)
        guard !pattern.isEmpty else {
            return Report(pattern: pattern, flags: normalizedFlags, matches: [], statistics: emptyStatistics)
        }

        guard pattern.utf16.count <= budget.maxPatternUTF16Length else {
            throw MatcherError.patternTooLong
        }
        guard text.utf16.count <= budget.maxTextUTF16Length else {
            throw MatcherError.textTooLong
        }

        let namedGroups = namedCaptureNames(in: pattern)
        let matches = try executeMatches(
            pattern: pattern,
            text: text,
            flags: normalizedFlags,
            namedGroups: namedGroups,
            budget: budget,
            cancelMatching: cancelMatching
        )

        return Report(
            pattern: pattern,
            flags: normalizedFlags,
            matches: matches,
            statistics: Statistics(
                matchCount: matches.count,
                captureCount: matches.reduce(0) { $0 + $1.captures.count },
                namedGroupCount: matches.reduce(0) { $0 + $1.groups.count },
                matchedCharacterCount: matches.reduce(0) { $0 + $1.value.count }
            )
        )
    }

    public static func summaryText(for report: Report) -> String {
        guard !report.matches.isEmpty else {
            return "匹配到 0 处"
        }

        var lines = ["匹配到 \(report.statistics.matchCount) 处", ""]
        for (index, match) in report.matches.enumerated() {
            lines.append("匹配 #\(index + 1)：范围 \(match.displayRange.label)；文本 \(match.value)")

            for capture in match.captures {
                lines.append("  捕获 \(capture.name)：范围 \(capture.displayRange.label)；文本 \(capture.value)")
            }

            for group in match.groups {
                lines.append("  命名组 \(group.name)：范围 \(group.displayRange.label)；文本 \(group.value)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func tryRustMatches(
        pattern: String,
        text: String,
        flags: String,
        budget: Budget,
        cancelMatching: @escaping @Sendable () -> Bool
    ) throws -> [Match]? {
        if cancelMatching() { throw CancellationError() }
        // Respect explicit custom ICU step/stack budgets when callers tighten them for limit testing
        if budget.matchTimeLimit != Budget.standard.matchTimeLimit
            || budget.backtrackStackLimitBytes != Budget.standard.backtrackStackLimitBytes {
            return nil
        }
        // ICU DOTALL (s) treats CRLF as a single '.' unit; delegate only when 's' flag AND '\r' are both present.
        if flags.contains("s") && text.utf8.contains(0x0D) {
            return nil
        }
        let res = RustCoreBridge.regexAnalyze(
            pattern: pattern,
            flags: flags,
            text: text,
            maxMatches: budget.maxMatchCount,
            maxCaptures: budget.maxCaptureCount
        )
        if res.code == -1 || cancelMatching() { throw CancellationError() }
        if res.code == 3 { throw MatcherError.matchCountLimitExceeded }
        if res.code == 4 { throw MatcherError.captureCountLimitExceeded }
        guard res.code == 0, res.data.count >= 16 else { return nil }

        let utf8Count = text.utf8.count
        // Pure ASCII without CR guarantees byteOffset == utf16Offset == Character offset (CRLF is 1 Character!).
        let isPureASCII = text.utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D }

        // Build exact byte -> (charOffset, utf16Offset, isCharBoundary) map when non-ASCII or CR is present
        var charByByte: [Int] = []
        var utf16ByByte: [Int] = []
        var isCharBoundary: [Bool] = []
        if !isPureASCII {
            charByByte = [Int](repeating: 0, count: utf8Count + 1)
            utf16ByByte = [Int](repeating: 0, count: utf8Count + 1)
            isCharBoundary = [Bool](repeating: false, count: utf8Count + 1)
            var byteOff = 0
            var charOff = 0
            var u16Off = 0
            for ch in text {
                isCharBoundary[byteOff] = true
                for scalar in ch.unicodeScalars {
                    let sbLen = scalar.utf8.count
                    let suLen = scalar.utf16.count
                    for k in 0..<sbLen {
                        charByByte[byteOff + k] = charOff
                        utf16ByByte[byteOff + k] = u16Off
                    }
                    byteOff += sbLen
                    u16Off += suLen
                }
                charOff += 1
            }
            isCharBoundary[utf8Count] = true
            charByByte[utf8Count] = charOff
            utf16ByByte[utf8Count] = u16Off
        }

        var textCopy = text
        return try textCopy.withUTF8 { textBytes -> [Match]? in
            return try res.data.withUnsafeBytes { raw -> [Match]? in
                let matchCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
                let groupSlotCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self)))
                var off = 16
                var groupNames: [String] = []
                groupNames.reserveCapacity(groupSlotCount)
                for _ in 0..<groupSlotCount {
                    guard off + 4 <= raw.count else { return nil }
                    let nLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                    off += 4
                    guard off + nLen <= raw.count else { return nil }
                    let nb = UnsafeBufferPointer(
                        start: raw.baseAddress!.advanced(by: off).assumingMemoryBound(to: UInt8.self),
                        count: nLen
                    )
                    groupNames.append(String(decoding: nb, as: UTF8.self))
                    off += nLen
                }

                var matches: [Match] = []
                matches.reserveCapacity(matchCount)
                var resultUTF16Budget = 0

                func sliceString(_ s: Int, _ e: Int) -> String {
                    guard s < e, e <= textBytes.count else { return "" }
                    let buf = UnsafeBufferPointer(start: textBytes.baseAddress!.advanced(by: s), count: e - s)
                    return String(decoding: buf, as: UTF8.self)
                }

                for i in 0..<matchCount {
                    if (i & 255) == 0, cancelMatching() { throw CancellationError() }
                    guard off + 12 <= raw.count else { return nil }
                    let mStart = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                    let mEnd = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
                    let capCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self)))
                    off += 12

                    let mVal = sliceString(mStart, mEnd)
                    let mU16Start = isPureASCII ? mStart : utf16ByByte[mStart]
                    let mU16End = isPureASCII ? mEnd : utf16ByByte[mEnd]
                    resultUTF16Budget += (mU16End - mU16Start)
                    if resultUTF16Budget > budget.maxResultUTF16Length {
                        throw MatcherError.resultSizeLimitExceeded
                    }
                    let mCharStart = isPureASCII ? mStart : charByByte[mStart]
                    let mCharEnd = isPureASCII ? mEnd : charByByte[mEnd]
                    let mPartial = !isPureASCII && (!isCharBoundary[mStart] || !isCharBoundary[mEnd])

                    var captures: [Capture] = []
                    var named: [Capture] = []
                    captures.reserveCapacity(capCount)
                    for _ in 0..<capCount {
                        guard off + 12 <= raw.count else { return nil }
                        let slot = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                        let cStart = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
                        let cEnd = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self)))
                        off += 12

                        let cVal = sliceString(cStart, cEnd)
                        let cU16Start = isPureASCII ? cStart : utf16ByByte[cStart]
                        let cU16End = isPureASCII ? cEnd : utf16ByByte[cEnd]
                        resultUTF16Budget += (cU16End - cU16Start)
                        if resultUTF16Budget > budget.maxResultUTF16Length {
                            throw MatcherError.resultSizeLimitExceeded
                        }
                        let cCharStart = isPureASCII ? cStart : charByByte[cStart]
                        let cCharEnd = isPureASCII ? cEnd : charByByte[cEnd]
                        let cPartial = !isPureASCII && (!isCharBoundary[cStart] || !isCharBoundary[cEnd])
                        let cRange = NSRange(location: cU16Start, length: cU16End - cU16Start)

                        captures.append(Capture(
                            name: "\(slot)",
                            value: cVal,
                            start: cCharStart,
                            end: cCharEnd,
                            utf16Range: cRange,
                            hasPartialCharacterBoundary: cPartial
                        ))
                        if slot >= 1 && slot <= groupNames.count {
                            let gName = groupNames[slot - 1]
                            if !gName.isEmpty {
                                named.append(Capture(
                                    name: gName,
                                    value: cVal,
                                    start: cCharStart,
                                    end: cCharEnd,
                                    utf16Range: cRange,
                                    hasPartialCharacterBoundary: cPartial
                                ))
                            }
                        }
                    }

                    matches.append(Match(
                        value: mVal,
                        index: mCharStart,
                        end: mCharEnd,
                        captures: captures,
                        groups: named,
                        utf16Range: NSRange(location: mU16Start, length: mU16End - mU16Start),
                        hasPartialCharacterBoundary: mPartial
                    ))
                }
                return matches
            }
        }
    }

    private static let emptyStatistics = Statistics(
        matchCount: 0,
        captureCount: 0,
        namedGroupCount: 0,
        matchedCharacterCount: 0
    )

    public static func normalizeFlagsForUI(_ flags: String) -> String {
        let preferredOrder = Array("gimsx")
        let uniqueFlags = flags.reduce(into: [Character]()) { result, flag in
            if !flag.isWhitespace, !result.contains(flag) {
                result.append(flag)
            }
        }
        let orderedKnownFlags = preferredOrder.filter { uniqueFlags.contains($0) }
        let unknownFlags = uniqueFlags.filter { !preferredOrder.contains($0) }
        return String(orderedKnownFlags + unknownFlags)
    }

    private static func normalizeFlags(_ flags: String) throws -> String {
        let supportedFlags = Set("gimsx")
        var normalized: [Character] = []

        for flag in flags where !flag.isWhitespace {
            guard supportedFlags.contains(flag) else {
                throw MatcherError.unsupportedFlag(String(flag))
            }
            if !normalized.contains(flag) {
                normalized.append(flag)
            }
        }

        return String(normalized)
    }

    private static func executeMatches(
        pattern: String,
        text: String,
        flags: String,
        namedGroups: [String],
        budget: Budget,
        cancelMatching: @escaping @Sendable () -> Bool
    ) throws -> [Match] {
        // Hybrid DFA fast path (Rust `regex`): linear time, immune to catastrophic backtracking.
        // Returns nil on code == 2 (lookaround/backrefs/invalid pattern -> exact ICU diagnostics).
        if let rustMatches = try tryRustMatches(
            pattern: pattern,
            text: text,
            flags: flags,
            budget: budget,
            cancelMatching: cancelMatching
        ) {
            return rustMatches
        }

        let patternUTF16 = Array(pattern.utf16)
        let textUTF16 = Array(text.utf16)

        return try patternUTF16.withUnsafeBufferPointer { patternBuffer in
            try textUTF16.withUnsafeBufferPointer { textBuffer in
                var createStatus = U_ZERO_ERROR
                let expression = uregex_open(
                    patternBuffer.baseAddress,
                    Int32(patternBuffer.count),
                    expressionFlags(for: flags),
                    nil,
                    &createStatus
                )
                guard !isICUFailure(createStatus), let expression else {
                    if let expression {
                        uregex_close(expression)
                    }
                    throw matcherError(for: createStatus, pattern: pattern, compiling: true)
                }
                var expressionNeedsClose = true
                defer {
                    if expressionNeedsClose {
                        uregex_close(expression)
                    }
                }

                var setupStatus = U_ZERO_ERROR
                uregex_setText(expression, textBuffer.baseAddress, Int32(textBuffer.count), &setupStatus)
                uregex_setTimeLimit(expression, budget.matchTimeLimit, &setupStatus)
                uregex_setStackLimit(expression, budget.backtrackStackLimitBytes, &setupStatus)
                let groupCount = Int(uregex_groupCount(expression, &setupStatus))
                guard !isICUFailure(setupStatus), groupCount >= 0 else {
                    throw matcherError(for: setupStatus, pattern: pattern)
                }

                var namedGroupNumbers: [(String, Int32)] = []
                for name in namedGroups {
                    try Task.checkCancellation()
                    let nameUTF16 = Array(name.utf16)
                    var groupStatus = U_ZERO_ERROR
                    let groupNumber = nameUTF16.withUnsafeBufferPointer { buffer in
                        uregex_groupNumberFromName(
                            expression,
                            buffer.baseAddress,
                            Int32(buffer.count),
                            &groupStatus
                        )
                    }
                    if groupStatus == U_REGEX_INVALID_CAPTURE_GROUP_NAME {
                        continue
                    }
                    guard !isICUFailure(groupStatus), groupNumber > 0 else {
                        throw matcherError(for: groupStatus, pattern: pattern)
                    }
                    namedGroupNumbers.append((name, groupNumber))
                }

                var matchContext = ICURegexMatchContext(
                    totalStepLimit: budget.matchTimeLimit,
                    shouldCancel: cancelMatching
                )
                let boundaries = textUTF16.contains { $0 > 0x7F || $0 == 0x0D }
                    ? try UTF16BoundaryTable(of: text)
                    : nil
                return try withUnsafeMutablePointer(to: &matchContext) { context in
                    defer {
                        uregex_close(expression)
                        expressionNeedsClose = false
                    }

                    var callbackStatus = U_ZERO_ERROR
                    uregex_setMatchCallback(
                        expression,
                        icuRegexMatchCallback,
                        UnsafeRawPointer(context),
                        &callbackStatus
                    )
                    uregex_setFindProgressCallback(
                        expression,
                        icuRegexFindProgressCallback,
                        UnsafeRawPointer(context),
                        &callbackStatus
                    )
                    guard !isICUFailure(callbackStatus) else {
                        throw matcherError(for: callbackStatus, pattern: pattern)
                    }

                    var matches: [Match] = []
                    var captures: [Capture] = []
                    var groups: [Capture] = []
                    var captureCount = 0
                    var resultUTF16Length = 0
                    var hasStarted = false

                    func accountForResult(_ capture: Capture, isCapture: Bool) throws {
                        if isCapture {
                            guard captureCount < budget.maxCaptureCount else {
                                throw MatcherError.captureCountLimitExceeded
                            }
                            captureCount += 1
                        }

                        let valueLength = capture.value.utf16.count
                        guard valueLength <= budget.maxResultUTF16Length - resultUTF16Length else {
                            throw MatcherError.resultSizeLimitExceeded
                        }
                        resultUTF16Length += valueLength
                    }

                    while true {
                        try Task.checkCancellation()
                        context.pointee.currentOperationSteps = 0
                        var findStatus = U_ZERO_ERROR
                        let found: Int8
                        if hasStarted {
                            found = uregex_findNext(expression, &findStatus)
                        } else {
                            hasStarted = true
                            found = uregex_find(expression, 0, &findStatus)
                        }
                        if context.pointee.cancelled { throw CancellationError() }
                        try Task.checkCancellation()
                        guard !isICUFailure(findStatus) else {
                            throw matcherError(for: findStatus, pattern: pattern)
                        }
                        guard found != 0 else {
                            break
                        }
                        guard matches.count < budget.maxMatchCount else {
                            throw MatcherError.matchCountLimitExceeded
                        }

                        guard let fullMatch = try capture(
                            name: "0",
                            groupNumber: 0,
                            expression: expression,
                            in: textUTF16,
                            boundaries: boundaries
                        ) else {
                            throw MatcherError.internalFailure
                        }
                        try accountForResult(fullMatch, isCapture: false)

                        captures.removeAll(keepingCapacity: true)
                        if groupCount > 0 {
                            for index in 1...groupCount {
                                if index & 1_023 == 0 { try Task.checkCancellation() }
                                if let capture = try capture(
                                    name: "\(index)",
                                    groupNumber: Int32(index),
                                    expression: expression,
                                    in: textUTF16,
                                    boundaries: boundaries
                                ) {
                                    try accountForResult(capture, isCapture: true)
                                    captures.append(capture)
                                }
                            }
                        }

                        groups.removeAll(keepingCapacity: true)
                        for (name, groupNumber) in namedGroupNumbers {
                            if let capture = try capture(
                                name: name,
                                groupNumber: groupNumber,
                                expression: expression,
                                in: textUTF16,
                                boundaries: boundaries
                            ) {
                                try accountForResult(capture, isCapture: true)
                                groups.append(capture)
                            }
                        }

                        matches.append(
                            Match(
                                value: fullMatch.value,
                                index: fullMatch.start,
                                end: fullMatch.end,
                                captures: captures.withUnsafeBufferPointer { Array($0) },
                                groups: groups.withUnsafeBufferPointer { Array($0) },
                                utf16Range: fullMatch.utf16Range,
                                hasPartialCharacterBoundary: fullMatch.hasPartialCharacterBoundary
                            )
                        )

                        if !flags.contains("g") {
                            break
                        }
                    }

                    return matches
                }
            }
        }
    }

    private struct UTF16BoundaryTable {
        let utf16Offsets: [Int]

        init(of text: String) throws {
            var offsets = [0]
            var offset = 0
            for character in text {
                if offsets.count & 1_023 == 0 { try Task.checkCancellation() }
                offset += character.utf16.count
                offsets.append(offset)
            }
            utf16Offsets = offsets
        }

        func characterOffset(atUTF16Offset offset: Int) -> Int {
            var low = 0
            var high = utf16Offsets.count
            while low < high {
                let mid = low + (high - low) / 2
                if utf16Offsets[mid] <= offset { low = mid + 1 } else { high = mid }
            }
            return low - 1
        }
    }

    private static func capture(
        name: String,
        groupNumber: Int32,
        expression: OpaquePointer,
        in textUTF16: [UInt16],
        boundaries: UTF16BoundaryTable?
    ) throws -> Capture? {
        var status = U_ZERO_ERROR
        let start = Int(uregex_start(expression, groupNumber, &status))
        let end = Int(uregex_end(expression, groupNumber, &status))
        guard !isICUFailure(status) else {
            throw matcherError(for: status, pattern: "")
        }
        guard start >= 0, end >= start else { return nil }
        guard end <= textUTF16.count else { throw MatcherError.internalFailure }
        if boundaries != nil {
            func splitsSurrogate(at offset: Int) -> Bool {
                offset > 0 && offset < textUTF16.count
                    && (0xD800...0xDBFF).contains(textUTF16[offset - 1])
                    && (0xDC00...0xDFFF).contains(textUTF16[offset])
            }
            guard !splitsSurrogate(at: start), !splitsSurrogate(at: end) else {
                throw MatcherError.internalFailure
            }
        }
        let characterStart = boundaries?.characterOffset(atUTF16Offset: start) ?? start
        let characterEnd = boundaries?.characterOffset(atUTF16Offset: end) ?? end
        let hasPartialCharacterBoundary: Bool
        if let boundaries {
            hasPartialCharacterBoundary = boundaries.utf16Offsets[characterStart] != start
                || boundaries.utf16Offsets[characterEnd] != end
        } else {
            hasPartialCharacterBoundary = false
        }
        return Capture(
            name: name,
            value: String(decoding: textUTF16[start..<end], as: UTF16.self),
            start: characterStart,
            end: characterEnd,
            utf16Range: NSRange(location: start, length: end - start),
            hasPartialCharacterBoundary: hasPartialCharacterBoundary
        )
    }

    private static func expressionFlags(for flags: String) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains("i") { result |= UInt32(UREGEX_CASE_INSENSITIVE.rawValue) }
        if flags.contains("m") { result |= UInt32(UREGEX_MULTILINE.rawValue) }
        if flags.contains("s") { result |= UInt32(UREGEX_DOTALL.rawValue) }
        if flags.contains("x") { result |= UInt32(UREGEX_COMMENTS.rawValue) }
        return result
    }

    private static func isICUFailure(_ status: UErrorCode) -> Bool {
        status.rawValue > U_ZERO_ERROR.rawValue
    }

    private static func matcherError(
        for status: UErrorCode,
        pattern: String,
        compiling: Bool = false
    ) -> MatcherError {
        switch status {
        case U_REGEX_TIME_OUT, U_REGEX_STOPPED_BY_CALLER:
            return .timeLimitExceeded
        case U_REGEX_STACK_OVERFLOW:
            return .stackLimitExceeded
        case U_MEMORY_ALLOCATION_ERROR:
            return .resourceLimitExceeded
        default:
            if compiling,
               status.rawValue >= U_REGEX_INTERNAL_ERROR.rawValue,
               status.rawValue < U_REGEX_ERROR_LIMIT.rawValue {
                return classifyPatternError(for: pattern)
            }
            return .internalFailure
        }
    }

}
