import AppKit
import XToolsCore

enum IndexTextAreaRenderingMode: Equatable {
    case measuredContent
    /// Fixed internal viewport backed by TextKit 2. This is opt-in because
    /// changing the text system can affect selection, undo, and composition.
    case textKit2Viewport
}

struct IndexTextAreaCharacterRange: Equatable, Sendable {
    let start: Int
    let end: Int
}

enum IndexTextAreaCharacterRangeProjection {
    static func utf16Ranges(
        in text: String,
        characterRanges: [IndexTextAreaCharacterRange]
    ) -> [NSRange] {
        var result: [NSRange] = []
        var cursor = text.startIndex
        var cursorOffset = 0

        for range in characterRanges {
            guard range.start >= cursorOffset,
                  range.end >= range.start,
                  let lowerBound = text.index(
                    cursor,
                    offsetBy: range.start - cursorOffset,
                    limitedBy: text.endIndex
                  ),
                  let upperBound = text.index(
                    lowerBound,
                    offsetBy: range.end - range.start,
                    limitedBy: text.endIndex
                  ) else {
                continue
            }

            cursor = upperBound
            cursorOffset = range.end
            guard lowerBound < upperBound else { continue }
            result.append(NSRange(lowerBound..<upperBound, in: text))
        }

        return result
    }
}

/// 临时高亮的分层样式：匹配底色、选中匹配、捕获组分色。
enum IndexTextAreaHighlightStyle: Equatable, Sendable {
    case match
    case activeMatch
    /// 组序号（0 起），用于在调色板中循环取色。
    case capture(Int)
}

struct IndexTextAreaStyledRange: Equatable, Sendable {
    let range: NSRange
    let style: IndexTextAreaHighlightStyle
}

/// 捕获组配色。文本高亮（底色）与匹配列表（前景）共用同一映射，
/// 保证「列表里的第 N 组」和「正文里的第 N 组」颜色一致。
enum IndexTextAreaHighlightPalette {
    private static let backgrounds: [NSColor] = [
        ToolPalette.successSoft,
        ToolPalette.warningSoft,
        ToolPalette.errorSoft
    ]

    private static let foregrounds: [NSColor] = [
        ToolPalette.success,
        ToolPalette.warning,
        ToolPalette.error
    ]

    static func captureBackground(_ index: Int) -> NSColor {
        backgrounds[abs(index) % backgrounds.count]
    }

    static func captureForeground(_ index: Int) -> NSColor {
        foregrounds[abs(index) % foregrounds.count]
    }
}

struct IndexTextAreaTemporaryHighlights: Equatable {
    let sourceText: String
    var styledRanges: [IndexTextAreaStyledRange] {
        didSet { viewportIndex = nil }
    }
    private var viewportIndex: ViewportRangeIndex?

    init(sourceText: String, styledRanges: [IndexTextAreaStyledRange]) {
        self.sourceText = sourceText
        self.styledRanges = styledRanges
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.styledRanges == rhs.styledRanges && ExactUTF8Identity.isExactlyEqual(lhs.sourceText, rhs.sourceText)
    }

    /// 仅更新某条记录的样式（range 不变），保留已建好的 `viewportIndex` 以保持 O(1) 差量刷新。
    mutating func updateStyle(at index: Int, to style: IndexTextAreaHighlightStyle) {
        guard styledRanges.indices.contains(index) else { return }
        let savedIndex = viewportIndex
        let range = styledRanges[index].range
        styledRanges[index] = .init(range: range, style: style)
        viewportIndex = savedIndex
    }

    mutating func ensureViewportIndex() -> ViewportRangeIndex {
        if let viewportIndex { return viewportIndex }
        let index = ViewportRangeIndex(styledRanges: styledRanges)
        viewportIndex = index
        return index
    }
}

/// 将临时高亮区间按 `range.location` 升序索引并维护前缀最大右端点，支持
/// O(log N + K_visible) 的精确区间相交查询（覆盖任意嵌套重叠与跨视口长匹配），
/// 同时保留原始叠加绘制顺序（matches 在前、captures 在后）。
struct ViewportRangeIndex {
    private struct Entry {
        let originalOrder: Int
        let location: Int
        let upperBound: Int
        let prefixMaxUpperBound: Int
    }

    private let entries: [Entry]

    init(styledRanges: [IndexTextAreaStyledRange]) {
        var order = Array(styledRanges.indices)
        order.sort { lhs, rhs in
            let a = styledRanges[lhs].range
            let b = styledRanges[rhs].range
            if a.location != b.location { return a.location < b.location }
            return lhs < rhs
        }
        var built: [Entry] = []
        built.reserveCapacity(order.count)
        var maxUpper = 0
        for idx in order {
            let range = styledRanges[idx].range
            let upper = range.location + range.length
            if upper > maxUpper { maxUpper = upper }
            built.append(Entry(
                originalOrder: idx,
                location: range.location,
                upperBound: upper,
                prefixMaxUpperBound: maxUpper
            ))
        }
        entries = built
    }

    func intersectingOriginalIndices(in window: NSRange) -> [Int] {
        guard !entries.isEmpty, window.length > 0 else { return [] }
        let winStart = window.location
        let winEnd = window.location + window.length

        // 二分找到最后一个 location < winEnd 的位置。
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) >> 1
            if entries[mid].location < winEnd {
                low = mid + 1
            } else {
                high = mid
            }
        }

        var matched: [Int] = []
        var cursor = low - 1
        while cursor >= 0 {
            let entry = entries[cursor]
            if entry.prefixMaxUpperBound <= winStart {
                break
            }
            if entry.upperBound > winStart {
                matched.append(entry.originalOrder)
            }
            cursor -= 1
        }
        matched.sort()
        return matched
    }
}

/// 一次性滚动定位请求：token 变化时把目标 UTF-16 范围滚入可视区。
struct IndexTextAreaScrollRequest: Equatable {
    let token: Int
    let utf16Range: NSRange
}

@MainActor
enum IndexTextAreaTemporaryHighlightRenderer {
    static let viewportCullingThreshold = 256

    /// 重涂临时背景高亮。返回值表示是否已到达目标状态（nil = 已清空；
    /// 非 nil = 已按 range 着色）。输入法 marked-text 或文本漂移时返回 false，
    /// 调用方应保持"未达成"状态以便下次刷新时重试。
    @discardableResult
    static func apply(_ highlights: IndexTextAreaTemporaryHighlights?, to textView: NSTextView) -> Bool {
        var ignoredWindow: NSRange?
        var ignoredExtra: NSRange?
        var copy = highlights
        return apply(&copy, to: textView, appliedWindow: &ignoredWindow, extraActiveRange: &ignoredExtra, clearEntireDocument: true)
    }

    @discardableResult
    static func apply(
        _ highlights: inout IndexTextAreaTemporaryHighlights?,
        to textView: NSTextView,
        appliedWindow: inout NSRange?,
        extraActiveRange: inout NSRange?,
        clearEntireDocument: Bool = false
    ) -> Bool {
        clear(
            in: textView,
            appliedWindow: &appliedWindow,
            extraActiveRange: &extraActiveRange,
            entireDocument: clearEntireDocument
        )
        guard var target = highlights,
              ExactUTF8Identity.isExactlyEqual(textView.string, target.sourceText),
              !textView.hasMarkedText(),
              let layoutManager = textView.layoutManager else {
            return highlights == nil
        }

        let textLength = textView.textStorage?.length ?? (textView.string as NSString).length
        guard textLength > 0 else { return true }

        if target.styledRanges.count > viewportCullingThreshold,
           let window = bufferedVisibleCharacterRange(in: textView, textLength: textLength) {
            let index = target.ensureViewportIndex()
            highlights = target
            let visibleIndices = index.intersectingOriginalIndices(in: window)
            for idx in visibleIndices {
                let styled = target.styledRanges[idx]
                // 严格裁剪到 window 之内，确保没有任何跨边界匹配在滚动/清除时留下残影。
                let clipped = NSIntersectionRange(styled.range, window)
                guard clipped.length > 0 else { continue }
                paint(.init(range: clipped, style: styled.style), in: layoutManager, textLength: textLength)
            }
            appliedWindow = window
            extraActiveRange = nil
            return true
        }

        for styled in target.styledRanges where styled.range.length > 0 {
            paint(styled, in: layoutManager, textLength: textLength)
        }
        appliedWindow = NSRange(location: 0, length: textLength)
        extraActiveRange = nil
        return true
    }

    /// 仅选中匹配变化时的 O(1) 差量重绘：只刷新旧/新两个匹配所在局部区间，不污染 `appliedWindow`。
    @discardableResult
    static func updateActiveSelection(
        from previousRange: NSRange?,
        to nextRange: NSRange?,
        highlights: inout IndexTextAreaTemporaryHighlights,
        in textView: NSTextView,
        appliedWindow: NSRange?,
        extraActiveRange: inout NSRange?
    ) -> Bool {
        guard ExactUTF8Identity.isExactlyEqual(textView.string, highlights.sourceText),
              !textView.hasMarkedText(),
              let layoutManager = textView.layoutManager else {
            return false
        }

        let textLength = textView.textStorage?.length ?? (textView.string as NSString).length
        guard textLength > 0 else { return true }
        let fullDoc = NSRange(location: 0, length: textLength)

        // 若之前记录过视口外的选中范围，一并清理。
        let rawDirty = [previousRange, extraActiveRange, nextRange].compactMap { range -> NSRange? in
            guard let range, range.length > 0, range.location >= 0, range.location < textLength else {
                return nil
            }
            let clipped = NSIntersectionRange(range, fullDoc)
            return clipped.length > 0 ? clipped : nil
        }

        guard !rawDirty.isEmpty else {
            extraActiveRange = nil
            return true
        }
        let index = highlights.ensureViewportIndex()

        for dirty in rawDirty {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: dirty)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: dirty)
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: dirty)
            // 仅对落在当前 appliedWindow 之内或属于新选中项的区域补绘，避免在窗口外留残影。
            let paintMask: NSRange
            if let nextRange, NSEqualRanges(dirty, NSIntersectionRange(nextRange, fullDoc)) {
                paintMask = dirty
            } else if let appliedWindow {
                paintMask = NSIntersectionRange(dirty, appliedWindow)
            } else {
                paintMask = dirty
            }
            guard paintMask.length > 0 else { continue }
            for idx in index.intersectingOriginalIndices(in: paintMask) {
                let styled = highlights.styledRanges[idx]
                let clipped = NSIntersectionRange(styled.range, paintMask)
                guard clipped.length > 0 else { continue }
                paint(.init(range: clipped, style: styled.style), in: layoutManager, textLength: textLength)
            }
        }

        if let nextRange {
            let validNext = NSIntersectionRange(nextRange, fullDoc)
            if validNext.length > 0,
               let appliedWindow,
               !NSEqualRanges(NSIntersectionRange(validNext, appliedWindow), validNext) {
                extraActiveRange = validNext
            } else {
                extraActiveRange = nil
            }
        } else {
            extraActiveRange = nil
        }
        return true
    }

    static func bufferedVisibleCharacterRange(in textView: NSTextView, textLength: Int) -> NSRange? {
        guard let scrollView = textView.enclosingScrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }
        let visible = scrollView.documentVisibleRect
        guard !visible.isEmpty, visible.height > 0 else { return nil }
        let margin = max(visible.height, 400)
        var expanded = visible.insetBy(dx: 0, dy: -margin)
        expanded.origin.x -= textView.textContainerOrigin.x
        expanded.origin.y -= textView.textContainerOrigin.y
        var glyphRange = layoutManager.glyphRange(
            forBoundingRectWithoutAdditionalLayout: expanded,
            in: textContainer
        )
        if glyphRange.length == 0 {
            // 跳滚到 TextKit 1 尚未生成字形的区域时，仅针对当前屏幕区域触发局部布局，
            // 绝不回退涂抹文档开头 {0, 4096}。
            var visibleInContainer = visible
            visibleInContainer.origin.x -= textView.textContainerOrigin.x
            visibleInContainer.origin.y -= textView.textContainerOrigin.y
            glyphRange = layoutManager.glyphRange(forBoundingRect: visibleInContainer, in: textContainer)
        }
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard charRange.length > 0 else { return nil }
        return NSIntersectionRange(charRange, NSRange(location: 0, length: textLength))
    }

    private static func paint(
        _ styled: IndexTextAreaStyledRange,
        in layoutManager: NSLayoutManager,
        textLength: Int
    ) {
        guard styled.range.length > 0,
              styled.range.location >= 0,
              styled.range.upperBound <= textLength else {
            return
        }
        layoutManager.addTemporaryAttribute(
            .backgroundColor,
            value: backgroundColor(for: styled.style),
            forCharacterRange: styled.range
        )
        if styled.style == .activeMatch {
            layoutManager.addTemporaryAttribute(
                .underlineColor,
                value: ToolPalette.accent,
                forCharacterRange: styled.range
            )
            layoutManager.addTemporaryAttribute(
                .underlineStyle,
                value: NSUnderlineStyle.single.rawValue,
                forCharacterRange: styled.range
            )
        }
    }

    private static func backgroundColor(for style: IndexTextAreaHighlightStyle) -> NSColor {
        switch style {
        case .match:
            return ToolPalette.accentSoft
        case .activeMatch:
            return ToolPalette.accentHover.withAlphaComponent(0.30)
        case .capture(let index):
            return IndexTextAreaHighlightPalette.captureBackground(index)
        }
    }

    static func clear(in textView: NSTextView) {
        var full: NSRange?
        var extra: NSRange?
        clear(in: textView, appliedWindow: &full, extraActiveRange: &extra, entireDocument: true)
    }

    static func clear(
        in textView: NSTextView,
        appliedWindow: inout NSRange?,
        extraActiveRange: inout NSRange?,
        entireDocument: Bool = false
    ) {
        guard let layoutManager = textView.layoutManager else {
            appliedWindow = nil
            extraActiveRange = nil
            return
        }
        let textLength = textView.textStorage?.length ?? (textView.string as NSString).length
        let fullDoc = NSRange(location: 0, length: textLength)
        let clearRange = { (range: NSRange) in
            let valid = NSIntersectionRange(range, fullDoc)
            guard valid.length > 0 else { return }
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: valid)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: valid)
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: valid)
        }
        if entireDocument || appliedWindow == nil {
            clearRange(fullDoc)
        } else {
            if let appliedWindow { clearRange(appliedWindow) }
            if let extraActiveRange { clearRange(extraActiveRange) }
        }
        appliedWindow = nil
        extraActiveRange = nil
    }
}

struct IndexTextAreaCaretPlacementState: Equatable {
    private(set) var processedRequestToken: Int? = nil

    @discardableResult
    mutating func selectionRange(
        requestToken: Int?,
        text: String,
        hasMarkedText: Bool
    ) -> NSRange? {
        guard let requestToken,
              requestToken != processedRequestToken,
              !hasMarkedText else {
            return nil
        }

        processedRequestToken = requestToken
        return NSRange(location: (text as NSString).length, length: 0)
    }
}

struct IndexTextAreaInputPolicy {
    var maxUTF8Bytes: Int?
    var undoLevels: Int?
    var onRejectedInput: ((IndexTextAreaInputRejection) -> Void)?

    init(
        maxUTF8Bytes: Int? = nil,
        undoLevels: Int? = nil,
        onRejectedInput: ((IndexTextAreaInputRejection) -> Void)? = nil
    ) {
        self.maxUTF8Bytes = maxUTF8Bytes
        self.undoLevels = undoLevels
        self.onRejectedInput = onRejectedInput
    }

    func allowsChange(in currentText: @autoclosure () -> String, range: NSRange, replacement: String?) -> Bool {
        guard let maxUTF8Bytes else { return true }
        let text = currentText()
        let nsText = text as NSString
        guard range.location >= 0, range.location <= nsText.length,
              range.length >= 0, range.length <= nsText.length - range.location else { return false }

        let removedBytes = nsText.substring(with: range).utf8.count
        let attemptedUTF8Bytes = text.utf8.count - removedBytes + (replacement?.utf8.count ?? 0)
        guard attemptedUTF8Bytes <= maxUTF8Bytes else {
            onRejectedInput?(.init(maxUTF8Bytes: maxUTF8Bytes, attemptedUTF8Bytes: attemptedUTF8Bytes))
            return false
        }
        return true
    }
}

struct IndexTextAreaInputRejection {
    let maxUTF8Bytes: Int
    let attemptedUTF8Bytes: Int
}
