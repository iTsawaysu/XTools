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
    static func highlight(line: String) -> AttributedString {
        var out = AttributedString(line)
        out.appKit.foregroundColor = ToolPalette.textPrimary

        for token in JSONHighlighting.tokens(in: line) {
            guard let range = attributedRange(for: token, in: out) else {
                continue
            }

            out[range].appKit.foregroundColor = tokenKind(for: token.kind).nsColor
        }
        return out
    }

    private static func attributedRange(
        for token: JSONHighlightToken,
        in string: AttributedString
    ) -> Range<AttributedString.Index>? {
        guard token.length > 0,
              let start = string.characters.index(
                string.startIndex,
                offsetBy: token.start,
                limitedBy: string.endIndex
              ),
              let end = string.characters.index(
                start,
                offsetBy: token.length,
                limitedBy: string.endIndex
              ) else {
            return nil
        }

        return start..<end
    }
}
