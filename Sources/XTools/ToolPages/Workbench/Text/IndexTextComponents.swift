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
    var styledRanges: [IndexTextAreaStyledRange]

    init(sourceText: String, styledRanges: [IndexTextAreaStyledRange]) {
        self.sourceText = sourceText
        self.styledRanges = styledRanges
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.styledRanges == rhs.styledRanges && ExactUTF8Identity.isExactlyEqual(lhs.sourceText, rhs.sourceText)
    }
}

/// 一次性滚动定位请求：token 变化时把目标 UTF-16 范围滚入可视区。
struct IndexTextAreaScrollRequest: Equatable {
    let token: Int
    let utf16Range: NSRange
}

@MainActor
enum IndexTextAreaTemporaryHighlightRenderer {
    /// 重涂临时背景高亮。返回值表示是否已到达目标状态（nil = 已清空；
    /// 非 nil = 已按 range 着色）。输入法 marked-text 或文本漂移时返回 false，
    /// 调用方应保持"未达成"状态以便下次刷新时重试。
    @discardableResult
    static func apply(_ highlights: IndexTextAreaTemporaryHighlights?, to textView: NSTextView) -> Bool {
        clear(in: textView)
        guard let highlights,
              ExactUTF8Identity.isExactlyEqual(textView.string, highlights.sourceText),
              !textView.hasMarkedText(),
              let layoutManager = textView.layoutManager else {
            return highlights == nil
        }

        let textLength = (textView.string as NSString).length
        for styled in highlights.styledRanges where styled.range.length > 0 {
            guard styled.range.location >= 0, styled.range.upperBound <= textLength else { continue }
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
        return true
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
        guard let layoutManager = textView.layoutManager else { return }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: fullRange)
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
