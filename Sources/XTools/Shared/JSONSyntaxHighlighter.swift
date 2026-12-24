import AppKit
import XToolsCore

// MARK: - JSONSyntaxHighlighter

/// Turns a (already pretty-printed) JSON string into a colored `AttributedString`
/// using the shared content-only syntax palette: key / string / number /
/// bool-null / punctuation. Pure presentation — does not validate or reformat.
enum JSONSyntaxHighlighter {
    /// Line tokens for the viewport-lazy AppKit viewer; offsets follow the
    /// core `JSONHighlightToken` character-offset convention.
    static func tokens(line: String) -> [IndexSyntaxToken] {
        JSONHighlighting.tokens(in: line).map { token in
            IndexSyntaxToken(start: token.start, length: token.length, kind: tokenKind(for: token.kind))
        }
    }

    private static func tokenKind(for kind: JSONHighlightToken.Kind) -> IndexSyntaxToken.Kind {
        switch kind {
        case .key:
            return .key
        case .string:
            return .string
        case .number:
            return .number
        case .literal:
            return .literal
        case .punctuation:
            return .punctuation
        }
    }

    /// 逐行着色，不改变原文字符或规范化形式。
    /// 在 `NSMutableAttributedString` 的 `beginEditing`/`endEditing` 批处理内按 UTF-16 范围
    /// 一次性打标再转为 `AttributedString`，消除 `AttributedString` 反复就地切分或逐段
    /// append 导致的 run 表重排开销。
    static func highlight(line: String) -> AttributedString {
        guard !line.isEmpty else { return AttributedString() }
        let tokens = JSONHighlighting.tokens(in: line)
        let primaryColor = ToolPalette.textPrimary
        let mutable = NSMutableAttributedString(string: line, attributes: [.foregroundColor: primaryColor])
        guard !tokens.isEmpty else {
            return AttributedString(mutable)
        }

        let keyColor = IndexSyntaxToken.Kind.key.nsColor
        let stringColor = IndexSyntaxToken.Kind.string.nsColor
        let numberColor = IndexSyntaxToken.Kind.number.nsColor
        let literalColor = IndexSyntaxToken.Kind.literal.nsColor
        let punctuationColor = IndexSyntaxToken.Kind.punctuation.nsColor

        var mutableLine = line
        let isStrictASCII: Bool = mutableLine.withUTF8 { bytes in
            for b in bytes where b >= 0x80 || b == 0x0D { return false }
            return true
        }

        mutable.beginEditing()
        if isStrictASCII {
            let totalUTF16 = mutable.length
            for token in tokens {
                guard token.length > 0, token.start >= 0, token.start + token.length <= totalUTF16 else {
                    continue
                }
                let color: NSColor = switch token.kind {
                case .key: keyColor
                case .string: stringColor
                case .number: numberColor
                case .literal: literalColor
                case .punctuation: punctuationColor
                }
                mutable.addAttribute(.foregroundColor, value: color, range: NSRange(location: token.start, length: token.length))
            }
        } else {
            let utf16 = line.utf16
            var charIdx = line.startIndex
            var charOffset = 0
            var utf16Offset = 0
            let endIdx = line.endIndex

            for token in tokens {
                guard token.length > 0, token.start >= charOffset else { continue }
                while charOffset < token.start && charIdx < endIdx {
                    let next = line.index(after: charIdx)
                    utf16Offset += utf16.distance(from: charIdx, to: next)
                    charIdx = next
                    charOffset += 1
                }
                let startUTF16 = utf16Offset
                let targetEnd = token.start + token.length
                while charOffset < targetEnd && charIdx < endIdx {
                    let next = line.index(after: charIdx)
                    utf16Offset += utf16.distance(from: charIdx, to: next)
                    charIdx = next
                    charOffset += 1
                }
                guard charOffset == targetEnd else { break }
                let utf16Len = utf16Offset - startUTF16
                guard utf16Len > 0 else { continue }
                let color: NSColor = switch token.kind {
                case .key: keyColor
                case .string: stringColor
                case .number: numberColor
                case .literal: literalColor
                case .punctuation: punctuationColor
                }
                mutable.addAttribute(.foregroundColor, value: color, range: NSRange(location: startUTF16, length: utf16Len))
            }
        }
        mutable.endEditing()
        return AttributedString(mutable)
    }
}
