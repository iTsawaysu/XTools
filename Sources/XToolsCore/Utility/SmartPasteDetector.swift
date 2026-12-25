import Foundation

public enum SmartPasteDetector {
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        case json
        case jwt
        case html
        case xml
        case cssColor
        case unixTimestamp
        case urlEncoded
        case dataURL
        case base64
    }

    public static let maxInspectedLength = 32 * 1024

    public static func isWithinCharacterLimit(_ text: String, limit: Int) -> Bool {
        guard limit >= 0 else { return false }
        if text.utf8.count <= limit { return true }
        guard let boundary = text.index(
            text.startIndex,
            offsetBy: limit,
            limitedBy: text.endIndex
        ) else {
            return true
        }
        return boundary == text.endIndex
    }

    public static func detect(_ raw: String) -> Kind? {
        let text = fastTrimWhitespaceAndNewlines(raw)
        guard !text.isEmpty, isWithinCharacterLimit(text, limit: maxInspectedLength) else { return nil }

        if let kind = detectTokenLike(text) {
            return kind
        }
        if let kind = detectStructuredText(text) {
            return kind
        }
        return detectEncodedText(text)
    }

    private static func fastTrimWhitespaceAndNewlines(_ raw: String) -> String {
        let utf8 = raw.utf8
        guard let first = utf8.first, let last = utf8.last else { return "" }
        let firstNonWS = first < 0x80 && first != 0x20 && !(first >= 0x09 && first <= 0x0D)
        let lastNonWS = last < 0x80 && last != 0x20 && !(last >= 0x09 && last <= 0x0D)
        if firstNonWS && lastNonWS {
            return raw
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func detectTokenLike(_ text: String) -> Kind? {
        let byteCount = text.utf8.count
        guard byteCount <= 8 * 1024 * 4 else { return nil }
        guard let firstByte = text.utf8.first else { return nil }
        if firstByte == UInt8(ascii: "{") || firstByte == UInt8(ascii: "[") || firstByte == UInt8(ascii: "<") {
            return nil
        }

        if byteCount <= 64 * 4,
           firstByte == UInt8(ascii: "#") || (firstByte | 0x20) == UInt8(ascii: "r") || (firstByte | 0x20) == UInt8(ascii: "h"),
           !containsLineBreak(text),
           isCSSColor(text) {
            return .cssColor
        }

        if byteCount <= 64,
           firstByte == UInt8(ascii: "-") || (firstByte >= 0x30 && firstByte <= 0x39) || firstByte >= 0x80,
           !containsLineBreak(text),
           isUnixTimestamp(text) {
            return .unixTimestamp
        }

        if byteCount <= 8 * 1024,
           isJWT(text) {
            return .jwt
        }
        return nil
    }

    private static func containsLineBreak(_ text: String) -> Bool {
        for byte in text.utf8 {
            if byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C {
                return true
            }
            if byte >= 0x80 {
                return text.contains(where: \.isNewline)
            }
        }
        return false
    }

    private static let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
    private static let cssColorAllowed = CharacterSet(charactersIn: "0123456789.,% ")
    private static let hexDigitsWithUpper = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    private static func isCSSColor(_ text: String) -> Bool {
        guard text.count <= 64 else { return false }

        let lowercased = text.lowercased()

        if lowercased.hasPrefix("#") {
            let digits = lowercased.dropFirst()
            guard [3, 4, 6, 8].contains(digits.count) else { return false }
            return digits.unicodeScalars.allSatisfy(hexDigits.contains)
        }

        let functions = ["rgb(", "rgba(", "hsl(", "hsla("]
        guard let function = functions.first(where: { lowercased.hasPrefix($0) }),
              lowercased.hasSuffix(")") else {
            return false
        }

        let body = lowercased.dropFirst(function.count).dropLast()
        guard !body.isEmpty else { return false }
        return body.unicodeScalars.allSatisfy(cssColorAllowed.contains)
    }

    private static func isUnixTimestamp(_ text: String) -> Bool {
        var digits = Substring(text)
        var isNegative = false
        if digits.hasPrefix("-") {
            isNegative = true
            digits = digits.dropFirst()
        }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return false }
        guard [9, 10, 12, 13].contains(digits.count) else { return false }

        let seconds: Int64?
        switch digits.count {
        case 9, 10:
            seconds = Int64(digits)
        default:
            seconds = Int64(digits).map { $0 / 1000 }
        }

        guard var value = seconds else { return false }
        if isNegative {
            value = -value
        }

        return (978_307_200...4_102_444_800).contains(value)
    }

    private static func isJWT(_ text: String) -> Bool {
        var dotCount = 0
        var lastDot = -1
        var i = 0
        for byte in text.utf8 {
            if byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C {
                return false
            }
            if byte >= 0x80 {
                return false
            }
            if byte == UInt8(ascii: ".") {
                if i == lastDot + 1 { return false }
                lastDot = i
                dotCount += 1
                if dotCount > 2 { return false }
            }
            i += 1
        }
        guard dotCount == 2, lastDot < i - 1 else { return false }
        return (try? JWTParser.parse(text)) != nil
    }

    private static func detectStructuredText(_ text: String) -> Kind? {
        guard let first = text.utf8.first else { return nil }

        if first == UInt8(ascii: "{") || first == UInt8(ascii: "[") {
            guard let last = text.utf8.last,
                  last == UInt8(ascii: "}") || last == UInt8(ascii: "]") else { return nil }
            return JSONFormatting.isValidJSON(text) ? .json : nil
        }

        if first == UInt8(ascii: "<") {
            guard isWellFormedXML(text) else { return nil }
            return isHTMLDocument(text) ? .html : .xml
        }

        return nil
    }

    private static func isHTMLDocument(_ text: String) -> Bool {
        var mutable = text
        return mutable.withUTF8 { bytes in
            let count = bytes.count
            var hasHTMLMarker = false
            var hasClosingTag = false
            var i = 0
            while i < count {
                guard bytes[i] == UInt8(ascii: "<") else {
                    i += 1
                    continue
                }
                if i + 1 < count && bytes[i + 1] == UInt8(ascii: "/") {
                    hasClosingTag = true
                    if hasHTMLMarker { return true }
                    i += 2
                    continue
                }
                if matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<!doctype html") {
                    return true
                }
                if !hasHTMLMarker {
                    if matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<html")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<body")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<div")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<span")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<p>")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<a ")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<meta ")
                        || matchesASCIIPrefixCaseInsensitive(bytes, at: i, pattern: "<head") {
                        hasHTMLMarker = true
                        if hasClosingTag { return true }
                    }
                }
                i += 1
            }
            return hasHTMLMarker && hasClosingTag
        }
    }

    @inline(__always)
    private static func matchesASCIIPrefixCaseInsensitive(
        _ bytes: UnsafeBufferPointer<UInt8>,
        at start: Int,
        pattern: StaticString
    ) -> Bool {
        let patLen = pattern.utf8CodeUnitCount
        guard start + patLen <= bytes.count else { return false }
        return pattern.withUTF8Buffer { pat in
            for offset in 0..<patLen {
                let raw = bytes[start + offset]
                let lower = (raw >= 0x41 && raw <= 0x5A) ? (raw &+ 32) : raw
                if lower != pat[offset] { return false }
            }
            return true
        }
    }

    private static func isWellFormedXML(_ text: String) -> Bool {
        guard text.utf8.last == UInt8(ascii: ">") else { return false }
        var mutable = text
        if let fastResult = mutable.withUTF8({ fastCheckWellFormedXML($0) }) {
            return fastResult
        }
        guard let data = text.data(using: .utf8) else { return false }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        return parser.parse()
    }

    private static func fastCheckWellFormedXML(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool? {
        let count = bytes.count
        var i = 0
        var stack: [Range<Int>] = []
        stack.reserveCapacity(16)
        var sawRoot = false
        var attrNames: [Range<Int>] = []
        attrNames.reserveCapacity(8)

        @inline(__always)
        func isXMLWS(_ b: UInt8) -> Bool {
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
        }

        @inline(__always)
        func isASCIINameStart(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
        }

        @inline(__always)
        func isASCIINameChar(_ b: UInt8) -> Bool {
            isASCIINameStart(b) || (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x2E
        }

        func rangesEqual(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
            guard a.count == b.count else { return false }
            var offset = 0
            while offset < a.count {
                if bytes[a.lowerBound + offset] != bytes[b.lowerBound + offset] { return false }
                offset += 1
            }
            return true
        }

        func parseEntityReference(from ampIndex: Int) -> (nextIndex: Int, fallback: Bool)? {
            var k = ampIndex + 1
            guard k < count else { return nil }
            if bytes[k] == UInt8(ascii: "#") {
                k += 1
                guard k < count else { return nil }
                var codePoint: UInt32 = 0
                if bytes[k] == UInt8(ascii: "x") {
                    k += 1
                    let digitStart = k
                    while k < count && bytes[k] != UInt8(ascii: ";") {
                        let b = bytes[k]
                        let d: UInt32
                        if b >= 0x30 && b <= 0x39 { d = UInt32(b - 0x30) }
                        else if b >= 0x41 && b <= 0x46 { d = UInt32(b - 0x41 + 10) }
                        else if b >= 0x61 && b <= 0x66 { d = UInt32(b - 0x61 + 10) }
                        else { return nil }
                        if codePoint <= 0x10FFFF { codePoint = (codePoint << 4) | d }
                        k += 1
                    }
                    guard k < count, k > digitStart else { return nil }
                } else {
                    let digitStart = k
                    while k < count && bytes[k] != UInt8(ascii: ";") {
                        let b = bytes[k]
                        guard b >= 0x30 && b <= 0x39 else { return nil }
                        if codePoint <= 0x10FFFF { codePoint = codePoint * 10 + UInt32(b - 0x30) }
                        k += 1
                    }
                    guard k < count, k > digitStart else { return nil }
                }
                let validChar = codePoint == 0x09 || codePoint == 0x0A || codePoint == 0x0D
                    || (codePoint >= 0x20 && codePoint <= 0xD7FF)
                    || (codePoint >= 0xE000 && codePoint <= 0xFFFD)
                    || (codePoint >= 0x10000 && codePoint <= 0x10FFFF)
                guard validChar else { return nil }
                return (k + 1, false)
            }
            let nameStart = k
            while k < count && bytes[k] != UInt8(ascii: ";") {
                if bytes[k] >= 0x80 { return (k, true) }
                k += 1
            }
            guard k < count else { return nil }
            let len = k - nameStart
            if (len == 2 && bytes[nameStart] == UInt8(ascii: "l") && bytes[nameStart + 1] == UInt8(ascii: "t"))
                || (len == 2 && bytes[nameStart] == UInt8(ascii: "g") && bytes[nameStart + 1] == UInt8(ascii: "t"))
                || (len == 3 && bytes[nameStart] == UInt8(ascii: "a") && bytes[nameStart + 1] == UInt8(ascii: "m") && bytes[nameStart + 2] == UInt8(ascii: "p"))
                || (len == 4 && bytes[nameStart] == UInt8(ascii: "q") && bytes[nameStart + 1] == UInt8(ascii: "u") && bytes[nameStart + 2] == UInt8(ascii: "o") && bytes[nameStart + 3] == UInt8(ascii: "t"))
                || (len == 4 && bytes[nameStart] == UInt8(ascii: "a") && bytes[nameStart + 1] == UInt8(ascii: "p") && bytes[nameStart + 2] == UInt8(ascii: "o") && bytes[nameStart + 3] == UInt8(ascii: "s")) {
                return (k + 1, false)
            }
            return (k + 1, true)
        }

        @inline(__always)
        func isForbiddenUTF8NonCharacter(at index: Int) -> Bool {
            bytes[index] == 0xEF
                && index + 2 < count
                && bytes[index + 1] == 0xBF
                && (bytes[index + 2] == 0xBE || bytes[index + 2] == 0xBF)
        }

        while i < count {
            let b = bytes[i]
            if b != UInt8(ascii: "<") {
                if stack.isEmpty {
                    guard isXMLWS(b) else { return false }
                    i += 1
                    continue
                }
                while i < count {
                    let c = bytes[i]
                    if c == UInt8(ascii: "<") { break }
                    if c == UInt8(ascii: "&") {
                        guard let ref = parseEntityReference(from: i) else { return false }
                        if ref.fallback { return nil }
                        i = ref.nextIndex
                        continue
                    }
                    if c == UInt8(ascii: "]"), i + 2 < count,
                       bytes[i + 1] == UInt8(ascii: "]"),
                       bytes[i + 2] == UInt8(ascii: ">") {
                        return false
                    }
                    if (c < 0x20 && !isXMLWS(c)) || isForbiddenUTF8NonCharacter(at: i) { return false }
                    i += 1
                }
                continue
            }

            guard i + 1 < count else { return false }
            let next = bytes[i + 1]
            if next == UInt8(ascii: "/") {
                guard let expected = stack.popLast() else { return false }
                var k = i + 2
                let nameStart = k
                guard k < count else { return false }
                if bytes[k] >= 0x80 || bytes[k] == UInt8(ascii: ":") { return nil }
                guard isASCIINameStart(bytes[k]) else { return false }
                k += 1
                while k < count {
                    let c = bytes[k]
                    if c >= 0x80 || c == UInt8(ascii: ":") { return nil }
                    if isASCIINameChar(c) { k += 1 } else { break }
                }
                guard rangesEqual(nameStart..<k, expected) else { return false }
                while k < count && isXMLWS(bytes[k]) { k += 1 }
                guard k < count && bytes[k] == UInt8(ascii: ">") else { return false }
                i = k + 1
                continue
            }

            if next == UInt8(ascii: "!") {
                if i + 3 < count && bytes[i + 2] == UInt8(ascii: "-") && bytes[i + 3] == UInt8(ascii: "-") {
                    var k = i + 4
                    var closed = false
                    while k + 2 < count {
                        let c = bytes[k]
                        if (c < 0x20 && !isXMLWS(c)) || isForbiddenUTF8NonCharacter(at: k) { return false }
                        if c == UInt8(ascii: "-") && bytes[k + 1] == UInt8(ascii: "-") {
                            guard bytes[k + 2] == UInt8(ascii: ">") else { return false }
                            i = k + 3
                            closed = true
                            break
                        }
                        k += 1
                    }
                    guard closed else { return false }
                    continue
                }
                if i + 8 < count,
                   bytes[i + 2] == UInt8(ascii: "["),
                   bytes[i + 3] == UInt8(ascii: "C"),
                   bytes[i + 4] == UInt8(ascii: "D"),
                   bytes[i + 5] == UInt8(ascii: "A"),
                   bytes[i + 6] == UInt8(ascii: "T"),
                   bytes[i + 7] == UInt8(ascii: "A"),
                   bytes[i + 8] == UInt8(ascii: "[") {
                    guard !stack.isEmpty else { return false }
                    var k = i + 9
                    var closed = false
                    while k + 2 < count {
                        let c = bytes[k]
                        if (c < 0x20 && !isXMLWS(c)) || isForbiddenUTF8NonCharacter(at: k) { return false }
                        if c == UInt8(ascii: "]") && bytes[k + 1] == UInt8(ascii: "]") && bytes[k + 2] == UInt8(ascii: ">") {
                            i = k + 3
                            closed = true
                            break
                        }
                        k += 1
                    }
                    guard closed else { return false }
                    continue
                }
                return nil
            }

            if next == UInt8(ascii: "?") {
                return nil
            }

            if stack.isEmpty {
                guard !sawRoot else { return false }
                sawRoot = true
            }
            var k = i + 1
            let nameStart = k
            if bytes[k] >= 0x80 || bytes[k] == UInt8(ascii: ":") { return nil }
            guard isASCIINameStart(bytes[k]) else { return false }
            k += 1
            while k < count {
                let c = bytes[k]
                if c >= 0x80 || c == UInt8(ascii: ":") { return nil }
                if isASCIINameChar(c) { k += 1 } else { break }
            }
            let tagName = nameStart..<k
            attrNames.removeAll(keepingCapacity: true)
            var selfClosing = false

            while true {
                let wsStart = k
                while k < count && isXMLWS(bytes[k]) { k += 1 }
                guard k < count else { return false }
                let c = bytes[k]
                if c == UInt8(ascii: ">") {
                    k += 1
                    break
                }
                if c == UInt8(ascii: "/") {
                    guard k + 1 < count && bytes[k + 1] == UInt8(ascii: ">") else { return false }
                    selfClosing = true
                    k += 2
                    break
                }
                guard k > wsStart else { return false }
                let attrStart = k
                if c >= 0x80 || c == UInt8(ascii: ":") { return nil }
                guard isASCIINameStart(c) else { return false }
                k += 1
                while k < count {
                    let ac = bytes[k]
                    if ac >= 0x80 || ac == UInt8(ascii: ":") { return nil }
                    if isASCIINameChar(ac) { k += 1 } else { break }
                }
                let attrRange = attrStart..<k
                for existing in attrNames where rangesEqual(existing, attrRange) {
                    return false
                }
                attrNames.append(attrRange)

                while k < count && isXMLWS(bytes[k]) { k += 1 }
                guard k < count && bytes[k] == UInt8(ascii: "=") else { return false }
                k += 1
                while k < count && isXMLWS(bytes[k]) { k += 1 }
                guard k < count else { return false }
                let quote = bytes[k]
                guard quote == 0x22 || quote == 0x27 else { return false }
                k += 1
                var closedQuote = false
                while k < count {
                    let vc = bytes[k]
                    if vc == quote {
                        k += 1
                        closedQuote = true
                        break
                    }
                    if vc == UInt8(ascii: "<") { return false }
                    if vc == UInt8(ascii: "&") {
                        guard let ref = parseEntityReference(from: k) else { return false }
                        if ref.fallback { return nil }
                        k = ref.nextIndex
                        continue
                    }
                    if (vc < 0x20 && !isXMLWS(vc)) || isForbiddenUTF8NonCharacter(at: k) { return false }
                    k += 1
                }
                guard closedQuote else { return false }
            }

            if !selfClosing {
                guard stack.count < 256 else { return nil }
                stack.append(tagName)
            }
            i = k
        }

        return sawRoot && stack.isEmpty
    }

    private static func detectEncodedText(_ text: String) -> Kind? {
        if isDataURL(text) {
            return .dataURL
        }

        if isPercentEncoded(text) {
            return .urlEncoded
        }

        if isBase64(text) {
            return .base64
        }

        return nil
    }

    private static func isDataURL(_ text: String) -> Bool {
        let utf8 = text.utf8
        guard utf8.count >= 6 else { return false }
        var it = utf8.makeIterator()
        guard let b0 = it.next(), (b0 | 0x20) == UInt8(ascii: "d"),
              let b1 = it.next(), (b1 | 0x20) == UInt8(ascii: "a"),
              let b2 = it.next(), (b2 | 0x20) == UInt8(ascii: "t"),
              let b3 = it.next(), (b3 | 0x20) == UInt8(ascii: "a"),
              let b4 = it.next(), b4 == UInt8(ascii: ":") else {
            return false
        }
        if let b5 = it.next(), b5 >= 0x80, !text.prefix(5).lowercased().hasPrefix("data:") {
            return false
        }
        guard let comma = text.firstIndex(of: ",") else {
            return false
        }

        let metadata = text[text.index(text.startIndex, offsetBy: 5)..<comma]
        let metadataParts = metadata.split(separator: ";", omittingEmptySubsequences: false)
        guard metadataParts.last?.lowercased() == "base64" else { return false }

        let payloadStart = text.index(after: comma)
        let payload = text[payloadStart...]
        guard !payload.isEmpty,
              let data = Data(base64Encoded: String(payload))
        else {
            return false
        }
        return !data.isEmpty
    }

    private static func isPercentEncoded(_ text: String) -> Bool {
        var escapeCount = 0
        var hasNonASCII = false
        var mutable = text
        let preflightOK = mutable.withUTF8 { bytes -> Bool in
            let count = bytes.count
            guard count >= 6, let base = bytes.baseAddress else { return false }
            guard let firstPct = memchr(base, Int32(0x25), count) else { return false }
            let firstOffset = UnsafeRawPointer(firstPct) - UnsafeRawPointer(base)
            guard firstOffset + 5 < count,
                  memchr(base + firstOffset + 3, Int32(0x25), count - firstOffset - 3) != nil else {
                return false
            }
            var i = 0
            while i < count {
                let b = bytes[i]
                if b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C { return false }
                if b >= 0x80 {
                    hasNonASCII = true
                    i += 1
                    continue
                }
                if b == UInt8(ascii: "%") {
                    guard i + 2 < count,
                          isASCIIHex(bytes[i + 1]),
                          isASCIIHex(bytes[i + 2]) else { return false }
                    escapeCount += 1
                    i += 3
                    continue
                }
                i += 1
            }
            return escapeCount >= 2
        }
        guard preflightOK else { return false }
        if hasNonASCII {
            guard !text.contains(where: \.isNewline), isWithinCharacterLimit(text, limit: 8 * 1024) else {
                return false
            }
        } else if text.utf8.count > 8 * 1024 {
            return false
        }

        guard let decoded = try? URLPercentCoding.decode(text), decoded != text else { return false }
        return true
    }

    @inline(__always)
    private static func isASCIIHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    private static let strictBase64Table: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for i in 0..<26 { table[Int(UInt8(ascii: "A")) + i] = Int8(i) }
        for i in 0..<26 { table[Int(UInt8(ascii: "a")) + i] = Int8(26 + i) }
        for i in 0..<10 { table[Int(UInt8(ascii: "0")) + i] = Int8(52 + i) }
        table[Int(UInt8(ascii: "+"))] = 62
        table[Int(UInt8(ascii: "/"))] = 63
        return table
    }()

    private static func isBase64(_ text: String) -> Bool {
        var mutable = text
        return mutable.withUTF8 { bytes in
            let count = bytes.count
            guard count >= 16, (count & 3) == 0 else { return false }

            var padCount = 0
            if bytes[count - 1] == UInt8(ascii: "=") {
                padCount = 1
                if bytes[count - 2] == UInt8(ascii: "=") {
                    padCount = 2
                }
            }
            let fullGroupsEnd = padCount == 0 ? count : count - 4

            var utf8Needed = 0
            var utf8MinNext: UInt8 = 0x80
            var utf8MaxNext: UInt8 = 0xBF
            var decodedBytes = 0

            @inline(__always)
            func feedUTF8(_ b: UInt8) -> Bool {
                decodedBytes += 1
                if utf8Needed == 0 {
                    if b < 0x80 { return true }
                    if b >= 0xC2 && b <= 0xDF {
                        utf8Needed = 1
                        utf8MinNext = 0x80
                        utf8MaxNext = 0xBF
                        return true
                    }
                    if b >= 0xE0 && b <= 0xEF {
                        utf8Needed = 2
                        utf8MinNext = (b == 0xE0) ? 0xA0 : 0x80
                        utf8MaxNext = (b == 0xED) ? 0x9F : 0xBF
                        return true
                    }
                    if b >= 0xF0 && b <= 0xF4 {
                        utf8Needed = 3
                        utf8MinNext = (b == 0xF0) ? 0x90 : 0x80
                        utf8MaxNext = (b == 0xF4) ? 0x8F : 0xBF
                        return true
                    }
                    return false
                }
                guard b >= utf8MinNext && b <= utf8MaxNext else { return false }
                utf8Needed -= 1
                utf8MinNext = 0x80
                utf8MaxNext = 0xBF
                return true
            }

            return strictBase64Table.withUnsafeBufferPointer { table in
                var i = 0
                while i < fullGroupsEnd {
                    let v0 = Int32(table[Int(bytes[i])])
                    let v1 = Int32(table[Int(bytes[i + 1])])
                    let v2 = Int32(table[Int(bytes[i + 2])])
                    let v3 = Int32(table[Int(bytes[i + 3])])
                    guard (v0 | v1 | v2 | v3) >= 0 else { return false }
                    let word = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3
                    if !feedUTF8(UInt8(truncatingIfNeeded: word >> 16))
                        || !feedUTF8(UInt8(truncatingIfNeeded: word >> 8))
                        || !feedUTF8(UInt8(truncatingIfNeeded: word)) {
                        return false
                    }
                    i += 4
                }

                if padCount == 1 {
                    let v0 = Int32(table[Int(bytes[fullGroupsEnd])])
                    let v1 = Int32(table[Int(bytes[fullGroupsEnd + 1])])
                    let v2 = Int32(table[Int(bytes[fullGroupsEnd + 2])])
                    guard (v0 | v1 | v2) >= 0, (v2 & 0x03) == 0 else { return false }
                    if !feedUTF8(UInt8(truncatingIfNeeded: (v0 << 2) | (v1 >> 4)))
                        || !feedUTF8(UInt8(truncatingIfNeeded: (v1 << 4) | (v2 >> 2))) {
                        return false
                    }
                } else if padCount == 2 {
                    let v0 = Int32(table[Int(bytes[fullGroupsEnd])])
                    let v1 = Int32(table[Int(bytes[fullGroupsEnd + 1])])
                    guard (v0 | v1) >= 0, (v1 & 0x0F) == 0 else { return false }
                    if !feedUTF8(UInt8(truncatingIfNeeded: (v0 << 2) | (v1 >> 4))) {
                        return false
                    }
                }

                return decodedBytes > 0 && utf8Needed == 0
            }
        }
    }
}
