import Foundation

protocol SegmentedFieldSegment: CaseIterable, Equatable, Sendable
where AllCases == [Self] {
    var next: Self { get }
    var previous: Self { get }
    var digitCount: Int { get }
}

enum SegmentedFieldDigitOutcome: Equatable, Sendable {
    case ignored
    case pending
    case filled
}

struct SegmentedFieldState<Segment: SegmentedFieldSegment>: Equatable, Sendable {
    private(set) var activeSegment: Segment
    private(set) var draft: String
    private var didAutoAdvanceAfterDigit: Bool

    init() {
        self.activeSegment = Segment.allCases.first!
        self.draft = ""
        self.didAutoAdvanceAfterDigit = false
    }

    var isFirstSegment: Bool {
        activeSegment == Segment.allCases.first
    }

    var isLastSegment: Bool {
        activeSegment == Segment.allCases.last
    }

    mutating func select(_ segment: Segment) {
        activeSegment = segment
        draft = ""
        didAutoAdvanceAfterDigit = false
    }

    mutating func movePrevious() {
        select(activeSegment.previous)
    }

    mutating func moveNext() {
        select(activeSegment.next)
    }

    mutating func reset() {
        select(Segment.allCases.first!)
    }

    mutating func advanceToNextSegment() {
        activeSegment = activeSegment.next
    }

    mutating func deleteBackward() {
        if draft.isEmpty {
            activeSegment = activeSegment.previous
        } else {
            draft.removeLast()
        }
        didAutoAdvanceAfterDigit = false
    }

    mutating func appendDigit(_ character: Character) -> SegmentedFieldDigitOutcome {
        guard let digit = Self.asciiDigit(character) else { return .ignored }
        didAutoAdvanceAfterDigit = false

        if draft.count >= activeSegment.digitCount {
            draft = ""
        }

        draft.append(digit)

        return draft.count >= activeSegment.digitCount ? .filled : .pending
    }

    mutating func noteAutoAdvanceAfterDigit() {
        didAutoAdvanceAfterDigit = true
    }

    mutating func beginSeparatorInput() -> Bool {
        if didAutoAdvanceAfterDigit && draft.isEmpty {
            didAutoAdvanceAfterDigit = false
            return false
        }

        didAutoAdvanceAfterDigit = false
        return true
    }

    @discardableResult
    mutating func commitActiveSegment<Components>(
        components: inout Components?,
        timeZone: TimeZone,
        advance: Bool = false,
        assignDraft: (Segment, String, inout Components) -> Void,
        normalized: (Components) -> Components,
        resolve: (Components, TimeZone) -> Date?
    ) -> Date? {
        guard var nextComponents = components else {
            draft = ""
            didAutoAdvanceAfterDigit = false
            return nil
        }

        guard !draft.isEmpty else {
            if advance {
                activeSegment = activeSegment.next
            }
            didAutoAdvanceAfterDigit = false
            return nil
        }

        assignDraft(activeSegment, draft, &nextComponents)
        nextComponents = normalized(nextComponents)
        components = nextComponents
        draft = ""
        if advance {
            activeSegment = activeSegment.next
        }
        didAutoAdvanceAfterDigit = false

        return resolve(nextComponents, timeZone)
    }

    func digitText(for segment: Segment, value: Int) -> String {
        if segment == activeSegment && !draft.isEmpty {
            return draft
        }
        return String(format: "%0\(segment.digitCount)d", value)
    }

    func displayRange(
        for segment: Segment,
        hasComponents: Bool,
        value: (Segment) -> Int,
        separatorLength: (Segment) -> Int
    ) -> Range<Int>? {
        guard hasComponents else { return nil }

        var cursor = 0
        for current in Segment.allCases {
            let text = digitText(for: current, value: value(current))
            let range = cursor..<(cursor + text.count)
            if current == segment {
                return range
            }
            cursor = range.upperBound
            cursor += separatorLength(current)
        }
        return nil
    }

    func segment(
        atDisplayOffset offset: Int,
        hasComponents: Bool,
        value: (Segment) -> Int,
        separatorLength: (Segment) -> Int
    ) -> Segment {
        guard hasComponents else { return Segment.allCases.first! }

        for segment in Segment.allCases {
            guard let range = displayRange(
                for: segment,
                hasComponents: hasComponents,
                value: value,
                separatorLength: separatorLength
            ) else { continue }
            if offset < range.lowerBound || offset < range.upperBound {
                return segment
            }
        }
        return Segment.allCases.last!
    }

    static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func asciiDigit(_ character: Character) -> Character? {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first,
              (48...57).contains(scalar.value) else {
            return nil
        }
        return Character(scalar)
    }
}
