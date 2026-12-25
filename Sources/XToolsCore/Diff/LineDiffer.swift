import Foundation

public struct LineDiffBudget: Equatable, Sendable {
    public static let standard = LineDiffBudget(
        maximumLCSCells: 12_000_000,
        maximumInputBytesPerSide: 16_000_000,
        maximumInputLinesPerSide: 100_000
    )

    public let maximumLCSCells: Int
    public let maximumInputBytesPerSide: Int
    public let maximumInputLinesPerSide: Int

    public init(
        maximumLCSCells: Int,
        maximumInputBytesPerSide: Int = 16_000_000,
        maximumInputLinesPerSide: Int = 100_000
    ) {
        self.maximumLCSCells = max(1, maximumLCSCells)
        self.maximumInputBytesPerSide = max(1, maximumInputBytesPerSide)
        self.maximumInputLinesPerSide = max(1, maximumInputLinesPerSide)
    }

    func validateInputBytes(leftByteCount: Int, rightByteCount: Int) throws {
        guard leftByteCount <= maximumInputBytesPerSide,
              rightByteCount <= maximumInputBytesPerSide else {
            throw LineDiffError.inputBytesTooLarge(
                leftByteCount: leftByteCount,
                rightByteCount: rightByteCount,
                maximumBytesPerSide: maximumInputBytesPerSide
            )
        }
    }

    func validateInputLines(leftLineCount: Int, rightLineCount: Int) throws {
        guard leftLineCount <= maximumInputLinesPerSide,
              rightLineCount <= maximumInputLinesPerSide else {
            throw LineDiffError.inputTooLarge(
                leftLineCount: leftLineCount,
                rightLineCount: rightLineCount,
                maximumLCSCells: maximumLCSCells
            )
        }
    }

    public func validate(leftLineCount: Int, rightLineCount: Int) throws {
        guard let cellCount = Self.estimatedLCSCells(
            leftLineCount: leftLineCount,
            rightLineCount: rightLineCount
        ) else {
            throw LineDiffError.inputTooLarge(
                leftLineCount: leftLineCount,
                rightLineCount: rightLineCount,
                maximumLCSCells: maximumLCSCells
            )
        }

        guard cellCount <= maximumLCSCells else {
            throw LineDiffError.inputTooLarge(
                leftLineCount: leftLineCount,
                rightLineCount: rightLineCount,
                maximumLCSCells: maximumLCSCells
            )
        }
    }

    public static func estimatedLCSCells(leftLineCount: Int, rightLineCount: Int) -> Int? {
        let rows = leftLineCount.addingReportingOverflow(1)
        let columns = rightLineCount.addingReportingOverflow(1)
        guard !rows.overflow, !columns.overflow else { return nil }

        let cells = rows.partialValue.multipliedReportingOverflow(by: columns.partialValue)
        return cells.overflow ? nil : cells.partialValue
    }
}

public enum LineDiffError: Error, Equatable, LocalizedError, Sendable {
    case inputTooLarge(leftLineCount: Int, rightLineCount: Int, maximumLCSCells: Int)
    case inputBytesTooLarge(leftByteCount: Int, rightByteCount: Int, maximumBytesPerSide: Int)

    public static let inputTooLargeMessage = """
    对比内容过大，无法计算。
    """

    public var errorDescription: String? {
        switch self {
        case let .inputTooLarge(leftLineCount, rightLineCount, maximumLCSCells):
            return """
            对比内容过大：左侧 \(Self.grouped(leftLineCount)) 行、右侧 \(Self.grouped(rightLineCount)) 行，超过可计算的比对上限（\(Self.grouped(maximumLCSCells)) 个比对单元）。
            """
        case let .inputBytesTooLarge(leftByteCount, rightByteCount, maximumBytesPerSide):
            return """
            对比内容过大：左侧 \(Self.grouped(leftByteCount)) 字节、右侧 \(Self.grouped(rightByteCount)) 字节，单侧上限 \(Self.grouped(maximumBytesPerSide)) 字节。
            """
        }
    }

    private static func grouped(_ value: Int) -> String {
        let digits = String(value)
        guard digits.count > 3 else { return digits }

        var result = ""
        for (offset, character) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 {
                result.append(",")
            }
            result.append(character)
        }
        return result
    }
}

public struct TextDiffOptions: Equatable, Sendable {
    public var ignoreWhitespace: Bool
    public var ignoreCase: Bool

    public init(ignoreWhitespace: Bool = false, ignoreCase: Bool = false) {
        self.ignoreWhitespace = ignoreWhitespace
        self.ignoreCase = ignoreCase
    }
}

public enum LineDiffer {
    private struct LineInput: Sendable {
        let rawText: String
        let comparisonKey: ExactUTF8Identity
    }

    static func withoutCancellation<T>(
        _ operation: (CancellationChecker) throws -> T
    ) -> T {
        do {
            return try operation(.disabled)
        } catch {
            preconditionFailure("Non-cancellable diff path unexpectedly cancelled")
        }
    }

    public static func safeAlignedDiff(
        left: String,
        right: String,
        options: TextDiffOptions = TextDiffOptions(),
        budget: LineDiffBudget = .standard,
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws -> [DiffAlignedRow] {
        try safeAlignedDiff(
            left: left,
            right: right,
            options: options,
            budget: budget,
            shouldCancel: shouldCancel,
            comparisonKeyCreated: nil,
            lineCreated: nil
        )
    }

    static func safeAlignedDiff(
        left: String,
        right: String,
        options: TextDiffOptions = TextDiffOptions(),
        budget: LineDiffBudget = .standard,
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled },
        comparisonKeyCreated: (@Sendable () -> Void)?,
        lineCreated: (@Sendable () -> Void)? = nil
    ) throws -> [DiffAlignedRow] {
        let cancellation = CancellationChecker(shouldCancel: shouldCancel)
        try cancellation.check()

        guard !left.isEmpty || !right.isEmpty else {
            return []
        }

        try budget.validateInputBytes(
            leftByteCount: left.utf8.count,
            rightByteCount: right.utf8.count
        )
        try cancellation.check()

        // Zero-rejoin fast path: when default options and no test instrumentation hooks,
        // avoid prepareLines + ExactUTF8Identity + leftBuf/rightBuf re-concatenation + intermediate DiffDisplayLine.
        if !options.ignoreWhitespace && !options.ignoreCase && comparisonKeyCreated == nil && lineCreated == nil {
            if let fastRows = try fastRustAlignedDiff(
                left: left,
                right: right,
                budget: budget,
                cancellation: cancellation
            ) {
                return fastRows
            }
        }

        let leftLines = try scanDisplayLines(
            from: left,
            maximumLineCount: budget.maximumInputLinesPerSide,
            maximumLCSCells: budget.maximumLCSCells,
            cancellation: cancellation,
            lineCreated: lineCreated
        )
        let rightLines = try scanDisplayLines(
            from: right,
            maximumLineCount: budget.maximumInputLinesPerSide,
            maximumLCSCells: budget.maximumLCSCells,
            cancellation: cancellation,
            lineCreated: lineCreated
        )
        try budget.validateInputLines(
            leftLineCount: leftLines.count,
            rightLineCount: rightLines.count
        )

        let preparedLeft = try prepareLines(
            leftLines,
            options: options,
            cancellation: cancellation,
            comparisonKeyCreated: comparisonKeyCreated
        )
        let preparedRight = try prepareLines(
            rightLines,
            options: options,
            cancellation: cancellation,
            comparisonKeyCreated: comparisonKeyCreated
        )

        return try DiffAlignedRow.rows(
            from: displayDiff(
                leftLines: preparedLeft,
                rightLines: preparedRight,
                budget: budget,
                cancellation: cancellation
            ),
            cancellation: cancellation
        )
    }

    static func displayDiff(
        left: String,
        right: String,
        options: TextDiffOptions = TextDiffOptions()
    ) -> [DiffDisplayLine] {
        withoutCancellation {
            try displayDiff(
                leftLines: prepareLines(
                    try scanDisplayLines(
                        from: left,
                        maximumLineCount: .max,
                        maximumLCSCells: .max,
                        cancellation: $0,
                        lineCreated: nil
                    ),
                    options: options,
                    cancellation: $0,
                    comparisonKeyCreated: nil
                ),
                rightLines: prepareLines(
                    try scanDisplayLines(
                        from: right,
                        maximumLineCount: .max,
                        maximumLCSCells: .max,
                        cancellation: $0,
                        lineCreated: nil
                    ),
                    options: options,
                    cancellation: $0,
                    comparisonKeyCreated: nil
                ),
                budget: LineDiffBudget(maximumLCSCells: .max),
                cancellation: $0
            )
        }
    }

    private static func displayDiff(
        leftLines: [LineInput],
        rightLines: [LineInput],
        budget: LineDiffBudget,
        cancellation: CancellationChecker
    ) throws -> [DiffDisplayLine] {
        guard !leftLines.isEmpty || !rightLines.isEmpty else {
            return []
        }

        var prefixCount = 0
        while prefixCount < leftLines.count && prefixCount < rightLines.count
            && leftLines[prefixCount].comparisonKey == rightLines[prefixCount].comparisonKey {
            if prefixCount.isMultiple(of: 256) {
                try cancellation.check()
            }
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < (leftLines.count - prefixCount) && suffixCount < (rightLines.count - prefixCount)
            && leftLines[leftLines.count - 1 - suffixCount].comparisonKey
                == rightLines[rightLines.count - 1 - suffixCount].comparisonKey {
            if suffixCount.isMultiple(of: 256) {
                try cancellation.check()
            }
            suffixCount += 1
        }

        var result: [DiffDisplayLine] = []
        result.reserveCapacity(max(leftLines.count, rightLines.count))

        for i in 0..<prefixCount {
            if i.isMultiple(of: 256) {
                try cancellation.check()
            }
            result.append(DiffDisplayLine(
                kind: .unchanged,
                oldLineNumber: i + 1,
                newLineNumber: i + 1,
                leftText: leftLines[i].rawText,
                rightText: rightLines[i].rawText,
                indent: 0
            ))
        }

        let middleLeftCount = leftLines.count - prefixCount - suffixCount
        let middleRightCount = rightLines.count - prefixCount - suffixCount

        if middleLeftCount > 0 && middleRightCount == 0 {
            for i in 0..<middleLeftCount {
                try cancellation.check()
                result.append(DiffDisplayLine(
                    kind: .removed,
                    oldLineNumber: prefixCount + i + 1,
                    newLineNumber: nil,
                    leftText: leftLines[prefixCount + i].rawText,
                    rightText: nil,
                    indent: 0
                ))
            }
        } else if middleLeftCount == 0 && middleRightCount > 0 {
            for j in 0..<middleRightCount {
                try cancellation.check()
                result.append(DiffDisplayLine(
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: prefixCount + j + 1,
                    leftText: nil,
                    rightText: rightLines[prefixCount + j].rawText,
                    indent: 0
                ))
            }
        } else if middleLeftCount > 0 && middleRightCount > 0 {
            try cancellation.check()

            let rectFitsBudget: Bool = {
                guard let cells = LineDiffBudget.estimatedLCSCells(
                    leftLineCount: middleLeftCount,
                    rightLineCount: middleRightCount
                ) else { return false }
                return cells <= budget.maximumLCSCells
            }()
            let workLimit: Int? = rectFitsBudget ? nil : budget.maximumLCSCells

            let middleLeftStart = prefixCount
            let middleLeftEnd = leftLines.count - suffixCount
            let middleRightStart = prefixCount
            let middleRightEnd = rightLines.count - suffixCount

            // Fast Rust `imara-diff` Histogram path when within budget (linear time, zero Swift interner overhead)
            if workLimit == nil {
                var leftBuf = ""
                leftBuf.reserveCapacity(middleLeftCount * 32)
                for idx in middleLeftStart..<middleLeftEnd {
                    if idx > middleLeftStart { leftBuf.append("\n") }
                    leftBuf.append(leftLines[idx].comparisonKey.rawString)
                }
                var rightBuf = ""
                rightBuf.reserveCapacity(middleRightCount * 32)
                for idx in middleRightStart..<middleRightEnd {
                    if idx > middleRightStart { rightBuf.append("\n") }
                    rightBuf.append(rightLines[idx].comparisonKey.rawString)
                }
                let rustDiff = RustCoreBridge.diffLines(
                    left: leftBuf,
                    right: rightBuf,
                    ignoreWhitespace: false,
                    ignoreCase: false
                )
                if rustDiff.code == -1 { throw CancellationError() }
                if rustDiff.code == 0, rustDiff.data.count >= 4 {
                    try rustDiff.data.withUnsafeBytes { raw in
                        let opCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
                        guard raw.count >= 4 + opCount * 17 else { return }
                        for i in 0..<opCount {
                            if (i & 63) == 0 { try cancellation.check() }
                            let base = 4 + i * 17
                            let kind = raw.load(fromByteOffset: base, as: UInt8.self)
                            let ls = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 1, as: UInt32.self)))
                            let le = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 5, as: UInt32.self)))
                            let rs = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 9, as: UInt32.self)))
                            let re = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 13, as: UInt32.self)))
                            switch kind {
                            case 0:
                                let count = min(le - ls, re - rs)
                                for off in 0..<count {
                                    let lIdx = middleLeftStart + ls + off
                                    let rIdx = middleRightStart + rs + off
                                    guard lIdx < middleLeftEnd, rIdx < middleRightEnd else { break }
                                    result.append(DiffDisplayLine(
                                        kind: .unchanged,
                                        oldLineNumber: lIdx + 1,
                                        newLineNumber: rIdx + 1,
                                        leftText: leftLines[lIdx].rawText,
                                        rightText: rightLines[rIdx].rawText,
                                        indent: 0
                                    ))
                                }
                            case 1:
                                for off in ls..<min(le, middleLeftCount) {
                                    let lIdx = middleLeftStart + off
                                    result.append(DiffDisplayLine(
                                        kind: .removed,
                                        oldLineNumber: lIdx + 1,
                                        newLineNumber: nil,
                                        leftText: leftLines[lIdx].rawText,
                                        rightText: nil,
                                        indent: 0
                                    ))
                                }
                            case 2:
                                for off in rs..<min(re, middleRightCount) {
                                    let rIdx = middleRightStart + off
                                    result.append(DiffDisplayLine(
                                        kind: .added,
                                        oldLineNumber: nil,
                                        newLineNumber: rIdx + 1,
                                        leftText: nil,
                                        rightText: rightLines[rIdx].rawText,
                                        indent: 0
                                    ))
                                }
                            default:
                                break
                            }
                        }
                    }
                    for k in 0..<suffixCount {
                        if k.isMultiple(of: 256) { try cancellation.check() }
                        let leftIdx = leftLines.count - suffixCount + k
                        let rightIdx = rightLines.count - suffixCount + k
                        result.append(DiffDisplayLine(
                            kind: .unchanged,
                            oldLineNumber: leftIdx + 1,
                            newLineNumber: rightIdx + 1,
                            leftText: leftLines[leftIdx].rawText,
                            rightText: rightLines[rightIdx].rawText,
                            indent: 0
                        ))
                    }
                    return result
                }
            }

            var internTable: [ExactUTF8Identity: Int32] = [:]
            internTable.reserveCapacity(middleLeftCount + min(middleRightCount, 1024))
            var nextID: Int32 = 0

            var leftIDs: [Int32] = []
            leftIDs.reserveCapacity(middleLeftCount)
            for idx in middleLeftStart..<middleLeftEnd {
                if (idx - middleLeftStart).isMultiple(of: 256) { try cancellation.check() }
                let key = leftLines[idx].comparisonKey
                if let existing = internTable[key] {
                    leftIDs.append(existing)
                } else {
                    internTable[key] = nextID
                    leftIDs.append(nextID)
                    nextID += 1
                }
            }

            var rightIDs: [Int32] = []
            rightIDs.reserveCapacity(middleRightCount)
            for idx in middleRightStart..<middleRightEnd {
                if (idx - middleRightStart).isMultiple(of: 256) { try cancellation.check() }
                let key = rightLines[idx].comparisonKey
                if let existing = internTable[key] {
                    rightIDs.append(existing)
                } else {
                    internTable[key] = nextID
                    rightIDs.append(nextID)
                    nextID += 1
                }
            }

            let operations: [LinearMyersOperation]
            do {
                operations = try LinearMyersDiff.diff(
                    left: leftIDs,
                    right: rightIDs,
                    maxWorkUnits: workLimit,
                    cancellation: cancellation
                )
            } catch LinearMyersBudgetExceeded.exceeded {
                throw LineDiffError.inputTooLarge(
                    leftLineCount: middleLeftCount,
                    rightLineCount: middleRightCount,
                    maximumLCSCells: budget.maximumLCSCells
                )
            }

            for op in operations {
                try cancellation.check()
                switch op {
                case let .equal(leftRange, rightRange):
                    let count = leftRange.count
                    for offset in 0..<count {
                        if offset.isMultiple(of: 256) { try cancellation.check() }
                        let lIdx = middleLeftStart + leftRange.lowerBound + offset
                        let rIdx = middleRightStart + rightRange.lowerBound + offset
                        result.append(DiffDisplayLine(
                            kind: .unchanged,
                            oldLineNumber: lIdx + 1,
                            newLineNumber: rIdx + 1,
                            leftText: leftLines[lIdx].rawText,
                            rightText: rightLines[rIdx].rawText,
                            indent: 0
                        ))
                    }
                case let .removed(range):
                    for offset in range {
                        if offset.isMultiple(of: 256) { try cancellation.check() }
                        let lIdx = middleLeftStart + offset
                        result.append(DiffDisplayLine(
                            kind: .removed,
                            oldLineNumber: lIdx + 1,
                            newLineNumber: nil,
                            leftText: leftLines[lIdx].rawText,
                            rightText: nil,
                            indent: 0
                        ))
                    }
                case let .added(range):
                    for offset in range {
                        if offset.isMultiple(of: 256) { try cancellation.check() }
                        let rIdx = middleRightStart + offset
                        result.append(DiffDisplayLine(
                            kind: .added,
                            oldLineNumber: nil,
                            newLineNumber: rIdx + 1,
                            leftText: nil,
                            rightText: rightLines[rIdx].rawText,
                            indent: 0
                        ))
                    }
                }
            }
        }

        for k in 0..<suffixCount {
            if k.isMultiple(of: 256) {
                try cancellation.check()
            }
            let leftIdx = leftLines.count - suffixCount + k
            let rightIdx = rightLines.count - suffixCount + k
            result.append(DiffDisplayLine(
                kind: .unchanged,
                oldLineNumber: leftIdx + 1,
                newLineNumber: rightIdx + 1,
                leftText: leftLines[leftIdx].rawText,
                rightText: rightLines[rightIdx].rawText,
                indent: 0
            ))
        }

        return result
    }

    private static func prepareLines(
        _ lines: [String],
        options: TextDiffOptions,
        cancellation: CancellationChecker,
        comparisonKeyCreated: (@Sendable () -> Void)?
    ) throws -> [LineInput] {
        var prepared: [LineInput] = []
        prepared.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            if index.isMultiple(of: 256) {
                try cancellation.check()
            }
            prepared.append(LineInput(
                rawText: line,
                comparisonKey: comparisonKey(for: line, options: options)
            ))
            comparisonKeyCreated?()
        }
        return prepared
    }

    private static func comparisonKey(for line: String, options: TextDiffOptions) -> ExactUTF8Identity {
        var value = line
        if options.ignoreWhitespace {
            value = normalizeWhitespace(value)
        }
        if options.ignoreCase {
            value = value.folding(options: .caseInsensitive, locale: nil)
        }
        return ExactUTF8Identity(value)
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func fastRustAlignedDiff(
        left: String,
        right: String,
        budget: LineDiffBudget,
        cancellation: CancellationChecker
    ) throws -> [DiffAlignedRow]? {
        let rustDiff = RustCoreBridge.diffAlignedFast(
            left: left,
            right: right,
            maxLines: budget.maximumInputLinesPerSide,
            maxLCSCells: budget.maximumLCSCells
        )
        if rustDiff.code == -1 { throw CancellationError() }
        if rustDiff.code == 3 {
            throw LineDiffError.inputTooLarge(
                leftLineCount: budget.maximumInputLinesPerSide + 1,
                rightLineCount: budget.maximumInputLinesPerSide + 1,
                maximumLCSCells: budget.maximumLCSCells
            )
        }
        guard rustDiff.code == 0 else { return nil }

        var lMut = left
        var rMut = right
        return try lMut.withUTF8 { lBuf in
            try rMut.withUTF8 { rBuf in
                try rustDiff.data.withUnsafeBytes { raw in
                    try decodeRustAlignedRows(
                        leftBytes: lBuf,
                        rightBytes: rBuf,
                        diffBytes: raw,
                        cancellation: cancellation
                    )
                }
            }
        }
    }

    static func decodeRustAlignedRows(
        leftBytes: UnsafeBufferPointer<UInt8>,
        rightBytes: UnsafeBufferPointer<UInt8>,
        diffBytes raw: UnsafeRawBufferPointer,
        cancellation: CancellationChecker
    ) throws -> [DiffAlignedRow]? {
        guard raw.count >= 12 else { return nil }
        let lCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
        let rCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        let opCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        let lSpansOff = 12
        let rSpansOff = lSpansOff + lCount * 8
        let opsOff = rSpansOff + rCount * 8
        guard raw.count >= opsOff + opCount * 17 else { return nil }

        @inline(__always)
        func decodeLeft(_ idx: Int) -> String {
            let off = lSpansOff + idx * 8
            let s = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            let e = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
            return String(decoding: leftBytes[s..<e], as: UTF8.self)
        }

        @inline(__always)
        func decodeRight(_ idx: Int) -> String {
            let off = rSpansOff + idx * 8
            let s = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            let e = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
            return String(decoding: rightBytes[s..<e], as: UTF8.self)
        }

        var rows: [DiffAlignedRow] = []
        rows.reserveCapacity(max(lCount, rCount))
        var nextUUID = FastDiffRowUUID.reserve(count: lCount + rCount + 16)
        var pendingRemoved: [DiffDisplayLine] = []
        var pendingAdded: [DiffDisplayLine] = []

        func flushPending() throws {
            if pendingRemoved.isEmpty && pendingAdded.isEmpty { return }
            let paired = try DiffAlignedRow.pairedRows(
                removed: pendingRemoved,
                added: pendingAdded,
                cancellation: cancellation
            )
            rows.append(contentsOf: paired)
            pendingRemoved.removeAll(keepingCapacity: true)
            pendingAdded.removeAll(keepingCapacity: true)
        }

        for i in 0..<opCount {
            if (i & 63) == 0 { try cancellation.check() }
            let base = opsOff + i * 17
            let kind = raw.load(fromByteOffset: base, as: UInt8.self)
            let ls = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 1, as: UInt32.self)))
            let le = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 5, as: UInt32.self)))
            let rs = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 9, as: UInt32.self)))
            let re = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 13, as: UInt32.self)))
            switch kind {
            case 0:
                try flushPending()
                let count = min(le - ls, re - rs)
                for off in 0..<count {
                    if (off & 63) == 0 { try cancellation.check() }
                    let lIdx = ls + off
                    let rIdx = rs + off
                    // Unchanged line: decode ONCE and share String; omit eager segment array allocation!
                    let text = decodeLeft(lIdx)
                    let lCell = DiffAlignedCell(lineNumber: lIdx + 1, text: text, indent: 0, segments: nil)
                    let rCell = DiffAlignedCell(lineNumber: rIdx + 1, text: text, indent: 0, segments: nil)
                    rows.append(DiffAlignedRow(
                        id: FastDiffRowUUID.make(sequence: nextUUID),
                        kind: .unchanged,
                        left: lCell,
                        right: rCell
                    ))
                    nextUUID &+= 1
                }
            case 1:
                for lIdx in ls..<min(le, lCount) {
                    pendingRemoved.append(DiffDisplayLine(
                        id: FastDiffRowUUID.make(sequence: nextUUID),
                        kind: .removed,
                        oldLineNumber: lIdx + 1,
                        newLineNumber: nil,
                        leftText: decodeLeft(lIdx),
                        rightText: nil,
                        indent: 0
                    ))
                    nextUUID &+= 1
                }
            case 2:
                for rIdx in rs..<min(re, rCount) {
                    pendingAdded.append(DiffDisplayLine(
                        id: FastDiffRowUUID.make(sequence: nextUUID),
                        kind: .added,
                        oldLineNumber: nil,
                        newLineNumber: rIdx + 1,
                        leftText: nil,
                        rightText: decodeRight(rIdx),
                        indent: 0
                    ))
                    nextUUID &+= 1
                }
            default:
                break
            }
        }
        try flushPending()
        return rows
    }

    private static func scanDisplayLines(
        from text: String,
        maximumLineCount: Int,
        maximumLCSCells: Int,
        cancellation: CancellationChecker,
        lineCreated: (@Sendable () -> Void)?
    ) throws -> [String] {
        var lines: [String] = []
        try DiffSourceText.forEachLine(in: text, checkpoint: { try cancellation.check() }) { range, _ in
            guard lines.count < maximumLineCount else {
                throw LineDiffError.inputTooLarge(
                    leftLineCount: lines.count + 1,
                    rightLineCount: lines.count + 1,
                    maximumLCSCells: maximumLCSCells
                )
            }
            lines.append(String(text[range]))
            lineCreated?()
        }
        return lines
    }
}
