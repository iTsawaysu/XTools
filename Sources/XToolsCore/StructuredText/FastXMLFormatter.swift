import Foundation

enum FastXMLFormatter {
    private struct Span {
        let start: Int
        let end: Int
    }

    private struct RawAttribute {
        let name: Span
        let quote: UInt8
        let value: Span
        let isXMLNS: Bool
    }

    private enum NodePayload {
        case element(name: Span, attrStart: Int, attrCount: Int, isSelfClosing: Bool)
        case text(span: Span, isWhitespaceOnly: Bool)
        case cdata(span: Span, isWhitespaceOnly: Bool)
        case comment(span: Span)
        case pi(span: Span)
    }

    private struct Node {
        var payload: NodePayload
        var firstChild: Int = -1
        var lastChild: Int = -1
        var nextSibling: Int = -1
        var hasStructuredChild: Bool = false
        var hasSignificantText: Bool = false
    }

    private struct ByteOutput {
        let format = "XML"
        var bytes: [UInt8] = []
        let limit: Int
        var opCount = 0

        init(capacity: Int) {
            self.limit = StructuredTextExecution.outputByteLimit
            self.bytes.reserveCapacity(min(capacity, limit))
        }

        mutating func reserve(_ additional: Int) throws {
            guard additional >= 0, additional <= limit - bytes.count else {
                throw StructuredTextResourceError(format: format, reason: "结果超过处理容量上限")
            }
            if (opCount & 127) == 0 || additional >= 4096 {
                try StructuredTextExecution.checkCancellation()
            }
            opCount &+= 1
        }

        mutating func appendByte(_ b: UInt8) throws {
            try reserve(1)
            bytes.append(b)
        }

        mutating func appendSpaces(_ count: Int) throws {
            guard count > 0 else { return }
            try reserve(count)
            bytes.append(contentsOf: repeatElement(0x20, count: count))
        }

        mutating func appendSlice(_ source: [UInt8], _ span: Span) throws {
            let len = span.end - span.start
            guard len > 0 else { return }
            try reserve(len)
            bytes.append(contentsOf: source[span.start..<span.end])
        }

        mutating func appendASCII(_ literal: StaticString) throws {
            let len = literal.utf8CodeUnitCount
            guard len > 0 else { return }
            try reserve(len)
            literal.withUTF8Buffer { buf in
                bytes.append(contentsOf: buf)
            }
        }
    }

    static func formatIfEligible(
        _ input: String,
        indentWidth: Int,
        minify: Bool
    ) throws -> String? {
        let bytes = Array(input.utf8)
        guard !bytes.isEmpty else { return "" }

        if needsFoundationFallback(bytes) {
            return nil
        }

        var nodes: [Node] = []
        nodes.reserveCapacity(max(16, bytes.count / 16))
        var attrs: [RawAttribute] = []
        attrs.reserveCapacity(max(8, bytes.count / 32))

        nodes.append(Node(payload: .element(name: Span(start: 0, end: 0), attrStart: 0, attrCount: 0, isSelfClosing: false)))

        guard try parseAndValidate(bytes: bytes, nodes: &nodes, attrs: &attrs) else {
            return nil
        }

        try StructuredTextExecution.checkCancellation()

        var out = ByteOutput(capacity: bytes.count + (minify ? 0 : bytes.count / 4))
        var childIndex = nodes[0].firstChild
        var wroteAnyTopLevel = false
        while childIndex >= 0 {
            let node = nodes[childIndex]
            switch node.payload {
            case .text:
                break
            case .element:
                if wroteAnyTopLevel { try out.appendByte(0x0A) }
                try renderElement(
                    nodeIndex: childIndex,
                    level: 0,
                    indentWidth: indentWidth,
                    minify: minify,
                    compactSubtree: false,
                    bytes: bytes,
                    nodes: nodes,
                    attrs: attrs,
                    out: &out
                )
                wroteAnyTopLevel = true
            case .comment(let span), .pi(let span), .cdata(let span, _):
                if wroteAnyTopLevel { try out.appendByte(0x0A) }
                try out.appendSlice(bytes, span)
                wroteAnyTopLevel = true
            }
            childIndex = node.nextSibling
        }

        try StructuredTextExecution.checkCancellation()
        return String(decoding: out.bytes, as: UTF8.self)
    }

    private static func needsFoundationFallback(_ bytes: [UInt8]) -> Bool {
        let count = bytes.count
        var i = 0
        while i < count {
            let b = bytes[i]
            if b < 0x20 {
                if b != 0x09 && b != 0x0A {
                    return true
                }
            } else if b == 0xEF, i + 2 < count, bytes[i + 1] == 0xBF,
                      (bytes[i + 2] == 0xBE || bytes[i + 2] == 0xBF) {
                return true
            } else if b == 0x78, i + 9 <= count,
                      bytes[i + 1] == 0x6D, bytes[i + 2] == 0x6C, bytes[i + 3] == 0x3A,
                      bytes[i + 4] == 0x73, bytes[i + 5] == 0x70, bytes[i + 6] == 0x61,
                      bytes[i + 7] == 0x63, bytes[i + 8] == 0x65 {
                return true
            } else if b == 0x3C, i + 2 < count, bytes[i + 1] == 0x21,
                      bytes[i + 2] != 0x2D, bytes[i + 2] != 0x5B {
                return true
            }
            i += 1
        }
        return false
    }

    @inline(__always)
    private static func isXMLNameStart(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x3A
    }

    @inline(__always)
    private static func isXMLNameChar(_ b: UInt8) -> Bool {
        isXMLNameStart(b) || (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x2E
    }

    private static func spansEqual(_ bytes: [UInt8], _ a: Span, _ b: Span) -> Bool {
        let len = a.end - a.start
        guard len == b.end - b.start else { return false }
        for k in 0..<len where bytes[a.start + k] != bytes[b.start + k] {
            return false
        }
        return true
    }

    private static func isValidEntityRef(_ bytes: [UInt8], ampPos: Int, limit: Int) -> Int? {
        var j = ampPos + 1
        guard j < limit else { return nil }
        if bytes[j] == 0x23 {
            return nil
        }

        let nameStart = j
        while j < limit && bytes[j] != 0x3B { j += 1 }
        guard j < limit else { return nil }
        let len = j - nameStart
        switch len {
        case 2:
            if bytes[nameStart] == 0x6C && bytes[nameStart + 1] == 0x74 { return j + 1 }
            if bytes[nameStart] == 0x67 && bytes[nameStart + 1] == 0x74 { return j + 1 }
        case 3:
            if bytes[nameStart] == 0x61 && bytes[nameStart + 1] == 0x6D && bytes[nameStart + 2] == 0x70 { return j + 1 }
        case 4:
            if bytes[nameStart] == 0x71 && bytes[nameStart + 1] == 0x75 && bytes[nameStart + 2] == 0x6F && bytes[nameStart + 3] == 0x74 { return j + 1 }
            if bytes[nameStart] == 0x61 && bytes[nameStart + 1] == 0x70 && bytes[nameStart + 2] == 0x6F && bytes[nameStart + 3] == 0x73 { return j + 1 }
        default:
            break
        }
        return nil
    }

    private static func isValidXMLDecl(_ bytes: [UInt8], start: Int, end: Int) -> Bool {
        var i = start + 5
        guard i < end, bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A else { return false }
        while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
        guard i + 7 <= end,
              bytes[i] == 0x76, bytes[i + 1] == 0x65, bytes[i + 2] == 0x72, bytes[i + 3] == 0x73,
              bytes[i + 4] == 0x69, bytes[i + 5] == 0x6F, bytes[i + 6] == 0x6E else { return false }
        i += 7
        while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
        guard i < end, bytes[i] == 0x3D else { return false }
        i += 1
        while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
        guard i < end, bytes[i] == 0x22 || bytes[i] == 0x27 else { return false }
        let q = bytes[i]
        i += 1
        guard i + 3 < end, bytes[i] == 0x31, bytes[i + 1] == 0x2E, bytes[i + 2] == 0x30, bytes[i + 3] == q else {
            return false
        }
        i += 4
        var sawEncoding = false
        var sawStandalone = false
        while i < end {
            let wsStart = i
            while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
            if i == end { return true }
            guard i > wsStart else { return false }
            let kStart = i
            while i < end && isXMLNameChar(bytes[i]) { i += 1 }
            let kLen = i - kStart
            let isEncoding = kLen == 8 && bytes[kStart] == 0x65 && bytes[kStart + 1] == 0x6E
                && bytes[kStart + 2] == 0x63 && bytes[kStart + 3] == 0x6F && bytes[kStart + 4] == 0x64
                && bytes[kStart + 5] == 0x69 && bytes[kStart + 6] == 0x6E && bytes[kStart + 7] == 0x67
            let isStandalone = kLen == 10 && bytes[kStart] == 0x73 && bytes[kStart + 1] == 0x74
                && bytes[kStart + 2] == 0x61 && bytes[kStart + 3] == 0x6E && bytes[kStart + 4] == 0x64
                && bytes[kStart + 5] == 0x61 && bytes[kStart + 6] == 0x6C && bytes[kStart + 7] == 0x6F
                && bytes[kStart + 8] == 0x6E && bytes[kStart + 9] == 0x65
            if isEncoding {
                guard !sawEncoding && !sawStandalone else { return false }
                sawEncoding = true
            } else if isStandalone {
                guard !sawStandalone else { return false }
                sawStandalone = true
            } else {
                return false
            }
            while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
            guard i < end, bytes[i] == 0x3D else { return false }
            i += 1
            while i < end && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A) { i += 1 }
            guard i < end, bytes[i] == 0x22 || bytes[i] == 0x27 else { return false }
            let aq = bytes[i]
            i += 1
            let vStart = i
            while i < end && bytes[i] != aq { i += 1 }
            guard i < end, i > vStart else { return false }
            if isStandalone {
                let vLen = i - vStart
                let isYes = vLen == 3 && bytes[vStart] == 0x79 && bytes[vStart + 1] == 0x65 && bytes[vStart + 2] == 0x73
                let isNo = vLen == 2 && bytes[vStart] == 0x6E && bytes[vStart + 1] == 0x6F
                guard isYes || isNo else { return false }
            }
            i += 1
        }
        return true
    }

    private static func parseAndValidate(
        bytes: [UInt8],
        nodes: inout [Node],
        attrs: inout [RawAttribute]
    ) throws -> Bool {
        let count = bytes.count
        var index = 0
        var step = 0
        var stack: [Int] = [0]
        stack.reserveCapacity(68)
        var rootElementCount = 0
        var declaredPrefixes: [[(prefix: Span, uri: Span)]] = []
        declaredPrefixes.reserveCapacity(16)

        func resolvedNamespaceURI(for prefix: Span) -> Span? {
            let len = prefix.end - prefix.start
            if len == 3 && bytes[prefix.start] == 0x78 && bytes[prefix.start + 1] == 0x6D && bytes[prefix.start + 2] == 0x6C {
                return Span(start: -1, end: -1)
            }
            for scope in declaredPrefixes.reversed() {
                for binding in scope where spansEqual(bytes, binding.prefix, prefix) {
                    return binding.uri
                }
            }
            return nil
        }

        func validateNamespacePrefix(of name: Span, isAttribute: Bool) -> (valid: Bool, uri: Span?, local: Span) {
            var colonPos = -1
            var k = name.start
            while k < name.end {
                if bytes[k] == 0x3A {
                    if colonPos >= 0 { return (false, nil, name) }
                    colonPos = k
                }
                k += 1
            }
            if colonPos < 0 { return (true, nil, name) }
            if colonPos == name.start || colonPos == name.end - 1 { return (false, nil, name) }
            let prefix = Span(start: name.start, end: colonPos)
            let local = Span(start: colonPos + 1, end: name.end)
            guard let uri = resolvedNamespaceURI(for: prefix) else {
                return (false, nil, local)
            }
            return (true, uri, local)
        }

        func appendChild(_ childIdx: Int, to parentIdx: Int, isStructured: Bool, isSignificantText: Bool) {
            if nodes[parentIdx].firstChild < 0 {
                nodes[parentIdx].firstChild = childIdx
            } else {
                nodes[nodes[parentIdx].lastChild].nextSibling = childIdx
            }
            nodes[parentIdx].lastChild = childIdx
            if isStructured { nodes[parentIdx].hasStructuredChild = true }
            if isSignificantText { nodes[parentIdx].hasSignificantText = true }
        }

        while index < count {
            try StructuredTextExecution.checkpoint(step)
            step &+= 1
            guard let parentIdx = stack.last else { return false }
            let b = bytes[index]

            if b != 0x3C {
                let start = index
                var isWhitespaceOnly = true
                var sawNonEntityChar = false
                var sawAmpersand = false
                while index < count, bytes[index] != 0x3C {
                    let c = bytes[index]
                    if c == 0x5D && index + 2 < count && bytes[index + 1] == 0x5D && bytes[index + 2] == 0x3E {
                        return false
                    }
                    if c == 0x26 {
                        isWhitespaceOnly = false
                        sawAmpersand = true
                        guard let afterEntity = isValidEntityRef(bytes, ampPos: index, limit: count) else {
                            return false
                        }
                        index = afterEntity
                        continue
                    }
                    if c != 0x20 && c != 0x09 && c != 0x0A {
                        isWhitespaceOnly = false
                        sawNonEntityChar = true
                    }
                    index += 1
                }
                if parentIdx == 0 {
                    guard isWhitespaceOnly else { return false }
                    continue
                }
                if sawAmpersand && !sawNonEntityChar && mayContainOnlyWhitespaceAndCharRefs(bytes, start: start, end: index) {
                    return false
                }
                let nodeIdx = nodes.count
                nodes.append(Node(payload: .text(span: Span(start: start, end: index), isWhitespaceOnly: isWhitespaceOnly)))
                appendChild(nodeIdx, to: parentIdx, isStructured: false, isSignificantText: !isWhitespaceOnly)
                continue
            }

            guard index + 1 < count else { return false }
            let next = bytes[index + 1]

            if next == 0x2F {
                guard stack.count > 1 else { return false }
                let closeNameStart = index + 2
                var cursor = closeNameStart
                while cursor < count && isXMLNameChar(bytes[cursor]) { cursor += 1 }
                guard cursor > closeNameStart else { return false }
                let closeSpan = Span(start: closeNameStart, end: cursor)
                while cursor < count && (bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A) {
                    cursor += 1
                }
                guard cursor < count, bytes[cursor] == 0x3E else { return false }
                let openIdx = stack.removeLast()
                declaredPrefixes.removeLast()
                guard case let .element(openName, _, _, _) = nodes[openIdx].payload,
                      spansEqual(bytes, openName, closeSpan) else {
                    return false
                }
                index = cursor + 1
                continue
            }

            if next == 0x3F {
                let start = index
                guard let endPos = findTwoBytes(0x3F, 0x3E, in: bytes, from: index + 2) else { return false }
                let targetStart = start + 2
                guard targetStart < endPos, isXMLNameStart(bytes[targetStart]) else { return false }
                var tEnd = targetStart + 1
                while tEnd < endPos && isXMLNameChar(bytes[tEnd]) {
                    if bytes[tEnd] == 0x3A { return false }
                    tEnd += 1
                }
                if bytes[targetStart] == 0x3A { return false }
                let tLen = tEnd - targetStart
                let isXMLTarget = tLen == 3
                    && (bytes[targetStart] | 0x20) == 0x78
                    && (bytes[targetStart + 1] | 0x20) == 0x6D
                    && (bytes[targetStart + 2] | 0x20) == 0x6C
                if isXMLTarget {
                    guard start == 0,
                          bytes[targetStart] == 0x78 && bytes[targetStart + 1] == 0x6D && bytes[targetStart + 2] == 0x6C,
                          isValidXMLDecl(bytes, start: start, end: endPos) else {
                        return false
                    }
                } else {
                    if tEnd < endPos {
                        let sep = bytes[tEnd]
                        guard sep == 0x20 || sep == 0x09 || sep == 0x0A else { return false }
                    }
                }
                index = endPos + 2
                let nodeIdx = nodes.count
                nodes.append(Node(payload: .pi(span: Span(start: start, end: index))))
                appendChild(nodeIdx, to: parentIdx, isStructured: true, isSignificantText: false)
                continue
            }

            if next == 0x21 {
                let start = index
                if index + 3 < count, bytes[index + 2] == 0x2D, bytes[index + 3] == 0x2D {
                    let bodyStart = index + 4
                    guard let endPos = findThreeBytes(0x2D, 0x2D, 0x3E, in: bytes, from: bodyStart) else { return false }
                    if endPos > bodyStart && bytes[endPos - 1] == 0x2D { return false }
                    var c = bodyStart
                    while c + 1 < endPos {
                        if bytes[c] == 0x2D && bytes[c + 1] == 0x2D { return false }
                        c += 1
                    }
                    index = endPos + 3
                    let nodeIdx = nodes.count
                    nodes.append(Node(payload: .comment(span: Span(start: start, end: index))))
                    appendChild(nodeIdx, to: parentIdx, isStructured: true, isSignificantText: false)
                    continue
                }
                if index + 8 < count,
                   bytes[index + 2] == 0x5B, bytes[index + 3] == 0x43, bytes[index + 4] == 0x44,
                   bytes[index + 5] == 0x41, bytes[index + 6] == 0x54, bytes[index + 7] == 0x41,
                   bytes[index + 8] == 0x5B {
                    guard parentIdx != 0 else { return false }
                    let contentStart = index + 9
                    guard let endPos = findThreeBytes(0x5D, 0x5D, 0x3E, in: bytes, from: contentStart) else { return false }
                    var cdataWhitespaceOnly = true
                    var p = contentStart
                    while p < endPos {
                        let c = bytes[p]
                        if c != 0x20 && c != 0x09 && c != 0x0A {
                            cdataWhitespaceOnly = false
                            break
                        }
                        p += 1
                    }
                    index = endPos + 3
                    let nodeIdx = nodes.count
                    nodes.append(Node(payload: .cdata(span: Span(start: start, end: index), isWhitespaceOnly: cdataWhitespaceOnly)))
                    appendChild(nodeIdx, to: parentIdx, isStructured: false, isSignificantText: !cdataWhitespaceOnly)
                    continue
                }
                return false
            }

            let nameStart = index + 1
            guard nameStart < count, isXMLNameStart(bytes[nameStart]) else { return false }
            var cursor = nameStart + 1
            while cursor < count && isXMLNameChar(bytes[cursor]) {
                cursor += 1
            }
            let nameSpan = Span(start: nameStart, end: cursor)
            if parentIdx == 0 {
                rootElementCount += 1
                guard rootElementCount == 1 else { return false }
            }
            let newDepth = stack.count
            guard newDepth <= XMLFormatting.maximumNestingDepth else { return false }

            let attrStart = attrs.count
            var isSelfClosing = false
            var elementPrefixes: [(prefix: Span, uri: Span)] = []

            while cursor < count {
                let wsStart = cursor
                while cursor < count && (bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A) {
                    cursor += 1
                }
                guard cursor < count else { return false }
                if bytes[cursor] == 0x3E {
                    cursor += 1
                    break
                }
                if bytes[cursor] == 0x2F {
                    guard cursor + 1 < count, bytes[cursor + 1] == 0x3E else { return false }
                    isSelfClosing = true
                    cursor += 2
                    break
                }
                guard cursor > wsStart else { return false }

                let aNameStart = cursor
                guard isXMLNameStart(bytes[aNameStart]) else { return false }
                cursor += 1
                while cursor < count && isXMLNameChar(bytes[cursor]) {
                    cursor += 1
                }
                let aNameEnd = cursor
                let aNameSpan = Span(start: aNameStart, end: aNameEnd)

                var dupIdx = attrStart
                while dupIdx < attrs.count {
                    if spansEqual(bytes, attrs[dupIdx].name, aNameSpan) { return false }
                    dupIdx += 1
                }

                while cursor < count && (bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A) {
                    cursor += 1
                }
                guard cursor < count, bytes[cursor] == 0x3D else { return false }
                cursor += 1
                while cursor < count && (bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A) {
                    cursor += 1
                }
                guard cursor < count else { return false }
                let quote = bytes[cursor]
                guard quote == 0x22 || quote == 0x27 else { return false }
                cursor += 1
                let valStart = cursor
                var valScan = cursor
                while valScan < count && bytes[valScan] != quote {
                    let vc = bytes[valScan]
                    if vc == 0x3C { return false }
                    if vc == 0x26 {
                        if quote == 0x27, valScan + 5 < count,
                           bytes[valScan + 1] == 0x61, bytes[valScan + 2] == 0x70,
                           bytes[valScan + 3] == 0x6F, bytes[valScan + 4] == 0x73,
                           bytes[valScan + 5] == 0x3B {
                            return false
                        }
                        guard let afterRef = isValidEntityRef(bytes, ampPos: valScan, limit: count) else {
                            return false
                        }
                        valScan = afterRef
                        continue
                    }
                    valScan += 1
                }
                guard valScan < count else { return false }
                let valEnd = valScan
                cursor = valEnd + 1

                let aNameLen = aNameEnd - aNameStart
                let isXMLNS = (aNameLen == 5 || (aNameLen > 5 && bytes[aNameStart + 5] == 0x3A))
                    && bytes[aNameStart] == 0x78
                    && bytes[aNameStart + 1] == 0x6D
                    && bytes[aNameStart + 2] == 0x6C
                    && bytes[aNameStart + 3] == 0x6E
                    && bytes[aNameStart + 4] == 0x73
                if isXMLNS {
                    if quote == 0x27 { return false }
                    if aNameLen > 5 {
                        guard aNameLen > 6 else { return false }
                        let pStart = aNameStart + 6
                        let pSpan = Span(start: pStart, end: aNameEnd)
                        guard valEnd > valStart else { return false }
                        var pScan = pStart
                        while pScan < aNameEnd {
                            if bytes[pScan] == 0x3A { return false }
                            pScan += 1
                        }
                        let pLen = aNameEnd - pStart
                        if pLen == 5 && bytes[pStart] == 0x78 && bytes[pStart + 1] == 0x6D
                            && bytes[pStart + 2] == 0x6C && bytes[pStart + 3] == 0x6E && bytes[pStart + 4] == 0x73 {
                            return false
                        }
                        if pLen == 3 && bytes[pStart] == 0x78 && bytes[pStart + 1] == 0x6D && bytes[pStart + 2] == 0x6C {
                            return false
                        }
                        elementPrefixes.append((prefix: pSpan, uri: Span(start: valStart, end: valEnd)))
                    }
                }

                attrs.append(RawAttribute(
                    name: aNameSpan,
                    quote: quote,
                    value: Span(start: valStart, end: valEnd),
                    isXMLNS: isXMLNS
                ))
            }

            declaredPrefixes.append(elementPrefixes)
            guard validateNamespacePrefix(of: nameSpan, isAttribute: false).valid else { return false }
            var expandedAttrs: [(uri: Span, local: Span)] = []
            var checkAttr = attrStart
            while checkAttr < attrs.count {
                if !attrs[checkAttr].isXMLNS {
                    let check = validateNamespacePrefix(of: attrs[checkAttr].name, isAttribute: true)
                    guard check.valid else { return false }
                    if let uri = check.uri {
                        for prev in expandedAttrs {
                            let sameURI = (prev.uri.start == -1 && uri.start == -1)
                                || (prev.uri.start >= 0 && uri.start >= 0 && spansEqual(bytes, prev.uri, uri))
                            if sameURI && spansEqual(bytes, prev.local, check.local) {
                                return false
                            }
                        }
                        expandedAttrs.append((uri: uri, local: check.local))
                    }
                }
                checkAttr += 1
            }

            let attrCount = attrs.count - attrStart
            let nodeIdx = nodes.count
            nodes.append(Node(payload: .element(
                name: nameSpan,
                attrStart: attrStart,
                attrCount: attrCount,
                isSelfClosing: isSelfClosing
            )))
            appendChild(nodeIdx, to: parentIdx, isStructured: true, isSignificantText: false)
            if isSelfClosing {
                declaredPrefixes.removeLast()
            } else {
                stack.append(nodeIdx)
            }
            index = cursor
        }

        return stack.count == 1 && rootElementCount == 1
    }

    private static func renderElement(
        nodeIndex: Int,
        level: Int,
        indentWidth: Int,
        minify: Bool,
        compactSubtree: Bool,
        bytes: [UInt8],
        nodes: [Node],
        attrs: [RawAttribute],
        out: inout ByteOutput
    ) throws {
        let node = nodes[nodeIndex]
        guard case let .element(name, attrStart, attrCount, isSelfClosing) = node.payload else { return }

        if !compactSubtree && !minify && level > 0 && indentWidth > 0 {
            try out.appendSpaces(level * indentWidth)
        }

        try writeOpeningTag(
            name: name,
            attrStart: attrStart,
            attrCount: attrCount,
            selfClosing: isSelfClosing && node.firstChild < 0,
            bytes: bytes,
            attrs: attrs,
            out: &out
        )

        if node.firstChild < 0 {
            if !isSelfClosing {
                try out.appendASCII("</")
                try out.appendSlice(bytes, name)
                try out.appendByte(0x3E)
            }
            return
        }

        let keepCompact = compactSubtree || !node.hasStructuredChild || (node.hasStructuredChild && node.hasSignificantText)
        if keepCompact {
            var childIdx = node.firstChild
            while childIdx >= 0 {
                let child = nodes[childIdx]
                switch child.payload {
                case .element:
                    try renderElement(
                        nodeIndex: childIdx,
                        level: level + 1,
                        indentWidth: indentWidth,
                        minify: minify,
                        compactSubtree: true,
                        bytes: bytes,
                        nodes: nodes,
                        attrs: attrs,
                        out: &out
                    )
                case .text(let span, _):
                    try writeTextSlice(bytes, span, out: &out)
                case .cdata(let span, _), .comment(let span), .pi(let span):
                    try out.appendSlice(bytes, span)
                }
                childIdx = child.nextSibling
            }
            try out.appendASCII("</")
            try out.appendSlice(bytes, name)
            try out.appendByte(0x3E)
            return
        }

        if !minify { try out.appendByte(0x0A) }

        var childIdx = node.firstChild
        var wroteChild = false
        let childIndent = (level + 1) * indentWidth
        while childIdx >= 0 {
            let child = nodes[childIdx]
            switch child.payload {
            case .text(_, let isWhitespaceOnly) where isWhitespaceOnly,
                 .cdata(_, let isWhitespaceOnly) where isWhitespaceOnly:
                break
            case .element:
                if !minify && wroteChild { try out.appendByte(0x0A) }
                try renderElement(
                    nodeIndex: childIdx,
                    level: level + 1,
                    indentWidth: indentWidth,
                    minify: minify,
                    compactSubtree: false,
                    bytes: bytes,
                    nodes: nodes,
                    attrs: attrs,
                    out: &out
                )
                wroteChild = true
            case .text(let span, _):
                if !minify && wroteChild { try out.appendByte(0x0A) }
                if !minify && childIndent > 0 { try out.appendSpaces(childIndent) }
                try writeTextSlice(bytes, span, out: &out)
                wroteChild = true
            case .cdata(let span, _), .comment(let span), .pi(let span):
                if !minify && wroteChild { try out.appendByte(0x0A) }
                if !minify && childIndent > 0 { try out.appendSpaces(childIndent) }
                try out.appendSlice(bytes, span)
                wroteChild = true
            }
            childIdx = child.nextSibling
        }

        if !minify {
            try out.appendByte(0x0A)
            if level > 0 && indentWidth > 0 { try out.appendSpaces(level * indentWidth) }
        }
        try out.appendASCII("</")
        try out.appendSlice(bytes, name)
        try out.appendByte(0x3E)
    }

    private static func writeOpeningTag(
        name: Span,
        attrStart: Int,
        attrCount: Int,
        selfClosing: Bool,
        bytes: [UInt8],
        attrs: [RawAttribute],
        out: inout ByteOutput
    ) throws {
        try out.appendByte(0x3C)
        try out.appendSlice(bytes, name)

        if attrCount > 0 {
            let attrEnd = attrStart + attrCount
            var hasXMLNS = false
            var i = attrStart
            while i < attrEnd {
                if attrs[i].isXMLNS {
                    hasXMLNS = true
                    break
                }
                i += 1
            }

            if hasXMLNS {
                i = attrStart
                while i < attrEnd {
                    if attrs[i].isXMLNS { try writeAttribute(attrs[i], bytes: bytes, out: &out) }
                    i += 1
                }
                i = attrStart
                while i < attrEnd {
                    if !attrs[i].isXMLNS { try writeAttribute(attrs[i], bytes: bytes, out: &out) }
                    i += 1
                }
            } else {
                i = attrStart
                while i < attrEnd {
                    try writeAttribute(attrs[i], bytes: bytes, out: &out)
                    i += 1
                }
            }
        }

        if selfClosing {
            try out.appendASCII("/>")
        } else {
            try out.appendByte(0x3E)
        }
    }

    private static func writeAttribute(
        _ attr: RawAttribute,
        bytes: [UInt8],
        out: inout ByteOutput
    ) throws {
        try out.appendByte(0x20)
        try out.appendSlice(bytes, attr.name)
        try out.appendByte(0x3D)
        try out.appendByte(attr.quote)

        let start = attr.value.start
        let end = attr.value.end
        var segStart = start
        var i = start
        while i < end {
            let b = bytes[i]
            if b == 0x3E {
                if i > segStart { try out.appendSlice(bytes, Span(start: segStart, end: i)) }
                try out.appendASCII("&gt;")
                segStart = i + 1
            } else if b == 0x09 || b == 0x0A {
                if i > segStart { try out.appendSlice(bytes, Span(start: segStart, end: i)) }
                try out.appendByte(0x20)
                segStart = i + 1
            }
            i += 1
        }
        if end > segStart {
            try out.appendSlice(bytes, Span(start: segStart, end: end))
        }
        try out.appendByte(attr.quote)
    }

    private static func writeTextSlice(
        _ bytes: [UInt8],
        _ span: Span,
        out: inout ByteOutput
    ) throws {
        var segStart = span.start
        var i = span.start
        let end = span.end
        while i < end {
            if bytes[i] == 0x3E {
                if i > segStart { try out.appendSlice(bytes, Span(start: segStart, end: i)) }
                try out.appendASCII("&gt;")
                segStart = i + 1
            }
            i += 1
        }
        if end > segStart {
            try out.appendSlice(bytes, Span(start: segStart, end: end))
        }
    }

    private static func mayContainOnlyWhitespaceAndCharRefs(_ bytes: [UInt8], start: Int, end: Int) -> Bool {
        var i = start
        while i < end {
            let b = bytes[i]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                i += 1
                continue
            }
            if b == 0x26 {
                var j = i + 1
                while j < end && bytes[j] != 0x3B { j += 1 }
                guard j < end else { return false }
                i = j + 1
                continue
            }
            return false
        }
        return true
    }

    @inline(__always)
    private static func findTwoBytes(_ b0: UInt8, _ b1: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        let limit = bytes.count - 1
        while i < limit {
            if bytes[i] == b0 && bytes[i + 1] == b1 { return i }
            i += 1
        }
        return nil
    }

    @inline(__always)
    private static func findThreeBytes(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        let limit = bytes.count - 2
        while i < limit {
            if bytes[i] == b0 && bytes[i + 1] == b1 && bytes[i + 2] == b2 { return i }
            i += 1
        }
        return nil
    }
}
