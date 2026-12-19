import Foundation

/// 轻量级 UTF-8 字节流式 XML 格式化器：
/// - 仅在 `XMLParser` 已完成严格语法、实体安全与嵌套深度校验后调用；
/// - 跳过 Foundation `XMLDocument` 的整树 ObjC 对象构建与逐节点 `xmlString` 序列化，
///   使用紧凑值类型节点池 + 单链表孩子索引 + 字节输出缓冲单遍直出；
/// - 对含 `xml:space`、内部 DTD 子集（`<!DOCTYPE ... [`）或裸 CR 的罕见文档返回 `nil`，
///   无缝回退至流式化的 `XMLDocument` 路径以保持 100% 边界兼容。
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
        case doctype(span: Span)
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

        // 含裸 CR 或 xml:space 或内部 DTD 实体声明的文档交由流式化的 XMLDocument 路径处理，
        // 保证 xml:space="preserve" 细微缩进及内部实体展开 100% 与 Foundation 对齐。
        if needsFoundationFallback(bytes) {
            return nil
        }

        var nodes: [Node] = []
        nodes.reserveCapacity(max(16, bytes.count / 16))
        var attrs: [RawAttribute] = []
        attrs.reserveCapacity(max(8, bytes.count / 32))

        // 虚拟根节点 0 承载顶层 preamble（PI/注释/DOCTYPE）、文档根元素及尾部注释/PI。
        nodes.append(Node(payload: .element(name: Span(start: 0, end: 0), attrStart: 0, attrCount: 0, isSelfClosing: false)))

        guard try parse(bytes: bytes, nodes: &nodes, attrs: &attrs) else {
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
                // 顶层空白忽略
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
            case .comment(let span), .pi(let span), .doctype(let span), .cdata(let span, _):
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
            if b == 0x0D { // \r（XML 1.0 行尾 CR/CRLF 规范化交给 Foundation）
                return true
            }
            // 快速匹配 "xml:space"
            if b == 0x78, i + 9 <= count,
               bytes[i + 1] == 0x6D, bytes[i + 2] == 0x6C, bytes[i + 3] == 0x3A,
               bytes[i + 4] == 0x73, bytes[i + 5] == 0x70, bytes[i + 6] == 0x61,
               bytes[i + 7] == 0x63, bytes[i + 8] == 0x65 {
                return true
            }
            // 快速匹配 "<!ENTITY" 或 "<!DOCTYPE ... [" 内部子集
            if b == 0x3C, i + 2 < count, bytes[i + 1] == 0x21 {
                if bytes[i + 2] == 0x45 || bytes[i + 2] == 0x65 { // <!E...
                    return true
                }
                if i + 9 <= count,
                   (bytes[i + 2] == 0x44 || bytes[i + 2] == 0x64),
                   (bytes[i + 3] == 0x4F || bytes[i + 3] == 0x6F),
                   (bytes[i + 4] == 0x43 || bytes[i + 4] == 0x63),
                   (bytes[i + 5] == 0x54 || bytes[i + 5] == 0x74),
                   (bytes[i + 6] == 0x59 || bytes[i + 6] == 0x79),
                   (bytes[i + 7] == 0x50 || bytes[i + 7] == 0x70),
                   (bytes[i + 8] == 0x45 || bytes[i + 8] == 0x65) {
                    // 扫到该 DOCTYPE 结束，查看是否含内部子集 '['
                    var j = i + 9
                    var q: UInt8 = 0
                    while j < count {
                        let c = bytes[j]
                        if q != 0 {
                            if c == q { q = 0 }
                        } else if c == 0x22 || c == 0x27 {
                            q = c
                        } else if c == 0x5B { // [
                            return true
                        } else if c == 0x3E { // >
                            break
                        }
                        j += 1
                    }
                }
            }
            i += 1
        }
        return false
    }

    private static func parse(
        bytes: [UInt8],
        nodes: inout [Node],
        attrs: inout [RawAttribute]
    ) throws -> Bool {
        let count = bytes.count
        var index = 0
        var step = 0
        var stack: [Int] = [0]
        stack.reserveCapacity(68)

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
            // 使用单调 +1 迭代计数器而非跳步字节偏移，确保无论标签长度奇偶均可靠命中取消探测。
            try StructuredTextExecution.checkpoint(step)
            step &+= 1
            guard let parentIdx = stack.last else { return false }
            let b = bytes[index]

            if b != 0x3C { // 文本节点
                let start = index
                var isWhitespaceOnly = true
                var sawNonEntityChar = false
                var sawAmpersand = false
                while index < count, bytes[index] != 0x3C {
                    let c = bytes[index]
                    if c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D {
                        isWhitespaceOnly = false
                        if c == 0x26 { // &
                            sawAmpersand = true
                        } else if !sawAmpersand {
                            sawNonEntityChar = true
                        }
                    }
                    index += 1
                }
                // 文本含字符引用（如 &#10; / &#32;）且可能解码为纯空白时，回退至 Foundation 精准判定。
                if sawAmpersand && !sawNonEntityChar && mayContainOnlyWhitespaceAndCharRefs(bytes, start: start, end: index) {
                    return false
                }
                if parentIdx != 0 {
                    let nodeIdx = nodes.count
                    nodes.append(Node(payload: .text(span: Span(start: start, end: index), isWhitespaceOnly: isWhitespaceOnly)))
                    appendChild(nodeIdx, to: parentIdx, isStructured: false, isSignificantText: !isWhitespaceOnly)
                }
                continue
            }

            // 以 '<' 开头
            guard index + 1 < count else { return false }
            let next = bytes[index + 1]

            if next == 0x2F { // 结束标签 </name>
                guard stack.count > 1 else { return false }
                guard let closePos = findByte(0x3E, in: bytes, from: index + 2) else { return false }
                stack.removeLast()
                index = closePos + 1
                continue
            }

            if next == 0x3F { // 处理指令 <?...?>
                let start = index
                guard let endPos = findTwoBytes(0x3F, 0x3E, in: bytes, from: index + 2) else { return false }
                index = endPos + 2
                let nodeIdx = nodes.count
                nodes.append(Node(payload: .pi(span: Span(start: start, end: index))))
                appendChild(nodeIdx, to: parentIdx, isStructured: true, isSignificantText: false)
                continue
            }

            if next == 0x21 { // 注释 / CDATA / DOCTYPE
                let start = index
                if index + 3 < count, bytes[index + 2] == 0x2D, bytes[index + 3] == 0x2D { // <!--
                    guard let endPos = findThreeBytes(0x2D, 0x2D, 0x3E, in: bytes, from: index + 4) else { return false }
                    index = endPos + 3
                    let nodeIdx = nodes.count
                    nodes.append(Node(payload: .comment(span: Span(start: start, end: index))))
                    appendChild(nodeIdx, to: parentIdx, isStructured: true, isSignificantText: false)
                    continue
                }
                if index + 8 < count,
                   bytes[index + 2] == 0x5B, bytes[index + 3] == 0x43, bytes[index + 4] == 0x44,
                   bytes[index + 5] == 0x41, bytes[index + 6] == 0x54, bytes[index + 7] == 0x41,
                   bytes[index + 8] == 0x5B { // <![CDATA[
                    let contentStart = index + 9
                    guard let endPos = findThreeBytes(0x5D, 0x5D, 0x3E, in: bytes, from: contentStart) else { return false }
                    var cdataWhitespaceOnly = true
                    var p = contentStart
                    while p < endPos {
                        let c = bytes[p]
                        if c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D {
                            cdataWhitespaceOnly = false
                            break
                        }
                        p += 1
                    }
                    index = endPos + 3
                    let nodeIdx = nodes.count
                    nodes.append(Node(payload: .cdata(span: Span(start: start, end: index), isWhitespaceOnly: cdataWhitespaceOnly)))
                    // 与 Foundation XMLDocument（.nodePreserveCDATA 中 CDATA.kind == .text）完全对齐：
                    // 非空白 CDATA 视为显著文本（构成混合内容需紧凑保留），纯空白 CDATA 在多行容器中剔除。
                    appendChild(nodeIdx, to: parentIdx, isStructured: false, isSignificantText: !cdataWhitespaceOnly)
                    continue
                }
                // DOCTYPE（已排除内部子集 '['）
                var j = index + 2
                var q: UInt8 = 0
                var closed = false
                while j < count {
                    let c = bytes[j]
                    if q != 0 {
                        if c == q { q = 0 }
                    } else if c == 0x22 || c == 0x27 {
                        q = c
                    } else if c == 0x3E {
                        j += 1
                        closed = true
                        break
                    }
                    j += 1
                }
                guard closed else { return false }
                let nodeIdx = nodes.count
                nodes.append(Node(payload: .doctype(span: Span(start: start, end: j))))
                appendChild(nodeIdx, to: parentIdx, isStructured: false, isSignificantText: false)
                index = j
                continue
            }

            // 开始标签或自闭合标签
            let nameStart = index + 1
            var cursor = nameStart
            while cursor < count {
                let c = bytes[cursor]
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x3E || c == 0x2F {
                    break
                }
                cursor += 1
            }
            guard cursor > nameStart else { return false }
            let nameSpan = Span(start: nameStart, end: cursor)
            let attrStart = attrs.count
            var isSelfClosing = false

            while cursor < count {
                while cursor < count {
                    let c = bytes[cursor]
                    if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                        cursor += 1
                    } else {
                        break
                    }
                }
                guard cursor < count else { return false }
                if bytes[cursor] == 0x3E { // >
                    cursor += 1
                    break
                }
                if bytes[cursor] == 0x2F { // />
                    guard cursor + 1 < count, bytes[cursor + 1] == 0x3E else { return false }
                    isSelfClosing = true
                    cursor += 2
                    break
                }

                // 解析属性名
                let aNameStart = cursor
                while cursor < count {
                    let c = bytes[cursor]
                    if c == 0x3D || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                        break
                    }
                    cursor += 1
                }
                let aNameEnd = cursor
                guard aNameEnd > aNameStart else { return false }
                while cursor < count, bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A || bytes[cursor] == 0x0D {
                    cursor += 1
                }
                guard cursor < count, bytes[cursor] == 0x3D else { return false }
                cursor += 1
                while cursor < count, bytes[cursor] == 0x20 || bytes[cursor] == 0x09 || bytes[cursor] == 0x0A || bytes[cursor] == 0x0D {
                    cursor += 1
                }
                guard cursor < count else { return false }
                let quote = bytes[cursor]
                guard quote == 0x22 || quote == 0x27 else { return false }
                cursor += 1
                let valStart = cursor
                guard let valEnd = findByte(quote, in: bytes, from: cursor) else { return false }
                cursor = valEnd + 1

                let aNameLen = aNameEnd - aNameStart
                let isXMLNS = (aNameLen == 5 || (aNameLen > 5 && bytes[aNameStart + 5] == 0x3A))
                    && bytes[aNameStart] == 0x78
                    && bytes[aNameStart + 1] == 0x6D
                    && bytes[aNameStart + 2] == 0x6C
                    && bytes[aNameStart + 3] == 0x6E
                    && bytes[aNameStart + 4] == 0x73
                // 单引号 xmlns 声明在 Foundation XMLDocument 下统一序列化为双引号，回退以保持逐字节自洽。
                if isXMLNS && quote == 0x27 {
                    return false
                }

                attrs.append(RawAttribute(
                    name: Span(start: aNameStart, end: aNameEnd),
                    quote: quote,
                    value: Span(start: valStart, end: valEnd),
                    isXMLNS: isXMLNS
                ))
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
            if !isSelfClosing {
                stack.append(nodeIdx)
            }
            index = cursor
        }

        return stack.count == 1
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

        // 混合内容或无结构化子节点：原样紧凑输出全部子节点（保留内部文本空格），不插入缩进换行。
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
                case .cdata(let span, _), .comment(let span), .pi(let span), .doctype(let span):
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
            case .cdata(let span, _), .comment(let span), .pi(let span), .doctype(let span):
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
        try out.appendByte(0x3C) // <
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
                // 对齐 Foundation XMLDocument 序列化契约：xmlns 声明排在普通属性之前。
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
            try out.appendByte(0x3E) // >
        }
    }

    private static func writeAttribute(
        _ attr: RawAttribute,
        bytes: [UInt8],
        out: inout ByteOutput
    ) throws {
        try out.appendByte(0x20)
        try out.appendSlice(bytes, attr.name)
        try out.appendByte(0x3D) // =
        try out.appendByte(attr.quote)

        let start = attr.value.start
        let end = attr.value.end
        var segStart = start
        var i = start
        while i < end {
            let b = bytes[i]
            if b == 0x3E { // > -> &gt;
                if i > segStart { try out.appendSlice(bytes, Span(start: segStart, end: i)) }
                try out.appendASCII("&gt;")
                segStart = i + 1
            } else if b == 0x09 || b == 0x0A { // XML 1.0 §3.3.3 字面量空白属性规范化为空格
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

    /// 文本节点中的裸 `>` 统一转义为 `&gt;`，保持快路径与 Foundation fallback 逐字节一致。
    private static func writeTextSlice(
        _ bytes: [UInt8],
        _ span: Span,
        out: inout ByteOutput
    ) throws {
        var segStart = span.start
        var i = span.start
        let end = span.end
        while i < end {
            if bytes[i] == 0x3E { // >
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

    /// 文本节点是否完全由空白与 `&...;` 字符/实体引用构成（例如 `&#10;` / `&#32;`），
    /// 此类文本解码后可能成为纯空白，交回 Foundation 精准处理。
    private static func mayContainOnlyWhitespaceAndCharRefs(_ bytes: [UInt8], start: Int, end: Int) -> Bool {
        var i = start
        while i < end {
            let b = bytes[i]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                i += 1
                continue
            }
            if b == 0x26 { // &...;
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
    private static func findByte(_ target: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        let count = bytes.count
        while i < count {
            if bytes[i] == target { return i }
            i += 1
        }
        return nil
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
