import Foundation
import os

enum FastDiffRowUUID {
    private static let seedHigh: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = {
        let u = UUID().uuid
        return (u.0, u.1, u.2, u.3, u.4, u.5, (u.6 & 0x0F) | 0x40, u.7)
    }()
    private static let counter = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    static func next() -> UUID {
        let seq = counter.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        return make(sequence: seq)
    }

    static func reserve(count: Int) -> UInt64 {
        guard count > 0 else { return 0 }
        let n = UInt64(count)
        return counter.withLock { value -> UInt64 in
            let start = value &+ 1
            value &+= n
            return start
        }
    }

    @inline(__always)
    static func make(sequence: UInt64) -> UUID {
        let s = seedHigh
        return UUID(uuid: (
            s.0, s.1, s.2, s.3, s.4, s.5, s.6, s.7,
            UInt8(truncatingIfNeeded: (sequence >> 56) & 0x3F | 0x80),
            UInt8(truncatingIfNeeded: sequence >> 48),
            UInt8(truncatingIfNeeded: sequence >> 40),
            UInt8(truncatingIfNeeded: sequence >> 32),
            UInt8(truncatingIfNeeded: sequence >> 24),
            UInt8(truncatingIfNeeded: sequence >> 16),
            UInt8(truncatingIfNeeded: sequence >> 8),
            UInt8(truncatingIfNeeded: sequence)
        ))
    }
}

public enum DiffRowKind: Equatable, Sendable {
    case unchanged
    case added
    case removed
    case changed
    case context
    case structure

    public var isDifference: Bool {
        switch self {
        case .added, .removed, .changed:
            return true
        case .unchanged, .context, .structure:
            return false
        }
    }
}

public struct DiffDisplayLine: Identifiable, Equatable, Sendable {
    public typealias Kind = DiffRowKind

    public let id: UUID
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let leftText: String?
    public let rightText: String?
    public var text: String { leftText ?? rightText ?? "" }
    public let indent: Int

    public init(
        id: UUID? = nil,
        kind: Kind,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        text: String,
        indent: Int
    ) {
        self.id = id ?? FastDiffRowUUID.next()
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.leftText = oldLineNumber == nil ? nil : text
        self.rightText = newLineNumber == nil ? nil : text
        self.indent = indent
    }

    init(
        id: UUID? = nil,
        kind: Kind,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        leftText: String?,
        rightText: String?,
        indent: Int
    ) {
        self.id = id ?? FastDiffRowUUID.next()
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.leftText = leftText
        self.rightText = rightText
        self.indent = indent
    }

    public static func == (lhs: DiffDisplayLine, rhs: DiffDisplayLine) -> Bool {
        lhs.kind == rhs.kind
            && lhs.oldLineNumber == rhs.oldLineNumber
            && lhs.newLineNumber == rhs.newLineNumber
            && lhs.leftText.map(ExactUTF8Identity.init) == rhs.leftText.map(ExactUTF8Identity.init)
            && lhs.rightText.map(ExactUTF8Identity.init) == rhs.rightText.map(ExactUTF8Identity.init)
            && lhs.indent == rhs.indent
    }
}

public struct DiffTextSegment: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case unchanged
        case added
        case removed
    }

    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind
            && ExactUTF8Identity(lhs.text) == ExactUTF8Identity(rhs.text)
    }
}

public struct DiffAlignedCell: Equatable, Sendable {
    public let lineNumber: Int?
    public let text: String
    public let indent: Int
    private let _segments: [DiffTextSegment]?
    public var segments: [DiffTextSegment] {
        _segments ?? [DiffTextSegment(text: text, kind: .unchanged)]
    }
    public let originalLineNumber: Int?

    public init(
        lineNumber: Int?,
        text: String,
        indent: Int,
        segments: [DiffTextSegment]? = nil,
        originalLineNumber: Int? = nil
    ) {
        self.lineNumber = lineNumber
        self.text = text
        self.indent = indent
        self._segments = segments
        self.originalLineNumber = originalLineNumber ?? lineNumber
    }

    public init(foldPlaceholderLineNumber lineNumber: Int, text: String) {
        self.lineNumber = lineNumber
        self.text = text
        self.indent = 0
        self._segments = nil
        self.originalLineNumber = nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lineNumber == rhs.lineNumber
            && ExactUTF8Identity(lhs.text) == ExactUTF8Identity(rhs.text)
            && lhs.indent == rhs.indent
            && ((lhs._segments == nil && rhs._segments == nil) || lhs.segments == rhs.segments)
            && lhs.originalLineNumber == rhs.originalLineNumber
    }
}

public struct DiffAlignedRow: Identifiable, Equatable, Sendable {
    public typealias Kind = DiffRowKind

    public let id: UUID
    public let kind: Kind
    public let left: DiffAlignedCell?
    public let right: DiffAlignedCell?
    public let foldRegion: DiffFoldRegion?

    public init(
        id: UUID? = nil,
        kind: Kind,
        left: DiffAlignedCell?,
        right: DiffAlignedCell?,
        foldRegion: DiffFoldRegion? = nil
    ) {
        self.id = id ?? FastDiffRowUUID.next()
        self.kind = kind
        self.left = left
        self.right = right
        self.foldRegion = foldRegion
    }

    public static func == (lhs: DiffAlignedRow, rhs: DiffAlignedRow) -> Bool {
        lhs.kind == rhs.kind
            && lhs.left == rhs.left
            && lhs.right == rhs.right
            && lhs.foldRegion == rhs.foldRegion
    }

    public static func rows(from lines: [DiffDisplayLine]) -> [DiffAlignedRow] {
        LineDiffer.withoutCancellation {
            try rows(from: lines, cancellation: $0)
        }
    }

    static func rows(
        from lines: [DiffDisplayLine],
        cancellation: CancellationChecker
    ) throws -> [DiffAlignedRow] {
        var rows: [DiffAlignedRow] = []
        var index = 0

        while index < lines.count {
            try cancellation.check()
            let line = lines[index]

            if line.kind == .removed {
                let removedStart = index
                while index < lines.count, lines[index].kind == .removed {
                    index += 1
                }
                let removedLines = Array(lines[removedStart..<index])

                let addedStart = index
                while index < lines.count, lines[index].kind == .added {
                    index += 1
                }
                let addedLines = Array(lines[addedStart..<index])

                rows += try pairedRows(
                    removed: removedLines,
                    added: addedLines,
                    cancellation: cancellation
                )
                continue
            }

            if line.kind == .added {
                let addedStart = index
                while index < lines.count, lines[index].kind == .added {
                    index += 1
                }
                let addedLines = Array(lines[addedStart..<index])

                let removedStart = index
                while index < lines.count, lines[index].kind == .removed {
                    index += 1
                }
                let removedLines = Array(lines[removedStart..<index])

                rows += try pairedRows(
                    removed: removedLines,
                    added: addedLines,
                    cancellation: cancellation
                )
                continue
            }

            rows.append(row(from: line))
            index += 1
        }

        return rows
    }
}
