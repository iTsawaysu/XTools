import Foundation

extension DiffAlignedRow {
    static func row(from line: DiffDisplayLine) -> DiffAlignedRow {
        let kind = alignedKind(from: line.kind)
        let left = line.oldLineNumber.map {
            DiffAlignedCell(lineNumber: $0, text: line.leftText ?? "", indent: line.indent)
        } ?? cellIfStructure(line, side: .left)
        let right = line.newLineNumber.map {
            DiffAlignedCell(lineNumber: $0, text: line.rightText ?? "", indent: line.indent)
        } ?? cellIfStructure(line, side: .right)

        return DiffAlignedRow(id: line.id, kind: kind, left: left, right: right)
    }

    static func pairedRows(
        removed: [DiffDisplayLine],
        added: [DiffDisplayLine],
        cancellation: CancellationChecker
    ) throws -> [DiffAlignedRow] {
        try cancellation.check()
        guard !removed.isEmpty else {
            var rows: [DiffAlignedRow] = []
            rows.reserveCapacity(added.count)
            for line in added {
                try cancellation.check()
                rows.append(addedRow(from: line))
            }
            return rows
        }

        guard !added.isEmpty else {
            var rows: [DiffAlignedRow] = []
            rows.reserveCapacity(removed.count)
            for line in removed {
                try cancellation.check()
                rows.append(removedRow(from: line))
            }
            return rows
        }

        if removed.count == 1, added.count == 1 {
            return [try changedRow(
                leftLine: removed[0],
                rightLine: added[0],
                cancellation: cancellation
            )]
        }

        guard usesDynamicChangeAlignment(removedCount: removed.count, addedCount: added.count) else {
            var rows: [DiffAlignedRow] = []
            rows.reserveCapacity(removed.count + added.count)
            for line in removed {
                try cancellation.check()
                rows.append(removedRow(from: line))
            }
            for line in added {
                try cancellation.check()
                rows.append(addedRow(from: line))
            }
            return rows
        }

        let steps = try alignedChangeSteps(
            removed: removed,
            added: added,
            cancellation: cancellation
        )
        return try steps.map { step in
            try cancellation.check()
            switch step {
            case .removed(let index):
                return removedRow(from: removed[index])
            case .added(let index):
                return addedRow(from: added[index])
            case .changed(let removedIndex, let addedIndex):
                return try changedRow(
                    leftLine: removed[removedIndex],
                    rightLine: added[addedIndex],
                    cancellation: cancellation
                )
            }
        }
    }

    static func removedRow(from line: DiffDisplayLine) -> DiffAlignedRow {
        DiffAlignedRow(
            kind: .removed,
            left: DiffAlignedCell(
                lineNumber: line.oldLineNumber,
                text: line.leftText ?? line.text,
                indent: line.indent,
                segments: [DiffTextSegment(text: line.leftText ?? line.text, kind: .removed)]
            ),
            right: nil
        )
    }

    static func addedRow(from line: DiffDisplayLine) -> DiffAlignedRow {
        DiffAlignedRow(
            kind: .added,
            left: nil,
            right: DiffAlignedCell(
                lineNumber: line.newLineNumber,
                text: line.rightText ?? line.text,
                indent: line.indent,
                segments: [DiffTextSegment(text: line.rightText ?? line.text, kind: .added)]
            )
        )
    }

    static func changedRow(
        leftLine: DiffDisplayLine,
        rightLine: DiffDisplayLine,
        cancellation: CancellationChecker
    ) throws -> DiffAlignedRow {
        let segments = try inlineSegments(
            left: leftLine.text,
            right: rightLine.text,
            cancellation: cancellation
        )

        return DiffAlignedRow(
            kind: .changed,
            left: DiffAlignedCell(
                lineNumber: leftLine.oldLineNumber,
                text: leftLine.text,
                indent: leftLine.indent,
                segments: segments.left
            ),
            right: DiffAlignedCell(
                lineNumber: rightLine.newLineNumber,
                text: rightLine.text,
                indent: rightLine.indent,
                segments: segments.right
            )
        )
    }

    enum ChangeAlignmentStep {
        case removed(Int)
        case added(Int)
        case changed(Int, Int)
    }

    static let maximumDynamicChangeAlignmentCells = 250_000
    static let minimumLinePairSimilarity = 0.58
    static let highConfidenceLinePairSimilarity = 0.72
    static let minimumSimilarityForLCSProbe = 0.45
    static let maximumLineSimilarityLCSCells = 4_096

    static func usesDynamicChangeAlignment(removedCount: Int, addedCount: Int) -> Bool {
        let product = removedCount.multipliedReportingOverflow(by: addedCount)
        guard !product.overflow else {
            return false
        }

        return product.partialValue <= maximumDynamicChangeAlignmentCells
    }

    static func alignedChangeSteps(
        removed: [DiffDisplayLine],
        added: [DiffDisplayLine],
        cancellation: CancellationChecker
    ) throws -> [ChangeAlignmentStep] {
        try cancellation.check()
        var tokenInterner = TokenInterner()

        var removedProfiles: [LinePairingProfile] = []
        removedProfiles.reserveCapacity(removed.count)
        for line in removed {
            try cancellation.check()
            removedProfiles.append(linePairingProfile(for: line.text, interner: &tokenInterner))
        }

        var addedProfiles: [LinePairingProfile] = []
        addedProfiles.reserveCapacity(added.count)
        for line in added {
            try cancellation.check()
            addedProfiles.append(linePairingProfile(for: line.text, interner: &tokenInterner))
        }

        let rCount = removed.count
        let aCount = added.count
        let strideCols = aCount + 1
        // 扁平化一维连续数组，消除锯齿二维数组的堆分配与指针追踪开销。
        var costs = [Double](repeating: 0.0, count: (rCount + 1) * strideCols)
        // 0 = removed, 1 = added, 2 = changed
        var decisions = [UInt8](repeating: 0, count: (rCount + 1) * strideCols)

        for removedIndex in stride(from: rCount - 1, through: 0, by: -1) {
            if removedIndex.isMultiple(of: 256) { try cancellation.check() }
            let idx = removedIndex * strideCols + aCount
            costs[idx] = Double(rCount - removedIndex)
            decisions[idx] = 0
        }

        for addedIndex in stride(from: aCount - 1, through: 0, by: -1) {
            if addedIndex.isMultiple(of: 256) { try cancellation.check() }
            let idx = rCount * strideCols + addedIndex
            costs[idx] = Double(aCount - addedIndex)
            decisions[idx] = 1
        }

        // 复用单个滚动行缓冲，避免回退 LCS 探针产生任何堆分配。
        var lcsScratch = [Int32]()

        for removedIndex in stride(from: rCount - 1, through: 0, by: -1) {
            try cancellation.check()
            let leftProfile = removedProfiles[removedIndex]
            let rowBase = removedIndex * strideCols
            let nextRowBase = (removedIndex + 1) * strideCols
            for addedIndex in stride(from: aCount - 1, through: 0, by: -1) {
                if addedIndex.isMultiple(of: 64) {
                    try cancellation.check()
                }
                var bestCost = 1.0 + costs[nextRowBase + addedIndex]
                var bestCode: UInt8 = 0

                let insertionCost = 1.0 + costs[rowBase + addedIndex + 1]
                if insertionCost < bestCost {
                    bestCost = insertionCost
                    bestCode = 1
                }

                let similarity = fastLinePairSimilarity(
                    left: leftProfile,
                    right: addedProfiles[addedIndex],
                    lcsScratch: &lcsScratch
                )
                if similarity >= minimumLinePairSimilarity {
                    let replacementCost = lineReplacementCost(similarity: similarity)
                        + costs[nextRowBase + addedIndex + 1]
                    if replacementCost <= bestCost {
                        bestCost = replacementCost
                        bestCode = 2
                    }
                }

                costs[rowBase + addedIndex] = bestCost
                decisions[rowBase + addedIndex] = bestCode
            }
        }

        var steps: [ChangeAlignmentStep] = []
        steps.reserveCapacity(max(rCount, aCount))
        var removedIndex = 0
        var addedIndex = 0

        while removedIndex < rCount || addedIndex < aCount {
            if (removedIndex + addedIndex).isMultiple(of: 256) { try cancellation.check() }
            let code = decisions[removedIndex * strideCols + addedIndex]
            switch code {
            case 0:
                steps.append(.removed(removedIndex))
                removedIndex += 1
            case 1:
                steps.append(.added(addedIndex))
                addedIndex += 1
            default:
                steps.append(.changed(removedIndex, addedIndex))
                removedIndex += 1
                addedIndex += 1
            }
        }

        return steps
    }

    static func lineReplacementCost(similarity: Double) -> Double {
        0.15 + (1.0 - similarity)
    }

    private struct TokenInterner {
        private var map: [Substring: UInt32] = [:]
        private var nextID: UInt32 = 0

        mutating func intern(_ token: Substring) -> UInt32 {
            if let existing = map[token] { return existing }
            let id = nextID
            map[token] = id
            nextID += 1
            return id
        }
    }

    struct LinePairingProfile {
        let source: String
        let sourceIdentity: ExactUTF8Identity
        let normalized: String
        let asciiBytes: [UInt8]?
        let asciiBitMasks: [UInt64]?
        let characters: [Character]
        let internerID: UInt64
        let tokens: Set<String>
        let sortedTokenIDs: [UInt32]
    }

    static func linePairingProfile(for line: String) -> LinePairingProfile {
        var interner = TokenInterner()
        return linePairingProfile(for: line, interner: &interner, internerID: 0, populatePublicSets: true)
    }

    private static func linePairingProfile(
        for line: String,
        interner: inout TokenInterner,
        internerID: UInt64 = 1,
        populatePublicSets: Bool = false
    ) -> LinePairingProfile {
        let normalized = normalizedLineForPairing(line)
        let isASCII = normalized.utf8.allSatisfy { $0 < 0x80 }
        let asciiBytes: [UInt8]? = isASCII ? Array(normalized.utf8) : nil
        let characters: [Character] = (isASCII && !populatePublicSets) ? [] : Array(normalized)

        // 若为 ≤128 字节的纯 ASCII 行，预构 128×words 位掩码表供 Myers/CIPR 位并行 LCS O(L) 复用。
        let asciiBitMasks: [UInt64]?
        if let bytes = asciiBytes, !bytes.isEmpty, bytes.count <= 128 {
            let wordCount = (bytes.count + 63) >> 6
            var masks = [UInt64](repeating: 0, count: 128 * wordCount)
            for (pos, byte) in bytes.enumerated() {
                masks[Int(byte) * wordCount + (pos >> 6)] |= (1 as UInt64) << (pos & 63)
            }
            asciiBitMasks = masks
        } else {
            asciiBitMasks = nil
        }

        let rawSlices = normalized.split { character in
            !character.isLetter && !character.isNumber
        }
        var tokenIDs: [UInt32] = []
        tokenIDs.reserveCapacity(rawSlices.count)
        for slice in rawSlices {
            tokenIDs.append(interner.intern(slice))
        }
        tokenIDs.sort()
        if tokenIDs.count > 1 {
            var write = 1
            for read in 1..<tokenIDs.count {
                if tokenIDs[read] != tokenIDs[write - 1] {
                    tokenIDs[write] = tokenIDs[read]
                    write += 1
                }
            }
            if write < tokenIDs.count {
                tokenIDs.removeSubrange(write..<tokenIDs.count)
            }
        }

        let publicTokens: Set<String> = populatePublicSets ? Set(rawSlices.map(String.init)) : []

        return LinePairingProfile(
            source: line,
            sourceIdentity: ExactUTF8Identity(line),
            normalized: normalized,
            asciiBytes: asciiBytes,
            asciiBitMasks: asciiBitMasks,
            characters: characters,
            internerID: internerID,
            tokens: publicTokens,
            sortedTokenIDs: tokenIDs
        )
    }

    static func linePairSimilarity(
        left: LinePairingProfile,
        right: LinePairingProfile,
        cancellation: CancellationChecker
    ) throws -> Double {
        try cancellation.check()
        var scratch = [Int32]()
        return fastLinePairSimilarity(left: left, right: right, lcsScratch: &scratch)
    }

    private static func fastLinePairSimilarity(
        left: LinePairingProfile,
        right: LinePairingProfile,
        lcsScratch: inout [Int32]
    ) -> Double {
        guard left.sourceIdentity != right.sourceIdentity else {
            return 1.0
        }

        guard !left.normalized.isEmpty || !right.normalized.isEmpty else {
            return 1.0
        }

        guard !left.normalized.isEmpty, !right.normalized.isEmpty else {
            return 0.0
        }

        guard left.normalized != right.normalized else {
            return 1.0
        }

        let anchoredSimilarity: Double
        if let lBytes = left.asciiBytes, let rBytes = right.asciiBytes {
            anchoredSimilarity = anchoredASCIIByteSimilarity(left: lBytes, right: rBytes)
        } else {
            let lChars = left.characters.isEmpty ? Array(left.normalized) : left.characters
            let rChars = right.characters.isEmpty ? Array(right.normalized) : right.characters
            anchoredSimilarity = anchoredCharacterSimilarity(left: lChars, right: rChars)
        }

        let tokenSimilarity: Double
        if left.internerID != 0 && left.internerID == right.internerID {
            tokenSimilarity = sortedTokenDiceSimilarity(left: left.sortedTokenIDs, right: right.sortedTokenIDs)
        } else {
            tokenSimilarity = tokenDiceSimilarity(left: left.tokens, right: right.tokens)
        }
        let cheapSimilarity = max(anchoredSimilarity, tokenSimilarity)

        guard cheapSimilarity < highConfidenceLinePairSimilarity else {
            return cheapSimilarity
        }

        guard cheapSimilarity >= minimumSimilarityForLCSProbe,
              let lcsSimilarity = fastBoundedLCSLineSimilarity(
                  left: left,
                  right: right,
                  scratch: &lcsScratch
              ) else {
            return cheapSimilarity
        }

        return max(cheapSimilarity, lcsSimilarity * 0.65 + tokenSimilarity * 0.35)
    }

    private static func anchoredASCIIByteSimilarity(left: [UInt8], right: [UInt8]) -> Double {
        let totalCount = left.count + right.count
        guard totalCount > 0 else { return 1.0 }
        let minLen = min(left.count, right.count)
        var prefixCount = 0
        while prefixCount < minLen && left[prefixCount] == right[prefixCount] {
            prefixCount += 1
        }
        let remaining = minLen - prefixCount
        var suffixCount = 0
        while suffixCount < remaining && left[left.count - suffixCount - 1] == right[right.count - suffixCount - 1] {
            suffixCount += 1
        }
        return (2.0 * Double(prefixCount + suffixCount)) / Double(totalCount)
    }

    private static func anchoredCharacterSimilarity(left: [Character], right: [Character]) -> Double {
        let totalCount = left.count + right.count
        guard totalCount > 0 else { return 1.0 }
        let minLen = min(left.count, right.count)
        var prefixCount = 0
        while prefixCount < minLen && left[prefixCount] == right[prefixCount] {
            prefixCount += 1
        }
        let remaining = minLen - prefixCount
        var suffixCount = 0
        while suffixCount < remaining && left[left.count - suffixCount - 1] == right[right.count - suffixCount - 1] {
            suffixCount += 1
        }
        return (2.0 * Double(prefixCount + suffixCount)) / Double(totalCount)
    }

    private static func sortedTokenDiceSimilarity(left: [UInt32], right: [UInt32]) -> Double {
        guard !left.isEmpty, !right.isEmpty else { return 0.0 }
        var i = 0
        var j = 0
        var shared = 0
        while i < left.count && j < right.count {
            let a = left[i]
            let b = right[j]
            if a == b {
                shared += 1
                i += 1
                j += 1
            } else if a < b {
                i += 1
            } else {
                j += 1
            }
        }
        return (2.0 * Double(shared)) / Double(left.count + right.count)
    }

    /// Allison-Dix / CIPR 64-bit 位并行 LCS（支持 1...128 长度 ASCII，零堆分配、每字节 4 条位指令），
    /// 超长或非 ASCII 行退回零堆分配一维滚动缓冲 DP，数学结果与朴素二维 LCS 100% 逐例等价。
    private static func fastBoundedLCSLineSimilarity(
        left: LinePairingProfile,
        right: LinePairingProfile,
        scratch: inout [Int32]
    ) -> Double? {
        if let lBytes = left.asciiBytes, let rBytes = right.asciiBytes {
            guard !lBytes.isEmpty || !rBytes.isEmpty else { return 1.0 }
            guard !lBytes.isEmpty, !rBytes.isEmpty else { return 0.0 }
            guard lBytes.count <= maximumLineSimilarityLCSCells / max(1, rBytes.count) else {
                return nil
            }
            let lcsLength: Int
            if let rMasks = right.asciiBitMasks {
                lcsLength = bitParallelASCIILCSLength(query: lBytes, targetLength: rBytes.count, targetMasks: rMasks)
            } else if let lMasks = left.asciiBitMasks {
                lcsLength = bitParallelASCIILCSLength(query: rBytes, targetLength: lBytes.count, targetMasks: lMasks)
            } else {
                lcsLength = rollingLCSLength(left: lBytes, right: rBytes, scratch: &scratch)
            }
            return (2.0 * Double(lcsLength)) / Double(lBytes.count + rBytes.count)
        }

        let lChars = left.characters.isEmpty ? Array(left.normalized) : left.characters
        let rChars = right.characters.isEmpty ? Array(right.normalized) : right.characters
        guard !lChars.isEmpty || !rChars.isEmpty else { return 1.0 }
        guard !lChars.isEmpty, !rChars.isEmpty else { return 0.0 }
        guard lChars.count <= maximumLineSimilarityLCSCells / max(1, rChars.count) else {
            return nil
        }
        let lcsLength = rollingLCSLength(left: lChars, right: rChars, scratch: &scratch)
        return (2.0 * Double(lcsLength)) / Double(lChars.count + rChars.count)
    }

    @inline(__always)
    private static func bitParallelASCIILCSLength(
        query: [UInt8],
        targetLength: Int,
        targetMasks: [UInt64]
    ) -> Int {
        if targetLength <= 64 {
            var v: UInt64 = ~0
            query.withUnsafeBufferPointer { qBuf in
                targetMasks.withUnsafeBufferPointer { mBuf in
                    for i in 0..<qBuf.count {
                        let b = mBuf[Int(qBuf[i])]
                        let u = v & b
                        v = (v &+ u) | (v ^ u)
                    }
                }
            }
            let validMask: UInt64 = targetLength == 64 ? ~0 : ((1 as UInt64) << targetLength) &- 1
            return (~v & validMask).nonzeroBitCount
        } else {
            // 65...128 长度：2 个 UInt64 寄存器，仅加法传递 1-bit 进位（v ^ u 零借位）。
            var v0: UInt64 = ~0
            var v1: UInt64 = ~0
            query.withUnsafeBufferPointer { qBuf in
                targetMasks.withUnsafeBufferPointer { mBuf in
                    for i in 0..<qBuf.count {
                        let base = Int(qBuf[i]) << 1
                        let b0 = mBuf[base]
                        let b1 = mBuf[base + 1]
                        let u0 = v0 & b0
                        let (sum0, carry) = v0.addingReportingOverflow(u0)
                        v0 = sum0 | (v0 ^ u0)
                        let u1 = v1 & b1
                        let sum1 = v1 &+ u1 &+ (carry ? 1 : 0)
                        v1 = sum1 | (v1 ^ u1)
                    }
                }
            }
            let rem = targetLength - 64
            let highMask: UInt64 = rem == 64 ? ~0 : ((1 as UInt64) << rem) &- 1
            return (~v0).nonzeroBitCount + (~v1 & highMask).nonzeroBitCount
        }
    }

    private static func rollingLCSLength<Element: Equatable>(
        left: [Element],
        right: [Element],
        scratch: inout [Int32]
    ) -> Int {
        let (outer, inner) = left.count >= right.count ? (left, right) : (right, left)
        let cols = inner.count + 1
        if scratch.count < cols {
            scratch = [Int32](repeating: 0, count: cols)
        } else {
            for idx in 0..<cols { scratch[idx] = 0 }
        }
        for i in 0..<outer.count {
            let a = outer[i]
            var prevDiag: Int32 = 0
            for j in 0..<inner.count {
                let savedUp = scratch[j + 1]
                if a == inner[j] {
                    scratch[j + 1] = prevDiag + 1
                } else if scratch[j] > savedUp {
                    scratch[j + 1] = scratch[j]
                }
                prevDiag = savedUp
            }
        }
        return Int(scratch[inner.count])
    }

    static func normalizedLineForPairing(_ line: String) -> String {
        var normalized = ""
        var previousWasWhitespace = false

        for character in line.lowercased() {
            if character.isWhitespace {
                if !previousWasWhitespace {
                    normalized.append(" ")
                }
                previousWasWhitespace = true
            } else {
                normalized.append(character)
                previousWasWhitespace = false
            }
        }

        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func anchoredLineSimilarity(
        left: [Character],
        right: [Character],
        cancellation: CancellationChecker
    ) throws -> Double {
        try cancellation.check()
        let totalCount = left.count + right.count

        guard totalCount > 0 else {
            return 1.0
        }

        var prefixCount = 0
        while prefixCount < left.count,
              prefixCount < right.count,
              left[prefixCount] == right[prefixCount] {
            try cancellation.check()
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < left.count - prefixCount,
              suffixCount < right.count - prefixCount,
              left[left.count - suffixCount - 1] == right[right.count - suffixCount - 1] {
            try cancellation.check()
            suffixCount += 1
        }

        return (2.0 * Double(prefixCount + suffixCount)) / Double(totalCount)
    }

    static func tokenDiceSimilarity(left: Set<String>, right: Set<String>) -> Double {
        guard !left.isEmpty, !right.isEmpty else {
            return 0.0
        }

        let (smaller, larger) = left.count <= right.count ? (left, right) : (right, left)
        let sharedCount = smaller.count(where: larger.contains)
        return (2.0 * Double(sharedCount)) / Double(left.count + right.count)
    }

    static func linePairingTokens(from line: String) -> [String] {
        line.split { character in
            !character.isLetter && !character.isNumber
        }.map(String.init)
    }

    static func boundedLCSLineSimilarity(
        left: [Character],
        right: [Character],
        cancellation: CancellationChecker
    ) throws -> Double? {
        try cancellation.check()
        guard !left.isEmpty || !right.isEmpty else {
            return 1.0
        }

        guard !left.isEmpty, !right.isEmpty else {
            return 0.0
        }

        guard left.count <= maximumLineSimilarityLCSCells / max(1, right.count) else {
            return nil
        }

        var scratch = [Int32]()
        let lcsLength = rollingLCSLength(left: left, right: right, scratch: &scratch)
        return (2.0 * Double(lcsLength)) / Double(left.count + right.count)
    }

    enum Side {
        case left
        case right
    }

    static func cellIfStructure(_ line: DiffDisplayLine, side: Side) -> DiffAlignedCell? {
        guard line.kind == .structure else {
            return nil
        }

        let number: Int?
        switch side {
        case .left:
            number = line.oldLineNumber
        case .right:
            number = line.newLineNumber
        }

        let text: String?
        switch side {
        case .left:
            text = line.leftText
        case .right:
            text = line.rightText
        }
        return DiffAlignedCell(lineNumber: number, text: text ?? line.text, indent: line.indent)
    }

    static func alignedKind(from kind: DiffDisplayLine.Kind) -> Kind {
        switch kind {
        case .unchanged:
            return .unchanged
        case .added:
            return .added
        case .removed:
            return .removed
        case .changed:
            return .changed
        case .context:
            return .context
        case .structure:
            return .structure
        }
    }
}
