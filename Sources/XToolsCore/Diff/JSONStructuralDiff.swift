import Foundation

public struct JSONDiffOptions: Equatable, Sendable {
    public let ignoreArrayOrder: Bool
    public let foldUnchanged: Bool

    public init(ignoreArrayOrder: Bool = false, foldUnchanged: Bool = false) {
        self.ignoreArrayOrder = ignoreArrayOrder
        self.foldUnchanged = foldUnchanged
    }
}

public enum JSONStructuralDiff {
    public enum Decision: Equatable, Sendable {
        case empty
        case invalid(String)
        case tooLarge(String)
        case comparable([DiffAlignedRow])
    }

    public struct PreparedResult: Equatable, Sendable {
        public let decision: Decision
        public let leftDisplayText: String?
        public let rightDisplayText: String?
        public let warning: String?

        init(
            decision: Decision,
            leftDisplayText: String? = nil,
            rightDisplayText: String? = nil,
            warning: String? = nil
        ) {
            self.decision = decision
            self.leftDisplayText = leftDisplayText
            self.rightDisplayText = rightDisplayText
            self.warning = warning
        }
    }

    private struct PreparedSide: Equatable, Sendable {
        let isEmpty: Bool
        let displayText: String?
        let exactIdentity: ExactUTF8Identity?
        let duplicateKeys: [String]
        let diagnostic: FormatDiagnostic?
    }

    public static func cancellablePreparedDiff(
        left: String,
        right: String,
        labels: JSONDiffValidation.SideLabels,
        options: JSONDiffOptions = JSONDiffOptions(),
        budget: LineDiffBudget = .standard,
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws -> PreparedResult {
        try cancellablePreparedDiff(
            left: left,
            right: right,
            labels: labels,
            options: options,
            budget: budget,
            shouldCancel: shouldCancel,
            parserDidStart: nil
        )
    }

    static func cancellablePreparedDiff(
        left: String,
        right: String,
        labels: JSONDiffValidation.SideLabels,
        options: JSONDiffOptions = JSONDiffOptions(),
        budget: LineDiffBudget = .standard,
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled },
        parserDidStart: (@Sendable () -> Void)?
    ) throws -> PreparedResult {
        let cancellation = CancellationChecker(shouldCancel: shouldCancel)
        try cancellation.check()

        do {
            try budget.validateInputBytes(
                leftByteCount: left.utf8.count,
                rightByteCount: right.utf8.count
            )
        } catch let error as LineDiffError {
            return PreparedResult(
                decision: .tooLarge(error.errorDescription ?? LineDiffError.inputTooLargeMessage)
            )
        }
        try cancellation.check()

        // Fused Rust single-FFI fast path (parallel format + in-Rust diff, zero intermediate round-trip!)
        if parserDidStart == nil,
           let fastPrepared = try fastRustStructuralDiff(
               left: left,
               right: right,
               labels: labels,
               options: options,
               budget: budget,
               cancellation: cancellation
           ) {
            return fastPrepared
        }

        let preparedLeft: PreparedSide
        let preparedRight: PreparedSide
        do {
            (preparedLeft, preparedRight) = try StructuredTextExecution.withCancellation(shouldCancel) {
                let left = try prepareSide(left, options: options, cancellation: cancellation, parserDidStart: parserDidStart)
                let right = try prepareSide(right, options: options, cancellation: cancellation, parserDidStart: parserDidStart)
                return (left, right)
            }
        } catch let error as StructuredTextResourceError {
            return PreparedResult(decision: .tooLarge(error.diagnostic.message))
        } catch JSONFormatting.FormattingError.resourceLimit(let diagnostic) {
            return PreparedResult(decision: .tooLarge(diagnostic.message))
        }

        switch JSONDiffValidation.decision(
            leftIsEmpty: preparedLeft.isEmpty,
            rightIsEmpty: preparedRight.isEmpty,
            leftDiagnostic: preparedLeft.diagnostic,
            rightDiagnostic: preparedRight.diagnostic,
            labels: labels
        ) {
        case .empty:
            return PreparedResult(decision: .empty)
        case .invalid(let message):
            return PreparedResult(decision: .invalid(message))
        case .comparable:
            try cancellation.check()
            let warning = JSONDiffValidation.comparisonWarning(
                leftHasDuplicateKeys: !preparedLeft.duplicateKeys.isEmpty,
                rightHasDuplicateKeys: !preparedRight.duplicateKeys.isEmpty,
                labels: labels
            )
            let commonResult = PreparedResult(
                decision: .comparable([]),
                leftDisplayText: preparedLeft.displayText,
                rightDisplayText: preparedRight.displayText,
                warning: warning
            )

            if let leftIdentity = preparedLeft.exactIdentity,
               let rightIdentity = preparedRight.exactIdentity,
               leftIdentity == rightIdentity {
                return commonResult
            }

            do {
                let rows = try LineDiffer.safeAlignedDiff(
                    left: preparedLeft.displayText ?? left,
                    right: preparedRight.displayText ?? right,
                    budget: budget,
                    shouldCancel: shouldCancel
                )
                return PreparedResult(
                    decision: .comparable(rows),
                    leftDisplayText: preparedLeft.displayText,
                    rightDisplayText: preparedRight.displayText,
                    warning: warning
                )
            } catch let error as LineDiffError {
                return PreparedResult(
                    decision: .tooLarge(error.errorDescription ?? LineDiffError.inputTooLargeMessage)
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return PreparedResult(decision: .tooLarge(LineDiffError.inputTooLargeMessage))
            }
        }
    }

    private static func prepareSide(
        _ text: String,
        options: JSONDiffOptions,
        cancellation: CancellationChecker,
        parserDidStart: (@Sendable () -> Void)?
    ) throws -> PreparedSide {
        try cancellation.check()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PreparedSide(
                isEmpty: true,
                displayText: nil,
                exactIdentity: nil,
                duplicateKeys: [],
                diagnostic: nil
            )
        }

        do {
            let result = try JSONFormatting.formatResult(
                trimmed,
                sortKeys: true,
                sortArrays: options.ignoreArrayOrder,
                indentWidth: 2,
                parserDidStart: parserDidStart
            )
            try cancellation.check()
            return PreparedSide(
                isEmpty: false,
                displayText: result.text,
                exactIdentity: result.exactTextIdentity,
                duplicateKeys: result.duplicateKeys,
                diagnostic: nil
            )
        } catch let error as JSONFormatting.FormattingError {
            guard case .invalidJSON(let diagnostic) = error else { throw error }
            return PreparedSide(
                isEmpty: false,
                displayText: nil,
                exactIdentity: nil,
                duplicateKeys: [],
                diagnostic: diagnostic
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as StructuredTextResourceError {
            throw error
        } catch {
            return PreparedSide(
                isEmpty: false,
                displayText: nil,
                exactIdentity: nil,
                duplicateKeys: [],
                diagnostic: FormatDiagnostic(formatName: "JSON", message: "JSON 语法错误")
            )
        }
    }

    private static func fastRustStructuralDiff(
        left: String,
        right: String,
        labels: JSONDiffValidation.SideLabels,
        options: JSONDiffOptions,
        budget: LineDiffBudget,
        cancellation: CancellationChecker
    ) throws -> PreparedResult? {
        guard left.utf8.count <= StructuredTextExecution.maximumInputBytes,
              right.utf8.count <= StructuredTextExecution.maximumInputBytes else {
            return nil
        }
        let res = RustCoreBridge.jsonStructuralDiff(
            left: left,
            right: right,
            sortArrays: options.ignoreArrayOrder,
            maxOutputBytes: StructuredTextExecution.outputByteLimit,
            maxLines: budget.maximumInputLinesPerSide,
            maxLCSCells: budget.maximumLCSCells
        )
        if res.code == -1 { throw CancellationError() }
        guard res.code == 0, res.payload.count >= 21 else { return nil }

        return try res.payload.withUnsafeBytes { raw -> PreparedResult? in
            guard let basePtr = raw.baseAddress else { return nil }
            var off = 0
            let identical = raw.load(fromByteOffset: off, as: UInt8.self) != 0
            off += 1

            func readDups() -> Bool? {
                guard off + 4 <= raw.count else { return nil }
                let count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                off += 4
                for _ in 0..<count {
                    guard off + 4 <= raw.count else { return nil }
                    let dLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                    off += 4
                    guard off + dLen <= raw.count else { return nil }
                    off += dLen
                }
                return count > 0
            }

            guard let leftHasDups = readDups(), let rightHasDups = readDups() else { return nil }

            guard off + 4 <= raw.count else { return nil }
            let lLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            off += 4
            guard off + lLen <= raw.count else { return nil }
            let lOff = off
            off += lLen

            guard off + 4 <= raw.count else { return nil }
            let rLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            off += 4
            guard off + rLen <= raw.count else { return nil }
            let rOff = off
            off += rLen

            guard off + 4 <= raw.count else { return nil }
            let diffLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            off += 4
            guard off + diffLen <= raw.count else { return nil }

            let lBytes = UnsafeBufferPointer(
                start: basePtr.advanced(by: lOff).assumingMemoryBound(to: UInt8.self),
                count: lLen
            )
            let rBytes = UnsafeBufferPointer(
                start: basePtr.advanced(by: rOff).assumingMemoryBound(to: UInt8.self),
                count: rLen
            )
            let leftText = String(decoding: lBytes, as: UTF8.self)
            let rightText = identical ? leftText : String(decoding: rBytes, as: UTF8.self)
            let warning = JSONDiffValidation.comparisonWarning(
                leftHasDuplicateKeys: leftHasDups,
                rightHasDuplicateKeys: rightHasDups,
                labels: labels
            )

            if identical {
                return PreparedResult(
                    decision: .comparable([]),
                    leftDisplayText: leftText,
                    rightDisplayText: rightText,
                    warning: warning
                )
            }

            let diffSlice = UnsafeRawBufferPointer(start: basePtr.advanced(by: off), count: diffLen)
            guard let rows = try LineDiffer.decodeRustAlignedRows(
                leftBytes: lBytes,
                rightBytes: rBytes,
                diffBytes: diffSlice,
                cancellation: cancellation
            ) else {
                return nil
            }
            return PreparedResult(
                decision: .comparable(rows),
                leftDisplayText: leftText,
                rightDisplayText: rightText,
                warning: warning
            )
        }
    }

}
