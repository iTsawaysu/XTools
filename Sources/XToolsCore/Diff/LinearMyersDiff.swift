import Foundation

/// 线性空间分治 Myers 最短编辑脚本算法（Eugene Myers 1986, Section 4b）。
/// 时间复杂度 O((N + M) * D)，空间复杂度 O(N + M)，并支持按步数预算熔断与协作取消。
enum LinearMyersOperation: Equatable {
    case equal(leftRange: Range<Int>, rightRange: Range<Int>)
    case removed(Range<Int>)
    case added(Range<Int>)
}

enum LinearMyersBudgetExceeded: Error {
    case exceeded
}

enum LinearMyersDiff {
    private enum Frame {
        case range(aStart: Int, aEnd: Int, bStart: Int, bEnd: Int)
        case emit(LinearMyersOperation)
    }

    private struct MiddleSnake {
        let leftPrefixEnd: Int
        let rightPrefixEnd: Int
        let editKind: EditKind
        let editIndex: Int
        let snakeLeftStart: Int
        let snakeRightStart: Int
        let snakeLength: Int
        let leftSuffixStart: Int
        let rightSuffixStart: Int
        let editBeforeSnake: Bool

        enum EditKind {
            case removed
            case added
        }
    }

    private static let forwardFastPathMaxD = 512

    static func diff<T: Equatable>(
        left: [T],
        right: [T],
        maxWorkUnits: Int?,
        cancellation: CancellationChecker
    ) throws -> [LinearMyersOperation] {
        var operations: [LinearMyersOperation] = []
        guard !left.isEmpty || !right.isEmpty else { return operations }

        // 剥离全局公共前后缀，大幅缩小核心求解范围。
        var aStart = 0
        var bStart = 0
        var aEnd = left.count
        var bEnd = right.count
        while aStart < aEnd && bStart < bEnd && left[aStart] == right[bStart] {
            if aStart.isMultiple(of: 1024) { try cancellation.check() }
            aStart += 1
            bStart += 1
        }
        while aStart < aEnd && bStart < bEnd && left[aEnd - 1] == right[bEnd - 1] {
            if (left.count - aEnd).isMultiple(of: 1024) { try cancellation.check() }
            aEnd -= 1
            bEnd -= 1
        }

        if aStart > 0 {
            operations.append(.equal(leftRange: 0..<aStart, rightRange: 0..<bStart))
        }

        let n = aEnd - aStart
        let m = bEnd - bStart
        if n == 0 {
            if m > 0 { operations.append(.added(bStart..<bEnd)) }
        } else if m == 0 {
            operations.append(.removed(aStart..<aEnd))
        } else if n == 1 && m == 1 {
            if let limit = maxWorkUnits, 4 > limit {
                throw LinearMyersBudgetExceeded.exceeded
            }
            operations.append(.removed(aStart..<aEnd))
            operations.append(.added(bStart..<bEnd))
        } else {
            // 优先走单遍前向 Myers（D ≤ 512，空间 ≤ 1 MB）：零分治重算，速度快 2x，
            // 且天然遵循「先删旧行、匹配靠前新行」的标准 LCS 回溯偏好；
            // 当编辑距离超过 512 时无缝切换线性空间分治 Myers，确保 O(N + M) 内存上限。
            var workUnits = 0
            if let forwardOps = try forwardMyersFastPath(
                left: left,
                right: right,
                aStart: aStart,
                aEnd: aEnd,
                bStart: bStart,
                bEnd: bEnd,
                maxDLimit: min(n + m, forwardFastPathMaxD),
                workUnits: &workUnits,
                maxWorkUnits: maxWorkUnits,
                cancellation: cancellation
            ) {
                for op in forwardOps {
                    append(op, to: &operations)
                }
            } else {
                let maxD = (n + m + 1) / 2
                let bufferSize = 2 * maxD + 5
                var vf = [Int](repeating: -1, count: bufferSize)
                var vb = [Int](repeating: -1, count: bufferSize)

                try solve(
                    left: left,
                    right: right,
                    aStart: aStart,
                    aEnd: aEnd,
                    bStart: bStart,
                    bEnd: bEnd,
                    vf: &vf,
                    vb: &vb,
                    workUnits: &workUnits,
                    maxWorkUnits: maxWorkUnits,
                    cancellation: cancellation,
                    operations: &operations
                )
            }
        }

        if aEnd < left.count {
            append(.equal(leftRange: aEnd..<left.count, rightRange: bEnd..<right.count), to: &operations)
        }
        return canonicalizeHunks(operations)
    }

    /// 单遍前向 Myers（适用于 D ≤ 512）：扁平一维三角形 trace（每个 d 仅存 d + 1 个槽位）。
    private static func forwardMyersFastPath<T: Equatable>(
        left: [T],
        right: [T],
        aStart: Int,
        aEnd: Int,
        bStart: Int,
        bEnd: Int,
        maxDLimit: Int,
        workUnits: inout Int,
        maxWorkUnits: Int?,
        cancellation: CancellationChecker
    ) throws -> [LinearMyersOperation]? {
        let n = aEnd - aStart
        let m = bEnd - bStart
        let offset = maxDLimit + 2
        var v = [Int](repeating: -1, count: 2 * maxDLimit + 5)
        // 每层 d 压缩存储 k = -d, -d+2, ..., +d 共 d + 1 个值，总计 (D+1)(D+2)/2 个 Int32。
        var trace: [Int32] = []
        trace.reserveCapacity(min(256, (maxDLimit + 1) * (maxDLimit + 2) / 2))

        for d in 0...maxDLimit {
            var k = -d
            while k <= d {
                workUnits += 1
                if let limit = maxWorkUnits, workUnits > limit {
                    throw LinearMyersBudgetExceeded.exceeded
                }
                if workUnits.isMultiple(of: 256) {
                    try cancellation.check()
                }

                var x: Int
                if d == 0 {
                    x = 0
                } else {
                    let leftPrevX = k != -d ? v[offset + k - 1] : -1
                    let downPrevX = k != d ? v[offset + k + 1] : -1
                    let canDelete = leftPrevX >= 0 && leftPrevX < n
                    let canInsert = downPrevX >= 0 && (downPrevX - (k + 1)) < m
                    if !canDelete && !canInsert {
                        v[offset + k] = -1
                        trace.append(-1)
                        k += 2
                        continue
                    }
                    if canDelete && canInsert {
                        x = leftPrevX >= downPrevX ? (leftPrevX + 1) : downPrevX
                    } else if canDelete {
                        x = leftPrevX + 1
                    } else {
                        x = downPrevX
                    }
                }

                var y = x - k
                var snakeSteps = 0
                while x < n && y < m && left[aStart + x] == right[bStart + y] {
                    x += 1
                    y += 1
                    snakeSteps += 1
                    if snakeSteps.isMultiple(of: 1024) {
                        try cancellation.check()
                    }
                }
                v[offset + k] = x
                trace.append(Int32(x))

                if x == n && y == m {
                    return backtrackForwardMyers(
                        trace: trace,
                        finalD: d,
                        n: n,
                        m: m,
                        aStart: aStart,
                        bStart: bStart
                    )
                }
                k += 2
            }
        }

        // 编辑距离超过 maxDLimit，交由线性空间分治 Myers 求解。
        return nil
    }

    private static func backtrackForwardMyers(
        trace: [Int32],
        finalD: Int,
        n: Int,
        m: Int,
        aStart: Int,
        bStart: Int
    ) -> [LinearMyersOperation] {
        var reversedOps: [LinearMyersOperation] = []
        reversedOps.reserveCapacity(finalD * 2 + 1)

        var x = n
        var y = m

        for d in stride(from: finalD, through: 1, by: -1) {
            let k = x - y
            let prevD = d - 1
            let prevBase = prevD * (prevD + 1) / 2
            let leftPrevX: Int = k != -d ? Int(trace[prevBase + ((k - 1 + prevD) >> 1)]) : -1
            let downPrevX: Int = k != d ? Int(trace[prevBase + ((k + 1 + prevD) >> 1)]) : -1
            let canDelete = leftPrevX >= 0 && leftPrevX < n
            let canInsert = downPrevX >= 0 && (downPrevX - (k + 1)) < m

            let chooseDelete: Bool
            if canDelete && canInsert {
                chooseDelete = leftPrevX >= downPrevX
            } else {
                chooseDelete = canDelete
            }

            let prevX: Int
            let prevY: Int
            let xMid: Int
            let yMid: Int
            if chooseDelete {
                prevX = leftPrevX
                prevY = prevX - (k - 1)
                xMid = prevX + 1
                yMid = prevY
            } else {
                prevX = downPrevX
                prevY = prevX - (k + 1)
                xMid = prevX
                yMid = prevY + 1
            }

            if x > xMid {
                reversedOps.append(.equal(
                    leftRange: (aStart + xMid)..<(aStart + x),
                    rightRange: (bStart + yMid)..<(bStart + y)
                ))
            }
            if chooseDelete {
                reversedOps.append(.removed((aStart + prevX)..<(aStart + xMid)))
            } else {
                reversedOps.append(.added((bStart + prevY)..<(bStart + yMid)))
            }
            x = prevX
            y = prevY
        }

        if x > 0 {
            reversedOps.append(.equal(
                leftRange: aStart..<(aStart + x),
                rightRange: bStart..<(bStart + y)
            ))
        }

        var result: [LinearMyersOperation] = []
        result.reserveCapacity(reversedOps.count)
        for op in reversedOps.reversed() {
            append(op, to: &result)
        }
        return result
    }

    /// 规范化连续变更块：将相邻两个 `.equal` 锚点之间交错出现的 `.removed`/`.added`
    /// 统一归并整理为「先 `.removed` 后 `.added`」，与标准 LCS 回溯及下游 hunk 对齐契约保持一致。
    private static func canonicalizeHunks(_ operations: [LinearMyersOperation]) -> [LinearMyersOperation] {
        var result: [LinearMyersOperation] = []
        result.reserveCapacity(operations.count)

        var pendingRemoved: Range<Int>?
        var pendingAdded: Range<Int>?

        func flushPending() {
            if let removed = pendingRemoved {
                result.append(.removed(removed))
                pendingRemoved = nil
            }
            if let added = pendingAdded {
                result.append(.added(added))
                pendingAdded = nil
            }
        }

        for op in operations {
            switch op {
            case .equal:
                flushPending()
                result.append(op)
            case .removed(let range):
                if let existing = pendingRemoved, existing.upperBound == range.lowerBound {
                    pendingRemoved = existing.lowerBound..<range.upperBound
                } else {
                    if let existing = pendingRemoved {
                        result.append(.removed(existing))
                    }
                    pendingRemoved = range
                }
            case .added(let range):
                if let existing = pendingAdded, existing.upperBound == range.lowerBound {
                    pendingAdded = existing.lowerBound..<range.upperBound
                } else {
                    if let existing = pendingAdded {
                        result.append(.added(existing))
                    }
                    pendingAdded = range
                }
            }
        }
        flushPending()
        return result
    }

    private static func solve<T: Equatable>(
        left: [T],
        right: [T],
        aStart initialAStart: Int,
        aEnd initialAEnd: Int,
        bStart initialBStart: Int,
        bEnd initialBEnd: Int,
        vf: inout [Int],
        vb: inout [Int],
        workUnits: inout Int,
        maxWorkUnits: Int?,
        cancellation: CancellationChecker,
        operations: inout [LinearMyersOperation]
    ) throws {
        // 显式工作栈，避免极端长编辑脚本触发深递归栈溢出。
        var stack: [Frame] = [.range(aStart: initialAStart, aEnd: initialAEnd, bStart: initialBStart, bEnd: initialBEnd)]

        while let frame = stack.popLast() {
            switch frame {
            case .emit(let op):
                append(op, to: &operations)

            case .range(var aStart, var aEnd, var bStart, var bEnd):
                try cancellation.check()

                // 1. 剥离公共前缀
                let prefixLeftStart = aStart
                let prefixRightStart = bStart
                while aStart < aEnd && bStart < bEnd && left[aStart] == right[bStart] {
                    if (aStart - prefixLeftStart).isMultiple(of: 1024) {
                        try cancellation.check()
                    }
                    aStart += 1
                    bStart += 1
                }
                if aStart > prefixLeftStart {
                    append(.equal(leftRange: prefixLeftStart..<aStart, rightRange: prefixRightStart..<bStart), to: &operations)
                }

                // 2. 剥离公共后缀
                let origAEnd = aEnd
                let origBEnd = bEnd
                while aStart < aEnd && bStart < bEnd && left[aEnd - 1] == right[bEnd - 1] {
                    if (origAEnd - aEnd).isMultiple(of: 1024) {
                        try cancellation.check()
                    }
                    aEnd -= 1
                    bEnd -= 1
                }
                if aEnd < origAEnd {
                    stack.append(.emit(.equal(leftRange: aEnd..<origAEnd, rightRange: bEnd..<origBEnd)))
                }

                let n = aEnd - aStart
                let m = bEnd - bStart

                // 3. 递归基
                if n == 0 {
                    if m > 0 {
                        append(.added(bStart..<bEnd), to: &operations)
                    }
                    continue
                }
                if m == 0 {
                    append(.removed(aStart..<aEnd), to: &operations)
                    continue
                }
                if n == 1 && m == 1 {
                    workUnits += 4
                    if let limit = maxWorkUnits, workUnits > limit {
                        throw LinearMyersBudgetExceeded.exceeded
                    }
                    // 已剥离公共前后缀，单元素必不等；按删除优先于新增的契约输出。
                    append(.removed(aStart..<aEnd), to: &operations)
                    append(.added(bStart..<bEnd), to: &operations)
                    continue
                }

                // 4. 寻找中间蛇并压栈（后半段先压栈，前半段后压栈，确保从左到右有序发射）。
                let snake = try findMiddleSnake(
                    left: left,
                    right: right,
                    aStart: aStart,
                    aEnd: aEnd,
                    bStart: bStart,
                    bEnd: bEnd,
                    vf: &vf,
                    vb: &vb,
                    workUnits: &workUnits,
                    maxWorkUnits: maxWorkUnits,
                    cancellation: cancellation
                )

                // 后半段
                if snake.leftSuffixStart < aEnd || snake.rightSuffixStart < bEnd {
                    stack.append(.range(
                        aStart: snake.leftSuffixStart,
                        aEnd: aEnd,
                        bStart: snake.rightSuffixStart,
                        bEnd: bEnd
                    ))
                }

                let editOp: LinearMyersOperation = switch snake.editKind {
                case .removed: .removed(snake.editIndex..<(snake.editIndex + 1))
                case .added: .added(snake.editIndex..<(snake.editIndex + 1))
                }
                let snakeOp: LinearMyersOperation? = snake.snakeLength > 0
                    ? .equal(
                        leftRange: snake.snakeLeftStart..<(snake.snakeLeftStart + snake.snakeLength),
                        rightRange: snake.snakeRightStart..<(snake.snakeRightStart + snake.snakeLength)
                    )
                    : nil

                if snake.editBeforeSnake {
                    if let snakeOp { stack.append(.emit(snakeOp)) }
                    stack.append(.emit(editOp))
                } else {
                    stack.append(.emit(editOp))
                    if let snakeOp { stack.append(.emit(snakeOp)) }
                }

                // 前半段
                if aStart < snake.leftPrefixEnd || bStart < snake.rightPrefixEnd {
                    stack.append(.range(
                        aStart: aStart,
                        aEnd: snake.leftPrefixEnd,
                        bStart: bStart,
                        bEnd: snake.rightPrefixEnd
                    ))
                }
            }
        }
    }

    private static func findMiddleSnake<T: Equatable>(
        left: [T],
        right: [T],
        aStart: Int,
        aEnd: Int,
        bStart: Int,
        bEnd: Int,
        vf: inout [Int],
        vb: inout [Int],
        workUnits: inout Int,
        maxWorkUnits: Int?,
        cancellation: CancellationChecker
    ) throws -> MiddleSnake {
        let n = aEnd - aStart
        let m = bEnd - bStart
        let delta = n - m
        let deltaIsOdd = (delta & 1) != 0
        let maxD = (n + m + 1) / 2
        let offset = maxD + 2

        for d in 0...maxD {
            // 前向 d 步搜索
            var k = -d
            while k <= d {
                workUnits += 1
                if let limit = maxWorkUnits, workUnits > limit {
                    throw LinearMyersBudgetExceeded.exceeded
                }
                if workUnits.isMultiple(of: 256) {
                    try cancellation.check()
                }

                if d == 0 {
                    var x = 0
                    var y = 0
                    while x < n && y < m && left[aStart + x] == right[bStart + y] {
                        x += 1
                        y += 1
                    }
                    vf[offset] = x
                    k += 2
                    continue
                }

                let leftPrevX = k != -d ? vf[offset + k - 1] : -1
                let downPrevX = k != d ? vf[offset + k + 1] : -1
                let canDelete = leftPrevX >= 0 && leftPrevX < n
                let canInsert = downPrevX >= 0 && (downPrevX - (k + 1)) < m

                if !canDelete && !canInsert {
                    vf[offset + k] = -1
                    k += 2
                    continue
                }

                let chooseDelete: Bool
                if canDelete && canInsert {
                    // 删除优先于插入（与标准 diff 和下游 hunk 对齐契约保持一致）
                    chooseDelete = leftPrevX >= downPrevX
                } else {
                    chooseDelete = canDelete
                }

                let xPrev: Int
                let yPrev: Int
                let xStart: Int
                let yStart: Int
                if chooseDelete {
                    xPrev = leftPrevX
                    yPrev = xPrev - (k - 1)
                    xStart = xPrev + 1
                    yStart = yPrev
                } else {
                    xPrev = downPrevX
                    yPrev = xPrev - (k + 1)
                    xStart = xPrev
                    yStart = yPrev + 1
                }

                var x = xStart
                var y = yStart
                var snakeSteps = 0
                while x < n && y < m && left[aStart + x] == right[bStart + y] {
                    x += 1
                    y += 1
                    snakeSteps += 1
                    if snakeSteps.isMultiple(of: 1024) {
                        try cancellation.check()
                    }
                }
                vf[offset + k] = x

                if deltaIsOdd {
                    let bk = delta - k
                    if bk >= -(d - 1) && bk <= (d - 1) {
                        let bReachU = vb[offset + bk]
                        if bReachU >= 0 && x >= n - bReachU {
                            return MiddleSnake(
                                leftPrefixEnd: aStart + xPrev,
                                rightPrefixEnd: bStart + yPrev,
                                editKind: chooseDelete ? .removed : .added,
                                editIndex: chooseDelete ? (aStart + xPrev) : (bStart + yPrev),
                                snakeLeftStart: aStart + xStart,
                                snakeRightStart: bStart + yStart,
                                snakeLength: x - xStart,
                                leftSuffixStart: aStart + x,
                                rightSuffixStart: bStart + y,
                                editBeforeSnake: true
                            )
                        }
                    }
                }

                k += 2
            }

            // 后向 d 步搜索（镜像坐标：u 表示从 aEnd 倒退步数，v 表示从 bEnd 倒退步数，bk = u - v）
            var bk = -d
            while bk <= d {
                workUnits += 1
                if let limit = maxWorkUnits, workUnits > limit {
                    throw LinearMyersBudgetExceeded.exceeded
                }
                if workUnits.isMultiple(of: 256) {
                    try cancellation.check()
                }

                if d == 0 {
                    var u = 0
                    var v = 0
                    while u < n && v < m && left[aEnd - 1 - u] == right[bEnd - 1 - v] {
                        u += 1
                        v += 1
                    }
                    vb[offset] = u
                    bk += 2
                    continue
                }

                let leftPrevU = bk != -d ? vb[offset + bk - 1] : -1
                let downPrevU = bk != d ? vb[offset + bk + 1] : -1
                let canDeleteBack = leftPrevU >= 0 && leftPrevU < n
                let canInsertBack = downPrevU >= 0 && (downPrevU - (bk + 1)) < m

                if !canDeleteBack && !canInsertBack {
                    vb[offset + bk] = -1
                    bk += 2
                    continue
                }

                let chooseDeleteBack: Bool
                if canDeleteBack && canInsertBack {
                    // deleteBack 推进至 leftPrevU + 1，insertBack 推进至 downPrevU：
                    // 仅当 leftPrevU + 1 > downPrevU（等价于 leftPrevU >= downPrevU）时选 deleteBack；
                    // 真正平局（leftPrevU + 1 == downPrevU）时选 insertBack，保持最优性与「删前增后」偏好。
                    chooseDeleteBack = leftPrevU >= downPrevU
                } else {
                    chooseDeleteBack = canDeleteBack
                }

                let uPrev: Int
                let vPrev: Int
                let uStart: Int
                let vStart: Int
                if chooseDeleteBack {
                    uPrev = leftPrevU
                    vPrev = uPrev - (bk - 1)
                    uStart = uPrev + 1
                    vStart = vPrev
                } else {
                    uPrev = downPrevU
                    vPrev = uPrev - (bk + 1)
                    uStart = uPrev
                    vStart = vPrev + 1
                }

                var u = uStart
                var v = vStart
                var snakeSteps = 0
                while u < n && v < m && left[aEnd - 1 - u] == right[bEnd - 1 - v] {
                    u += 1
                    v += 1
                    snakeSteps += 1
                    if snakeSteps.isMultiple(of: 1024) {
                        try cancellation.check()
                    }
                }
                vb[offset + bk] = u

                if !deltaIsOdd {
                    let fk = delta - bk
                    if fk >= -d && fk <= d {
                        let fReachX = vf[offset + fk]
                        if fReachX >= 0 && fReachX >= n - u {
                            return MiddleSnake(
                                leftPrefixEnd: aEnd - u,
                                rightPrefixEnd: bEnd - v,
                                editKind: chooseDeleteBack ? .removed : .added,
                                editIndex: chooseDeleteBack ? (aEnd - uStart) : (bEnd - vStart),
                                snakeLeftStart: aEnd - u,
                                snakeRightStart: bEnd - v,
                                snakeLength: u - uStart,
                                leftSuffixStart: aEnd - uPrev,
                                rightSuffixStart: bEnd - vPrev,
                                editBeforeSnake: false
                            )
                        }
                    }
                }

                bk += 2
            }
        }

        // 数学上必然在 d <= maxD 内交汇；极端兜底退化为全删全增。
        return MiddleSnake(
            leftPrefixEnd: aStart,
            rightPrefixEnd: bStart,
            editKind: .removed,
            editIndex: aStart,
            snakeLeftStart: aStart + 1,
            snakeRightStart: bStart,
            snakeLength: 0,
            leftSuffixStart: aStart + 1,
            rightSuffixStart: bStart,
            editBeforeSnake: true
        )
    }

    private static func append(_ op: LinearMyersOperation, to operations: inout [LinearMyersOperation]) {
        guard let last = operations.last else {
            operations.append(op)
            return
        }
        switch (last, op) {
        case let (.equal(l1, r1), .equal(l2, r2)) where l1.upperBound == l2.lowerBound && r1.upperBound == r2.lowerBound:
            operations[operations.count - 1] = .equal(leftRange: l1.lowerBound..<l2.upperBound, rightRange: r1.lowerBound..<r2.upperBound)
        case let (.removed(r1), .removed(r2)) where r1.upperBound == r2.lowerBound:
            operations[operations.count - 1] = .removed(r1.lowerBound..<r2.upperBound)
        case let (.added(r1), .added(r2)) where r1.upperBound == r2.lowerBound:
            operations[operations.count - 1] = .added(r1.lowerBound..<r2.upperBound)
        default:
            operations.append(op)
        }
    }
}
