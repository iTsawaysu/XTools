import AppKit
import XToolsCore

enum JSONSyntaxHighlighter {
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
