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
            // 字节超限与行数超限是两种不同的原因，此前复用了 inputTooLarge 并填入
            // 0 行/0 行，既说不出真实规模也指不出是哪条限制被突破。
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
        // 带上实际规模与上限：只说「过大」既不说明差多少，也不说明该裁到多少。
        // 关联值此前从未被渲染，于是超限提示永远是同一句空话。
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

    /// 千分位分组。上限动辄七位数，直接输出 `12000000` 几乎无法一眼读准。
    /// 手写而非用 `formatted()`，是为了不依赖运行环境locale，保证文案在任意机器上一致。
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

    /// Internal instrumentation seam used to prove that comparison keys are
    /// created once per input line rather than inside the LCS matrix loop.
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

        // Reject oversized byte payloads before newline normalization or line
        // storage can duplicate the input in memory.
        try budget.validateInputBytes(
            leftByteCount: left.utf8.count,
            rightByteCount: right.utf8.count
        )
        try cancellation.check()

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

    /// Test-only unbounded display rows. Prefer `safeAlignedDiff` in production.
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

            // 若原始矩阵规模已在预算内则不启用步数截断（兼容小矩形严格预算测试）；
            // 超出矩形预算时不再直接拒算，改由线性空间 Myers 按实际探索步数受控执行。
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

            // 单遍将中间区段所有行整数化为 Int32 ID，使内层 Myers 比较退化为单条整数指令。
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
