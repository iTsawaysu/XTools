import Foundation

public struct JSONHighlightToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case key
        case string
        case number
        case literal
        case punctuation
    }

    public let kind: Kind
    public let start: Int
    public let length: Int

    public init(kind: Kind, start: Int, length: Int) {
        self.kind = kind
        self.start = start
        self.length = length
    }
}

public enum JSONHighlighting {
    public static func tokens(in line: String) -> [JSONHighlightToken] {
        guard !line.isEmpty else { return [] }
        var mutable = line
        if let asciiTokens = mutable.withUTF8({ bytes -> [JSONHighlightToken]? in
            // 排除非 ASCII（可能含组合音标或 Unicode 数字）与 CR（\r\n 合并为单个 Character），
            // 保证字节偏移严格等于 Swift Character 偏移。
            for i in 0..<bytes.count {
                let b = bytes[i]
                if b >= 0x80 || b == 0x0D { return nil }
            }
            return tokenizeASCII(bytes)
        }) {
            return asciiTokens
        }
        return tokenizeUnicode(line)
    }

    private static func tokenizeASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> [JSONHighlightToken] {
        let count = bytes.count
        var tokens: [JSONHighlightToken] = []
        tokens.reserveCapacity(max(4, count / 6))
        var index = 0

        while index < count {
            let b = bytes[index]
            if b == 0x22 { // "
                var end = index + 1
                var escaped = false
                while end < count {
                    let current = bytes[end]
                    if escaped {
                        escaped = false
                    } else if current == 0x5C { // \
                        escaped = true
                    } else if current == 0x22 { // "
                        break
                    }
                    end += 1
                }
                let tokenEnd = end < count ? end + 1 : count
                var lookahead = tokenEnd
                while lookahead < count && (bytes[lookahead] == 0x20 || bytes[lookahead] == 0x09) {
                    lookahead += 1
                }
                let kind: JSONHighlightToken.Kind = (lookahead < count && bytes[lookahead] == 0x3A) ? .key : .string
                tokens.append(JSONHighlightToken(kind: kind, start: index, length: tokenEnd - index))
                index = tokenEnd
                continue
            }

            if b == 0x2D || (b >= 0x30 && b <= 0x39) {
                var end = index + 1
                while end < count {
                    let c = bytes[end]
                    if (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x65 || c == 0x45 || c == 0x2B || c == 0x2D {
                        end += 1
                    } else {
                        break
                    }
                }
                tokens.append(JSONHighlightToken(kind: .number, start: index, length: end - index))
                index = end
                continue
            }

            if b == UInt8(ascii: "t"), index + 4 <= count,
               bytes[index + 1] == UInt8(ascii: "r"),
               bytes[index + 2] == UInt8(ascii: "u"),
               bytes[index + 3] == UInt8(ascii: "e") {
                tokens.append(JSONHighlightToken(kind: .literal, start: index, length: 4))
                index += 4
                continue
            }
            if b == UInt8(ascii: "f"), index + 5 <= count,
               bytes[index + 1] == UInt8(ascii: "a"),
               bytes[index + 2] == UInt8(ascii: "l"),
               bytes[index + 3] == UInt8(ascii: "s"),
               bytes[index + 4] == UInt8(ascii: "e") {
                tokens.append(JSONHighlightToken(kind: .literal, start: index, length: 5))
                index += 5
                continue
            }
            if b == UInt8(ascii: "n"), index + 4 <= count,
               bytes[index + 1] == UInt8(ascii: "u"),
               bytes[index + 2] == UInt8(ascii: "l"),
               bytes[index + 3] == UInt8(ascii: "l") {
                tokens.append(JSONHighlightToken(kind: .literal, start: index, length: 4))
                index += 4
                continue
            }

            switch b {
            case UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "["),
                 UInt8(ascii: "]"), UInt8(ascii: ":"), UInt8(ascii: ","):
                tokens.append(JSONHighlightToken(kind: .punctuation, start: index, length: 1))
            default:
                break
            }
            index += 1
        }
        return tokens
    }

    private static func tokenizeUnicode(_ line: String) -> [JSONHighlightToken] {
        var tokens: [JSONHighlightToken] = []
        var idx = line.startIndex
        var charOffset = 0
        let endIdx = line.endIndex

        while idx < endIdx {
            let character = line[idx]

            if character.unicodeScalars.first?.value == 0x22 {
                let startOffset = charOffset
                var scanIdx = line.index(after: idx)
                var scanOffset = charOffset + 1
                var escaped = false
                while scanIdx < endIdx {
                    let current = line[scanIdx]
                    if escaped {
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current.unicodeScalars.first?.value == 0x22 {
                        break
                    }
                    scanIdx = line.index(after: scanIdx)
                    scanOffset += 1
                }

                let tokenEndIdx = scanIdx < endIdx ? line.index(after: scanIdx) : endIdx
                let tokenEndOffset = scanIdx < endIdx ? scanOffset + 1 : scanOffset
                var lookahead = tokenEndIdx
                while lookahead < endIdx, line[lookahead] == " " || line[lookahead] == "\t" {
                    lookahead = line.index(after: lookahead)
                }
                let kind: JSONHighlightToken.Kind = (lookahead < endIdx && line[lookahead] == ":") ? .key : .string
                tokens.append(JSONHighlightToken(kind: kind, start: startOffset, length: tokenEndOffset - startOffset))
                idx = tokenEndIdx
                charOffset = tokenEndOffset
                continue
            }

            if character == "-" || character.isNumber {
                let startOffset = charOffset
                var scanIdx = line.index(after: idx)
                var scanOffset = charOffset + 1
                while scanIdx < endIdx {
                    let current = line[scanIdx]
                    if current.isNumber || current == "." || current == "e" || current == "E" || current == "+" || current == "-" {
                        scanIdx = line.index(after: scanIdx)
                        scanOffset += 1
                    } else {
                        break
                    }
                }
                tokens.append(JSONHighlightToken(kind: .number, start: startOffset, length: scanOffset - startOffset))
                idx = scanIdx
                charOffset = scanOffset
                continue
            }

            if character == "t" || character == "f" || character == "n" {
                let rest = line[idx...]
                let matchedLength: Int?
                if character == "t", rest.hasPrefix("true") {
                    matchedLength = 4
                } else if character == "f", rest.hasPrefix("false") {
                    matchedLength = 5
                } else if character == "n", rest.hasPrefix("null") {
                    matchedLength = 4
                } else {
                    matchedLength = nil
                }
                if let matchedLength {
                    tokens.append(JSONHighlightToken(kind: .literal, start: charOffset, length: matchedLength))
                    idx = line.index(idx, offsetBy: matchedLength)
                    charOffset += matchedLength
                    continue
                }
            }

            switch character {
            case "{", "}", "[", "]", ":", ",":
                tokens.append(JSONHighlightToken(kind: .punctuation, start: charOffset, length: 1))
            default:
                break
            }

            idx = line.index(after: idx)
            charOffset += 1
        }

        return tokens
    }
}
