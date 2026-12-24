import Foundation

struct FastHTMLAttribute {
    let name: String
    var value: String
}

enum FastHTMLNodeKind {
    case document
    case element(tag: String, attrStart: Int, attrCount: Int)
    case text(String)
    case data(String)
}

struct FastHTMLNode {
    var kind: FastHTMLNodeKind
    var parent: Int32 = -1
    var firstChild: Int32 = -1
    var lastChild: Int32 = -1
    var prevSibling: Int32 = -1
    var nextSibling: Int32 = -1
}

final class FastHTMLDocument {
    var nodes: [FastHTMLNode] = []
    var attributes: [FastHTMLAttribute] = []
    var extraAttributes: [Int: [FastHTMLAttribute]] = [:]
    var bodyIndex: Int32 = 0
    var baseURI: String = ""

    private init() {}

    static func parse(
        _ html: String,
        baseURI: String,
        isFragment: Bool = false,
        cancellation: CancellationChecker = .disabled
    ) throws -> FastHTMLDocument {
        let doc = FastHTMLDocument()
        doc.baseURI = baseURI
        var mutable = html
        try mutable.withUTF8 { bytes in
            var parser = FastHTMLParser(
                bytes: bytes,
                doc: doc,
                isFragment: isFragment,
                cancellation: cancellation
            )
            try parser.parse()
        }
        if !isFragment {
            doc.normalizeDocumentBody()
        }
        return doc
    }

    private func normalizeDocumentBody() {
        var htmlNode: Int32 = -1
        var child = nodes[0].firstChild
        while child >= 0 {
            if tagName(of: child) == "html" {
                htmlNode = child
                break
            }
            child = nodes[Int(child)].nextSibling
        }

        if bodyIndex != 0 {
            adoptOutsideBodySiblings(in: 0, htmlNode: htmlNode)
            if htmlNode >= 0 {
                adoptOutsideBodySiblings(in: htmlNode, htmlNode: htmlNode)
            }
            return
        }

        if htmlNode >= 0 {
            let syntheticBody = Int32(nodes.count)
            nodes.append(FastHTMLNode(kind: .element(tag: "body", attrStart: 0, attrCount: 0)))
            appendChild(syntheticBody, to: htmlNode)
            bodyIndex = syntheticBody
            adoptOutsideBodySiblings(in: 0, htmlNode: htmlNode)
            adoptOutsideBodySiblings(in: htmlNode, htmlNode: htmlNode)
        }
    }

    private func isAncestor(_ candidate: Int32, of node: Int32) -> Bool {
        var cur = nodes[Int(node)].parent
        while cur >= 0 {
            if cur == candidate { return true }
            cur = nodes[Int(cur)].parent
        }
        return false
    }

    private func adoptOutsideBodySiblings(in container: Int32, htmlNode: Int32) {
        var beforeBody: [Int32] = []
        var afterBody: [Int32] = []
        var passedBody = false
        var c = nodes[Int(container)].firstChild
        while c >= 0 {
            let next = nodes[Int(c)].nextSibling
            if c == bodyIndex || c == htmlNode || isAncestor(c, of: bodyIndex) {
                passedBody = true
                c = next
                continue
            }
            if let t = tagName(of: c), t == "head" {
                c = next
                continue
            }
            if passedBody {
                afterBody.append(c)
            } else {
                beforeBody.append(c)
            }
            c = next
        }
        for node in beforeBody.reversed() {
            removeNode(node)
            prependChild(node, to: bodyIndex)
        }
        for node in afterBody {
            removeNode(node)
            appendChild(node, to: bodyIndex)
        }
    }

    @inline(__always)
    func tagName(of nodeIndex: Int32) -> String? {
        guard case .element(let tag, _, _) = nodes[Int(nodeIndex)].kind else { return nil }
        return tag
    }

    func hasAttribute(_ name: String, on nodeIndex: Int32) -> Bool {
        let idx = Int(nodeIndex)
        if let extra = extraAttributes[idx], extra.contains(where: { $0.name == name }) {
            return true
        }
        guard case .element(_, let start, let count) = nodes[idx].kind else { return false }
        let end = start + count
        var i = start
        while i < end {
            if attributes[i].name == name { return true }
            i += 1
        }
        return false
    }

    func attribute(_ name: String, on nodeIndex: Int32) -> String? {
        let idx = Int(nodeIndex)
        if let extra = extraAttributes[idx] {
            for attr in extra where attr.name == name {
                return attr.value
            }
        }
        guard case .element(_, let start, let count) = nodes[idx].kind else { return nil }
        let end = start + count
        var i = start
        while i < end {
            if attributes[i].name == name { return attributes[i].value }
            i += 1
        }
        return nil
    }

    func setAttribute(_ name: String, value: String, on nodeIndex: Int32) {
        let idx = Int(nodeIndex)
        if var extra = extraAttributes[idx], let pos = extra.firstIndex(where: { $0.name == name }) {
            extra[pos].value = value
            extraAttributes[idx] = extra
            return
        }
        if case .element(_, let start, let count) = nodes[idx].kind {
            let end = start + count
            var i = start
            while i < end {
                if attributes[i].name == name {
                    attributes[i].value = value
                    return
                }
                i += 1
            }
        }
        extraAttributes[idx, default: []].append(FastHTMLAttribute(name: name, value: value))
    }

    func appendChild(_ childIdx: Int32, to parentIdx: Int32) {
        let c = Int(childIdx)
        let p = Int(parentIdx)
        let last = nodes[p].lastChild
        nodes[c].parent = parentIdx
        nodes[c].prevSibling = last
        nodes[c].nextSibling = -1
        if last >= 0 {
            nodes[Int(last)].nextSibling = childIdx
        } else {
            nodes[p].firstChild = childIdx
        }
        nodes[p].lastChild = childIdx
    }

    func prependChild(_ childIdx: Int32, to parentIdx: Int32) {
        let c = Int(childIdx)
        let p = Int(parentIdx)
        let first = nodes[p].firstChild
        nodes[c].parent = parentIdx
        nodes[c].prevSibling = -1
        nodes[c].nextSibling = first
        if first >= 0 {
            nodes[Int(first)].prevSibling = childIdx
        } else {
            nodes[p].lastChild = childIdx
        }
        nodes[p].firstChild = childIdx
    }

    func removeNode(_ nodeIdx: Int32) {
        let i = Int(nodeIdx)
        let parentIdx = nodes[i].parent
        guard parentIdx >= 0 else { return }
        let p = Int(parentIdx)
        let prev = nodes[i].prevSibling
        let next = nodes[i].nextSibling
        if prev >= 0 {
            nodes[Int(prev)].nextSibling = next
        } else {
            nodes[p].firstChild = next
        }
        if next >= 0 {
            nodes[Int(next)].prevSibling = prev
        } else {
            nodes[p].lastChild = prev
        }
        nodes[i].parent = -1
        nodes[i].prevSibling = -1
        nodes[i].nextSibling = -1
    }

    func unwrapNode(_ nodeIdx: Int32) {
        let i = Int(nodeIdx)
        let parentIdx = nodes[i].parent
        guard parentIdx >= 0 else { return }
        let p = Int(parentIdx)
        let firstChild = nodes[i].firstChild
        let lastChild = nodes[i].lastChild
        let prev = nodes[i].prevSibling
        let next = nodes[i].nextSibling

        if firstChild < 0 {
            removeNode(nodeIdx)
            return
        }

        var cursor = firstChild
        while cursor >= 0 {
            nodes[Int(cursor)].parent = parentIdx
            cursor = nodes[Int(cursor)].nextSibling
        }

        nodes[Int(firstChild)].prevSibling = prev
        nodes[Int(lastChild)].nextSibling = next

        if prev >= 0 {
            nodes[Int(prev)].nextSibling = firstChild
        } else {
            nodes[p].firstChild = firstChild
        }
        if next >= 0 {
            nodes[Int(next)].prevSibling = lastChild
        } else {
            nodes[p].lastChild = lastChild
        }

        nodes[i].parent = -1
        nodes[i].firstChild = -1
        nodes[i].lastChild = -1
        nodes[i].prevSibling = -1
        nodes[i].nextSibling = -1
    }

    @discardableResult
    func prependElement(tag: String, text: String, to parentIdx: Int32) -> Int32 {
        let elemIdx = Int32(nodes.count)
        nodes.append(FastHTMLNode(kind: .element(tag: tag, attrStart: 0, attrCount: 0)))
        if !text.isEmpty {
            let textIdx = Int32(nodes.count)
            nodes.append(FastHTMLNode(kind: .text(text)))
            appendChild(textIdx, to: elemIdx)
        }
        prependChild(elemIdx, to: parentIdx)
        return elemIdx
    }

    func textContent(of nodeIdx: Int32) -> String {
        var out = ""
        appendTextContent(of: nodeIdx, into: &out)
        return out
    }

    private func appendTextContent(of nodeIdx: Int32, into out: inout String) {
        switch nodes[Int(nodeIdx)].kind {
        case .text(let s):
            out.append(s)
        case .data:
            break
        case .document, .element:
            var child = nodes[Int(nodeIdx)].firstChild
            while child >= 0 {
                appendTextContent(of: child, into: &out)
                child = nodes[Int(child)].nextSibling
            }
        }
    }

    func innerHTML(of nodeIdx: Int32) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(4096)
        var child = nodes[Int(nodeIdx)].firstChild
        while child >= 0 {
            serializeNode(child, into: &out)
            child = nodes[Int(child)].nextSibling
        }
        return String(decoding: out, as: UTF8.self)
    }

    func outerHTML(of nodeIdx: Int32) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(4096)
        serializeNode(nodeIdx, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    private func serializeNode(_ nodeIdx: Int32, into out: inout [UInt8]) {
        let idx = Int(nodeIdx)
        switch nodes[idx].kind {
        case .document:
            var child = nodes[idx].firstChild
            while child >= 0 {
                serializeNode(child, into: &out)
                child = nodes[Int(child)].nextSibling
            }
        case .text(let s):
            appendEscapedText(s, into: &out)
        case .data(let s):
            out.append(contentsOf: s.utf8)
        case .element(let tag, let attrStart, let attrCount):
            out.append(0x3C)
            out.append(contentsOf: tag.utf8)
            let attrEnd = attrStart + attrCount
            var ai = attrStart
            while ai < attrEnd {
                appendSerializedAttribute(attributes[ai], into: &out)
                ai += 1
            }
            if let extra = extraAttributes[idx] {
                for attr in extra {
                    appendSerializedAttribute(attr, into: &out)
                }
            }
            out.append(0x3E)
            if FastHTMLParser.voidElements.contains(tag) {
                return
            }
            var child = nodes[idx].firstChild
            while child >= 0 {
                serializeNode(child, into: &out)
                child = nodes[Int(child)].nextSibling
            }
            out.append(0x3C)
            out.append(0x2F)
            out.append(contentsOf: tag.utf8)
            out.append(0x3E)
        }
    }

    private func appendSerializedAttribute(_ attr: FastHTMLAttribute, into out: inout [UInt8]) {
        out.append(0x20)
        out.append(contentsOf: attr.name.utf8)
        out.append(0x3D)
        out.append(0x22)
        for b in attr.value.utf8 {
            switch b {
            case 0x26: out.append(contentsOf: "&amp;".utf8)
            case 0x22: out.append(contentsOf: "&quot;".utf8)
            default: out.append(b)
            }
        }
        out.append(0x22)
    }

    private func appendEscapedText(_ text: String, into out: inout [UInt8]) {
        for b in text.utf8 {
            switch b {
            case 0x26: out.append(contentsOf: "&amp;".utf8)
            case 0x3C: out.append(contentsOf: "&lt;".utf8)
            case 0x3E: out.append(contentsOf: "&gt;".utf8)
            default: out.append(b)
            }
        }
    }
}

private struct FastHTMLParser {
    let bytes: UnsafeBufferPointer<UInt8>
    let doc: FastHTMLDocument
    let isFragment: Bool
    let cancellation: CancellationChecker
    var pos: Int = 0
    var tokenCount: Int = 0
    var openStack: [(nodeIdx: Int32, tag: String)] = []
    var sawBaseHref: Bool = false
    var templateDepth: Int = 0
    var foreignDepth: Int = 0

    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    static let headAllowedElements: Set<String> = [
        "base", "basefont", "bgsound", "link", "meta", "noframes",
        "noscript", "script", "style", "template", "title"
    ]

    static let rawTextElements: Set<String> = [
        "script", "style", "xmp", "iframe", "noembed", "noframes"
    ]

    static let rcdataElements: Set<String> = [
        "title", "textarea"
    ]

    static let pClosingElements: Set<String> = [
        "address", "article", "aside", "blockquote", "details", "div", "dl",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hgroup", "hr", "main", "menu", "nav", "ol",
        "p", "pre", "search", "section", "table", "ul"
    ]

    static let headingElements: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    static let scopeBoundaries: Set<String> = [
        "html", "body", "table", "template", "caption", "td", "th", "marquee", "object"
    ]

    init(
        bytes: UnsafeBufferPointer<UInt8>,
        doc: FastHTMLDocument,
        isFragment: Bool,
        cancellation: CancellationChecker
    ) {
        self.bytes = bytes
        self.doc = doc
        self.isFragment = isFragment
        self.cancellation = cancellation
    }

    private mutating func popOpenStack(downTo index: Int) {
        var i = openStack.count - 1
        while i >= index {
            let tag = openStack[i].tag
            if tag == "template" { templateDepth = max(0, templateDepth - 1) }
            if tag == "svg" || tag == "math" { foreignDepth = max(0, foreignDepth - 1) }
            i -= 1
        }
        openStack.removeSubrange(index..<openStack.count)
    }

    mutating func parse() throws {
        doc.nodes.reserveCapacity(max(32, bytes.count / 18))
        doc.attributes.reserveCapacity(max(16, bytes.count / 32))
        doc.nodes.append(FastHTMLNode(kind: .document))
        openStack.reserveCapacity(64)
        openStack.append((0, "#document"))

        let count = bytes.count
        var textStart = 0

        while pos < count {
            if (tokenCount & 255) == 0 {
                try cancellation.check()
            }
            tokenCount &+= 1

            guard bytes[pos] == 0x3C else {
                pos += 1
                continue
            }

            if pos + 1 >= count {
                pos += 1
                break
            }

            let next = bytes[pos + 1]

            if next == 0x21 {
                if pos > textStart {
                    emitText(from: textStart, to: pos)
                }
                consumeMarkupDeclaration()
                textStart = pos
                continue
            }

            if next == 0x3F {
                if pos > textStart {
                    emitText(from: textStart, to: pos)
                }
                consumeProcessingInstruction()
                textStart = pos
                continue
            }

            if next == 0x2F {
                if pos + 2 < count && isASCIIAlpha(bytes[pos + 2]) {
                    if pos > textStart {
                        emitText(from: textStart, to: pos)
                    }
                    consumeEndTag()
                    textStart = pos
                    continue
                }
                if pos > textStart {
                    emitText(from: textStart, to: pos)
                }
                consumeBogusComment()
                textStart = pos
                continue
            }

            if isASCIIAlpha(next) {
                if pos > textStart {
                    emitText(from: textStart, to: pos)
                }
                try consumeStartTag()
                textStart = pos
                continue
            }

            pos += 1
        }

        if count > textStart {
            emitText(from: textStart, to: count)
        }
    }

    @inline(__always)
    private func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    private func isHTMLWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D
    }

    @inline(__always)
    private func isTagNameChar(_ b: UInt8) -> Bool {
        !isHTMLWhitespace(b) && b != 0x2F && b != 0x3E && b != 0x00
    }

    @inline(__always)
    private func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    private func lowercaseString(from start: Int, to end: Int) -> String {
        let len = end - start
        guard len > 0 else { return "" }
        if len <= 10 {
            let b0 = asciiLower(bytes[start])
            switch len {
            case 1:
                switch b0 {
                case 0x70: return "p"
                case 0x61: return "a"
                case 0x62: return "b"
                case 0x69: return "i"
                case 0x73: return "s"
                default: break
                }
            case 2:
                let b1 = asciiLower(bytes[start + 1])
                if b0 == 0x6C && b1 == 0x69 { return "li" }
                if b0 == 0x74 && b1 == 0x64 { return "td" }
                if b0 == 0x74 && b1 == 0x72 { return "tr" }
                if b0 == 0x74 && b1 == 0x68 { return "th" }
                if b0 == 0x75 && b1 == 0x6C { return "ul" }
                if b0 == 0x6F && b1 == 0x6C { return "ol" }
                if b0 == 0x68 && b1 >= 0x31 && b1 <= 0x36 {
                    switch b1 {
                    case 0x31: return "h1"
                    case 0x32: return "h2"
                    case 0x33: return "h3"
                    case 0x34: return "h4"
                    case 0x35: return "h5"
                    default: return "h6"
                    }
                }
                if b0 == 0x65 && b1 == 0x6D { return "em" }
                if b0 == 0x62 && b1 == 0x72 { return "br" }
                if b0 == 0x68 && b1 == 0x72 { return "hr" }
                if b0 == 0x69 && b1 == 0x64 { return "id" }
            case 3:
                let b1 = asciiLower(bytes[start + 1])
                let b2 = asciiLower(bytes[start + 2])
                if b0 == 0x64 && b1 == 0x69 && b2 == 0x76 { return "div" }
                if b0 == 0x69 && b1 == 0x6D && b2 == 0x67 { return "img" }
                if b0 == 0x73 && b1 == 0x72 && b2 == 0x63 { return "src" }
                if b0 == 0x61 && b1 == 0x6C && b2 == 0x74 { return "alt" }
                if b0 == 0x70 && b1 == 0x72 && b2 == 0x65 { return "pre" }
                if b0 == 0x6E && b1 == 0x61 && b2 == 0x76 { return "nav" }
            case 4:
                let b1 = asciiLower(bytes[start + 1])
                let b2 = asciiLower(bytes[start + 2])
                let b3 = asciiLower(bytes[start + 3])
                if b0 == 0x68 && b1 == 0x72 && b2 == 0x65 && b3 == 0x66 { return "href" }
                if b0 == 0x63 && b1 == 0x6F && b2 == 0x64 && b3 == 0x65 { return "code" }
                if b0 == 0x73 && b1 == 0x70 && b2 == 0x61 && b3 == 0x6E { return "span" }
                if b0 == 0x62 && b1 == 0x6F && b2 == 0x64 && b3 == 0x79 { return "body" }
                if b0 == 0x68 && b1 == 0x65 && b2 == 0x61 && b3 == 0x64 { return "head" }
                if b0 == 0x68 && b1 == 0x74 && b2 == 0x6D && b3 == 0x6C { return "html" }
            case 5:
                let b1 = asciiLower(bytes[start + 1])
                let b2 = asciiLower(bytes[start + 2])
                let b3 = asciiLower(bytes[start + 3])
                let b4 = asciiLower(bytes[start + 4])
                if b0 == 0x63 && b1 == 0x6C && b2 == 0x61 && b3 == 0x73 && b4 == 0x73 { return "class" }
                if b0 == 0x74 && b1 == 0x61 && b2 == 0x62 && b3 == 0x6C && b4 == 0x65 { return "table" }
                if b0 == 0x74 && b1 == 0x62 && b2 == 0x6F && b3 == 0x64 && b4 == 0x79 { return "tbody" }
                if b0 == 0x74 && b1 == 0x68 && b2 == 0x65 && b3 == 0x61 && b4 == 0x64 { return "thead" }
                if b0 == 0x73 && b1 == 0x74 && b2 == 0x79 && b3 == 0x6C && b4 == 0x65 { return "style" }
                if b0 == 0x74 && b1 == 0x69 && b2 == 0x74 && b3 == 0x6C && b4 == 0x65 { return "title" }
            case 6:
                if b0 == 0x73 && asciiLower(bytes[start + 1]) == 0x74 && asciiLower(bytes[start + 2]) == 0x72
                    && asciiLower(bytes[start + 3]) == 0x6F && asciiLower(bytes[start + 4]) == 0x6E && asciiLower(bytes[start + 5]) == 0x67 {
                    return "strong"
                }
                if b0 == 0x73 && asciiLower(bytes[start + 1]) == 0x63 && asciiLower(bytes[start + 2]) == 0x72
                    && asciiLower(bytes[start + 3]) == 0x69 && asciiLower(bytes[start + 4]) == 0x70 && asciiLower(bytes[start + 5]) == 0x74 {
                    return "script"
                }
            case 7:
                if b0 == 0x73 && asciiLower(bytes[start + 1]) == 0x65 && asciiLower(bytes[start + 2]) == 0x63
                    && asciiLower(bytes[start + 3]) == 0x74 && asciiLower(bytes[start + 4]) == 0x69
                    && asciiLower(bytes[start + 5]) == 0x6F && asciiLower(bytes[start + 6]) == 0x6E {
                    return "section"
                }
            default:
                break
            }
        }
        return String(unsafeUninitializedCapacity: len) { out in
            for i in 0..<len {
                out[i] = asciiLower(bytes[start + i])
            }
            return len
        }
    }

    private mutating func emitText(from start: Int, to end: Int) {
        guard end > start else { return }
        if templateDepth == 0, openStack.last?.tag == "head" {
            var allWS = true
            var k = start
            while k < end {
                if !isHTMLWhitespace(bytes[k]) { allWS = false; break }
                k += 1
            }
            if !allWS {
                popOpenStack(downTo: openStack.count - 1)
            }
        }
        let decoded = FastHTMLEntities.decode(bytes: bytes, start: start, end: end, isAttribute: false)
        guard !decoded.isEmpty else { return }
        let parentIdx = openStack.last?.nodeIdx ?? 0
        let lastChild = doc.nodes[Int(parentIdx)].lastChild
        if lastChild >= 0, case .text(let existing) = doc.nodes[Int(lastChild)].kind {
            doc.nodes[Int(lastChild)].kind = .text(existing + decoded)
            return
        }
        let idx = Int32(doc.nodes.count)
        doc.nodes.append(FastHTMLNode(kind: .text(decoded)))
        doc.appendChild(idx, to: parentIdx)
    }

    private mutating func consumeMarkupDeclaration() {
        let count = bytes.count
        if pos + 3 < count && bytes[pos + 2] == 0x2D && bytes[pos + 3] == 0x2D {
            pos += 4
            if pos < count && bytes[pos] == 0x3E {
                pos += 1
                return
            }
            if pos + 1 < count && bytes[pos] == 0x2D && bytes[pos + 1] == 0x3E {
                pos += 2
                return
            }
            while pos + 2 < count {
                if bytes[pos] == 0x2D && bytes[pos + 1] == 0x2D && bytes[pos + 2] == 0x3E {
                    pos += 3
                    return
                }
                pos += 1
            }
            pos = count
            return
        }
        if pos + 8 < count
            && bytes[pos + 2] == 0x5B
            && bytes[pos + 3] == 0x43 && bytes[pos + 4] == 0x44
            && bytes[pos + 5] == 0x41 && bytes[pos + 6] == 0x54
            && bytes[pos + 7] == 0x41 && bytes[pos + 8] == 0x5B {
            let contentStart = pos + 9
            pos = contentStart
            while pos + 2 < count {
                if bytes[pos] == 0x5D && bytes[pos + 1] == 0x5D && bytes[pos + 2] == 0x3E {
                    let s = String(decoding: bytes[contentStart..<pos], as: UTF8.self)
                    let idx = Int32(doc.nodes.count)
                    doc.nodes.append(FastHTMLNode(kind: .text(s)))
                    doc.appendChild(idx, to: openStack.last?.nodeIdx ?? 0)
                    pos += 3
                    return
                }
                pos += 1
            }
            pos = count
            return
        }
        pos += 2
        while pos < count && bytes[pos] != 0x3E {
            pos += 1
        }
        if pos < count { pos += 1 }
    }

    private mutating func consumeProcessingInstruction() {
        let count = bytes.count
        pos += 2
        while pos < count && bytes[pos] != 0x3E {
            pos += 1
        }
        if pos < count { pos += 1 }
    }

    private mutating func consumeBogusComment() {
        let count = bytes.count
        pos += 2
        while pos < count && bytes[pos] != 0x3E {
            pos += 1
        }
        if pos < count { pos += 1 }
    }

    private mutating func consumeEndTag() {
        let count = bytes.count
        pos += 2
        let nameStart = pos
        while pos < count && isTagNameChar(bytes[pos]) {
            pos += 1
        }
        let tag = lowercaseString(from: nameStart, to: pos)
        while pos < count && bytes[pos] != 0x3E {
            pos += 1
        }
        if pos < count { pos += 1 }
        guard !tag.isEmpty else { return }
        if isFragment && (tag == "html" || tag == "body" || tag == "head") {
            return
        }

        var matchIndex: Int?
        var i = openStack.count - 1
        while i >= 1 {
            let entryTag = openStack[i].tag
            if entryTag == tag {
                matchIndex = i
                break
            }
            if tag != "template" && entryTag == "template" {
                break
            }
            if tag != "table" && tag != "body" && tag != "html" && tag != "template" && entryTag == "table" {
                break
            }
            if tag != "html" && tag != "template" && entryTag == "body" {
                break
            }
            i -= 1
        }
        if let idx = matchIndex {
            popOpenStack(downTo: idx)
        }
    }

    private mutating func consumeStartTag() throws {
        let count = bytes.count
        pos += 1
        let nameStart = pos
        while pos < count && isTagNameChar(bytes[pos]) {
            pos += 1
        }
        let tag = lowercaseString(from: nameStart, to: pos)
        let attrStart = doc.attributes.count
        var selfClosing = false

        while pos < count {
            while pos < count && isHTMLWhitespace(bytes[pos]) { pos += 1 }
            guard pos < count else { break }
            let b = bytes[pos]
            if b == 0x3E {
                pos += 1
                break
            }
            if b == 0x2F {
                pos += 1
                if pos < count && bytes[pos] == 0x3E {
                    selfClosing = true
                    pos += 1
                    break
                }
                continue
            }

            let aNameStart = pos
            while pos < count {
                let c = bytes[pos]
                if isHTMLWhitespace(c) || c == 0x3D || c == 0x3E || c == 0x2F {
                    break
                }
                pos += 1
            }
            let aName = lowercaseString(from: aNameStart, to: pos)

            while pos < count && isHTMLWhitespace(bytes[pos]) { pos += 1 }
            var aValue = ""
            if pos < count && bytes[pos] == 0x3D {
                pos += 1
                while pos < count && isHTMLWhitespace(bytes[pos]) { pos += 1 }
                if pos < count {
                    let quote = bytes[pos]
                    if quote == 0x22 || quote == 0x27 {
                        pos += 1
                        let vStart = pos
                        while pos < count && bytes[pos] != quote {
                            pos += 1
                        }
                        aValue = FastHTMLEntities.decode(bytes: bytes, start: vStart, end: pos, isAttribute: true)
                        if pos < count { pos += 1 }
                    } else {
                        let vStart = pos
                        while pos < count && !isHTMLWhitespace(bytes[pos]) && bytes[pos] != 0x3E {
                            pos += 1
                        }
                        aValue = FastHTMLEntities.decode(bytes: bytes, start: vStart, end: pos, isAttribute: true)
                    }
                }
            }

            if !aName.isEmpty {
                var duplicate = false
                var check = attrStart
                while check < doc.attributes.count {
                    if doc.attributes[check].name == aName {
                        duplicate = true
                        break
                    }
                    check += 1
                }
                if !duplicate {
                    doc.attributes.append(FastHTMLAttribute(name: aName, value: aValue))
                }
            }
        }

        if isFragment && (tag == "html" || tag == "body" || tag == "head") {
            doc.attributes.removeSubrange(attrStart..<doc.attributes.count)
            return
        }

        let attrCount = doc.attributes.count - attrStart
        applyAutoClose(for: tag)

        if tag == "base" && !sawBaseHref && templateDepth == 0 {
            var i = attrStart
            while i < attrStart + attrCount {
                if doc.attributes[i].name == "href" {
                    let hrefVal = doc.attributes[i].value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !hrefVal.isEmpty {
                        sawBaseHref = true
                        if doc.baseURI.isEmpty {
                            doc.baseURI = hrefVal
                        } else if let baseURL = URL(string: doc.baseURI),
                                  let resolved = URL(string: hrefVal, relativeTo: baseURL)?.absoluteURL.absoluteString {
                            doc.baseURI = resolved
                        }
                    }
                    break
                }
                i += 1
            }
        }

        let nodeIdx = Int32(doc.nodes.count)
        doc.nodes.append(FastHTMLNode(kind: .element(tag: tag, attrStart: attrStart, attrCount: attrCount)))
        doc.appendChild(nodeIdx, to: openStack.last?.nodeIdx ?? 0)

        if tag == "body" && !isFragment && templateDepth == 0 && doc.bodyIndex == 0
            && (openStack.count == 1 || (openStack.count == 2 && openStack[1].tag == "html")) {
            doc.bodyIndex = nodeIdx
        }

        if Self.voidElements.contains(tag)
            || (selfClosing && (foreignDepth > 0 || tag == "svg" || tag == "math")) {
            return
        }

        if Self.rawTextElements.contains(tag) {
            try consumeRawText(untilClosing: tag, parentIdx: nodeIdx, decodeEntities: false)
            return
        }
        if Self.rcdataElements.contains(tag) {
            try consumeRawText(untilClosing: tag, parentIdx: nodeIdx, decodeEntities: true)
            return
        }

        if tag == "template" { templateDepth += 1 }
        if tag == "svg" || tag == "math" { foreignDepth += 1 }
        openStack.append((nodeIdx, tag))
    }

    private mutating func applyAutoClose(for tag: String) {
        if templateDepth == 0, openStack.last?.tag == "head", !Self.headAllowedElements.contains(tag) {
            popOpenStack(downTo: openStack.count - 1)
        }
        if tag == "body" {
            closeIfOpen("head", stopAt: ["html", "template"])
            return
        }
        if Self.pClosingElements.contains(tag) {
            closeIfOpen("p", stopAt: Self.scopeBoundaries)
        }
        if Self.headingElements.contains(tag) {
            if let top = openStack.last, Self.headingElements.contains(top.tag) {
                popOpenStack(downTo: openStack.count - 1)
            }
        }
        switch tag {
        case "li":
            closeIfOpen("li", stopAt: ["ul", "ol", "menu", "table", "body", "html", "template"])
        case "dt", "dd":
            closeAny(["dt", "dd"], stopAt: ["dl", "table", "body", "html", "template"])
        case "option":
            closeIfOpen("option", stopAt: ["select", "optgroup", "body", "html", "template"])
        case "tr":
            closeAny(["td", "th"], stopAt: ["tr", "table", "tbody", "thead", "tfoot", "body", "html", "template"])
            closeIfOpen("tr", stopAt: ["table", "tbody", "thead", "tfoot", "body", "html", "template"])
        case "td", "th":
            closeAny(["td", "th"], stopAt: ["tr", "table", "tbody", "thead", "tfoot", "body", "html", "template"])
        case "thead", "tbody", "tfoot":
            closeAny(["td", "th"], stopAt: ["tr", "table", "tbody", "thead", "tfoot", "body", "html", "template"])
            closeIfOpen("tr", stopAt: ["table", "tbody", "thead", "tfoot", "body", "html", "template"])
            closeAny(["thead", "tbody", "tfoot"], stopAt: ["table", "body", "html", "template"])
        default:
            break
        }
    }

    private mutating func closeIfOpen(_ target: String, stopAt boundaries: Set<String>) {
        var i = openStack.count - 1
        while i >= 1 {
            let t = openStack[i].tag
            if t == target {
                popOpenStack(downTo: i)
                return
            }
            if boundaries.contains(t) { return }
            i -= 1
        }
    }

    private mutating func closeAny(_ targets: Set<String>, stopAt boundaries: Set<String>) {
        var i = openStack.count - 1
        while i >= 1 {
            let t = openStack[i].tag
            if targets.contains(t) {
                popOpenStack(downTo: i)
                return
            }
            if boundaries.contains(t) { return }
            i -= 1
        }
    }

    private mutating func consumeRawText(
        untilClosing tag: String,
        parentIdx: Int32,
        decodeEntities: Bool
    ) throws {
        let count = bytes.count
        let contentStart = pos
        let tagBytes = Array(tag.utf8)
        let tagLen = tagBytes.count
        var contentEnd = count

        while pos < count {
            if (pos & 4095) == 0 {
                try cancellation.check()
            }
            if bytes[pos] == 0x3C && pos + 2 + tagLen <= count && bytes[pos + 1] == 0x2F {
                var matched = true
                for k in 0..<tagLen {
                    if asciiLower(bytes[pos + 2 + k]) != tagBytes[k] {
                        matched = false
                        break
                    }
                }
                if matched {
                    let afterTag = pos + 2 + tagLen
                    if afterTag == count || isHTMLWhitespace(bytes[afterTag]) || bytes[afterTag] == 0x3E || bytes[afterTag] == 0x2F {
                        contentEnd = pos
                        pos = afterTag
                        while pos < count && bytes[pos] != 0x3E { pos += 1 }
                        if pos < count { pos += 1 }
                        break
                    }
                }
            }
            pos += 1
        }

        if contentEnd > contentStart {
            if decodeEntities {
                let s = FastHTMLEntities.decode(bytes: bytes, start: contentStart, end: contentEnd, isAttribute: false)
                let idx = Int32(doc.nodes.count)
                doc.nodes.append(FastHTMLNode(kind: .text(s)))
                doc.appendChild(idx, to: parentIdx)
            } else {
                let s = String(decoding: bytes[contentStart..<contentEnd], as: UTF8.self)
                let idx = Int32(doc.nodes.count)
                doc.nodes.append(FastHTMLNode(kind: .data(s)))
                doc.appendChild(idx, to: parentIdx)
            }
        }
    }
}

enum FastHTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "AMP": "&", "LT": "<", "GT": ">", "QUOT": "\"", "COPY": "©", "REG": "®",
        "nbsp": "\u{00A0}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}",
        "copy": "©", "reg": "®", "trade": "™", "mdash": "—", "ndash": "–",
        "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "sbquo": "‚", "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "bull": "•", "middot": "·", "times": "×", "divide": "÷", "plusmn": "±",
        "deg": "°", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤",
        "sect": "§", "para": "¶", "dagger": "†", "Dagger": "‡", "permil": "‰",
        "prime": "′", "Prime": "″", "micro": "µ", "frac14": "¼", "frac12": "½", "frac34": "¾",
        "sup1": "¹", "sup2": "²", "sup3": "³", "iexcl": "¡", "iquest": "¿", "brvbar": "¦",
        "macr": "¯", "acute": "´", "cedil": "¸", "uml": "¨", "ordf": "ª", "ordm": "º",
        "not": "¬", "shy": "\u{00AD}", "circ": "ˆ", "tilde": "˜", "oline": "‾", "frasl": "⁄",
        "OElig": "Œ", "oelig": "œ", "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ", "fnof": "ƒ",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ",
        "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë",
        "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï", "ETH": "Ð", "Ntilde": "Ñ",
        "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý", "THORN": "Þ", "szlig": "ß",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ",
        "ccedil": "ç", "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë",
        "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "eth": "ð", "ntilde": "ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "thorn": "þ", "yuml": "ÿ",
        "Alpha": "Α", "Beta": "Β", "Gamma": "Γ", "Delta": "Δ", "Epsilon": "Ε", "Zeta": "Ζ",
        "Eta": "Η", "Theta": "Θ", "Iota": "Ι", "Kappa": "Κ", "Lambda": "Λ", "Mu": "Μ",
        "Nu": "Ν", "Xi": "Ξ", "Omicron": "Ο", "Pi": "Π", "Rho": "Ρ", "Sigma": "Σ",
        "Tau": "Τ", "Upsilon": "Υ", "Phi": "Φ", "Chi": "Χ", "Psi": "Ψ", "Omega": "Ω",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "zeta": "ζ",
        "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ",
        "nu": "ν", "xi": "ξ", "omicron": "ο", "pi": "π", "rho": "ρ", "sigmaf": "ς", "sigma": "σ",
        "tau": "τ", "upsilon": "υ", "phi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "thetasym": "ϑ", "upsih": "ϒ", "piv": "ϖ",
        "larr": "←", "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔", "crarr": "↵",
        "lArr": "⇐", "uArr": "⇑", "rArr": "⇒", "dArr": "⇓", "hArr": "⇔",
        "forall": "∀", "part": "∂", "exist": "∃", "empty": "∅", "nabla": "∇", "isin": "∈",
        "notin": "∉", "ni": "∋", "prod": "∏", "sum": "∑", "minus": "−", "lowast": "∗",
        "radic": "√", "prop": "∝", "infin": "∞", "ang": "∠", "and": "∧", "or": "∨",
        "cap": "∩", "cup": "∪", "int": "∫", "there4": "∴", "sim": "∼", "cong": "≅",
        "asymp": "≈", "approx": "≈", "ne": "≠", "equiv": "≡", "le": "≤", "ge": "≥",
        "sub": "⊂", "sup": "⊃", "nsub": "⊄", "sube": "⊆", "supe": "⊇", "oplus": "⊕",
        "otimes": "⊗", "perp": "⊥", "sdot": "⋅", "lceil": "⌈", "rceil": "⌉", "lfloor": "⌊",
        "rfloor": "⌋", "lang": "⟨", "rang": "⟩", "loz": "◊", "weierp": "℘", "image": "ℑ",
        "real": "ℜ", "alefsym": "ℵ",
        "spades": "♠", "clubs": "♣", "hearts": "♥", "diams": "♦",
        "sol": "/", "bsol": "\\", "colon": ":", "semi": ";", "comma": ",", "period": ".",
        "excl": "!", "quest": "?", "num": "#", "dollar": "$", "percnt": "%", "ast": "*",
        "plus": "+", "equals": "=", "commat": "@", "lsqb": "[", "rsqb": "]", "lcub": "{",
        "rcub": "}", "lpar": "(", "rpar": ")", "verbar": "|", "lowbar": "_", "grave": "`",
        "Hat": "^", "check": "✓", "checkmark": "✓", "cross": "✗", "star": "☆", "starf": "★",
        "NewLine": "\n", "Tab": "\t"
    ]

    private static let windows1252C1: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
    ]

    static func decode(
        bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        isAttribute: Bool
    ) -> String {
        guard end > start else { return "" }
        var firstAmp = -1
        var i = start
        while i < end {
            if bytes[i] == 0x26 {
                firstAmp = i
                break
            }
            i += 1
        }
        if firstAmp == -1 {
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }

        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        var literalStart = start
        i = firstAmp

        while i < end {
            if bytes[i] != 0x26 {
                i += 1
                continue
            }
            if let decoded = parseEntity(bytes: bytes, at: i, end: end, isAttribute: isAttribute) {
                if i > literalStart {
                    out.append(contentsOf: bytes[literalStart..<i])
                }
                out.append(contentsOf: decoded.bytes)
                i = decoded.nextIndex
                literalStart = i
            } else {
                i += 1
            }
        }

        if literalStart == start {
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }
        if literalStart < end {
            out.append(contentsOf: bytes[literalStart..<end])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func parseEntity(
        bytes: UnsafeBufferPointer<UInt8>,
        at start: Int,
        end: Int,
        isAttribute: Bool
    ) -> (bytes: [UInt8], nextIndex: Int)? {
        let p = start + 1
        guard p < end else { return nil }

        if bytes[p] == 0x23 {
            var cursor = p + 1
            guard cursor < end else { return nil }
            var isHex = false
            if bytes[cursor] == 0x78 || bytes[cursor] == 0x58 {
                isHex = true
                cursor += 1
            }
            let digitStart = cursor
            var code: UInt32 = 0
            while cursor < end {
                let b = bytes[cursor]
                let digit: UInt32
                if b >= 0x30 && b <= 0x39 {
                    digit = UInt32(b - 0x30)
                } else if isHex && b >= 0x41 && b <= 0x46 {
                    digit = UInt32(b - 0x41 + 10)
                } else if isHex && b >= 0x61 && b <= 0x66 {
                    digit = UInt32(b - 0x61 + 10)
                } else {
                    break
                }
                if code <= 0x10FFFF {
                    code = code * (isHex ? 16 : 10) + digit
                }
                cursor += 1
            }
            guard cursor > digitStart else { return nil }
            if cursor < end && bytes[cursor] == 0x3B {
                cursor += 1
            }
            let scalarValue = normalizeNumericCodePoint(code)
            var utf8: [UInt8] = []
            appendUTF8(scalarValue, to: &utf8)
            return (utf8, cursor)
        }

        var cursor = p
        let maxEnd = min(end, p + 32)
        while cursor < maxEnd {
            let b = bytes[cursor]
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) {
                cursor += 1
            } else {
                break
            }
        }
        guard cursor > p else { return nil }
        let hasSemicolon = cursor < end && bytes[cursor] == 0x3B
        if !hasSemicolon {
            if isAttribute && cursor < end {
                let next = bytes[cursor]
                if next == 0x3D || (next >= 0x30 && next <= 0x39) || (next >= 0x41 && next <= 0x5A) || (next >= 0x61 && next <= 0x7A) {
                    return nil
                }
            }
            let name = String(decoding: bytes[p..<cursor], as: UTF8.self)
            guard (name == "amp" || name == "lt" || name == "gt" || name == "quot" || name == "nbsp" || name == "copy" || name == "reg"),
                  let value = named[name] else {
                return nil
            }
            return (Array(value.utf8), cursor)
        }
        let name = String(decoding: bytes[p..<cursor], as: UTF8.self)
        guard let value = named[name] else { return nil }
        return (Array(value.utf8), cursor + 1)
    }

    private static func normalizeNumericCodePoint(_ code: UInt32) -> UInt32 {
        if code == 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) {
            return 0xFFFD
        }
        if code >= 0x80 && code <= 0x9F {
            return windows1252C1[Int(code - 0x80)]
        }
        return code
    }

    private static func appendUTF8(_ scalarValue: UInt32, to out: inout [UInt8]) {
        if scalarValue < 0x80 {
            out.append(UInt8(scalarValue))
        } else if scalarValue < 0x800 {
            out.append(0xC0 | UInt8(scalarValue >> 6))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        } else if scalarValue < 0x10000 {
            out.append(0xE0 | UInt8(scalarValue >> 12))
            out.append(0x80 | UInt8((scalarValue >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        } else {
            out.append(0xF0 | UInt8(scalarValue >> 18))
            out.append(0x80 | UInt8((scalarValue >> 12) & 0x3F))
            out.append(0x80 | UInt8((scalarValue >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalarValue & 0x3F))
        }
    }
}
