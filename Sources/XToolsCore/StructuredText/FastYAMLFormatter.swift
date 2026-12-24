import Foundation
internal import CYaml

enum FastYAMLFormatter {
    enum Outcome {
        case formatted(String)
        case preserveComments(hasAnchorsOrAliases: Bool)
        case fallback
    }

    private enum NodeKind {
        case scalar(offset: Int, length: Int, style: yaml_scalar_style_t)
        case sequence(childStart: Int, childCount: Int, style: yaml_sequence_style_t)
        case mapping(pairStart: Int, pairCount: Int, style: yaml_mapping_style_t)
    }

    private struct Pair {
        let key: Int32
        let value: Int32
    }

    private struct ScalarSlice: Hashable {
        let offset: Int
        let length: Int
        let hash: UInt64

        func hash(into hasher: inout Hasher) {
            hasher.combine(hash)
        }

        static func == (lhs: ScalarSlice, rhs: ScalarSlice) -> Bool {
            lhs.hash == rhs.hash && lhs.length == rhs.length && lhs.offset == rhs.offset
        }
    }

    private struct Frame {
        let isMapping: Bool
        let seqStyle: yaml_sequence_style_t
        let mapStyle: yaml_mapping_style_t
        var children: [Int32] = []
        var pairs: [Pair] = []
        var pendingKey: Int32 = -1
        var seenKeyBuckets: [UInt64: [ScalarSlice]] = [:]
        var height: Int = 1
        var nodeCount: Int = 1
        var hashBytes: Int = 0
    }

    private final class InputReader {
        let base: UnsafePointer<UInt8>?
        let count: Int
        var offset = 0
        var interruption: Error?

        init(base: UnsafePointer<UInt8>?, count: Int) {
            self.base = base
            self.count = count
        }

        func read(into buffer: UnsafeMutablePointer<UInt8>, capacity: Int, count outCount: UnsafeMutablePointer<Int>) -> Int32 {
            do {
                try StructuredTextExecution.checkCancellation()
                let amount = min(capacity, min(16_384, count - offset))
                if amount > 0, let base {
                    buffer.update(from: base.advanced(by: offset), count: amount)
                }
                offset += amount
                outCount.pointee = amount
                return 1
            } catch {
                interruption = error
                outCount.pointee = 0
                return 0
            }
        }
    }

    private final class OutputWriter {
        var bytes: [UInt8] = []
        let limit: Int
        var failure: Error?
        var writeCalls = 0

        init(capacity: Int, limit: Int) {
            self.limit = limit
            self.bytes.reserveCapacity(min(capacity, limit))
        }

        func write(_ buffer: UnsafePointer<UInt8>, size: Int) -> Int32 {
            if (writeCalls & 31) == 0 {
                do {
                    try StructuredTextExecution.checkCancellation()
                } catch {
                    failure = error
                    return 0
                }
            }
            writeCalls &+= 1
            guard size <= limit - bytes.count else {
                failure = StructuredTextResourceError(format: "YAML", reason: "结果超过处理容量上限")
                return 0
            }
            bytes.append(contentsOf: UnsafeBufferPointer(start: buffer, count: size))
            return 1
        }
    }

    static func formatValidatedIfEligible(
        _ input: String,
        indent: Int,
        sortKeys: Bool,
        hasStructuralComment: Bool
    ) throws -> Outcome {
        try StructuredTextExecution.validateInput(input, format: "YAML")
        try StructuredTextExecution.validateIndent(indent, format: "YAML")

        var mutableInput = input
        return try mutableInput.withUTF8 { inputBytes in
            var parser = yaml_parser_t()
            guard yaml_parser_initialize(&parser) != 0 else {
                throw StructuredTextResourceError(format: "YAML", reason: "解析资源不足")
            }
            defer { yaml_parser_delete(&parser) }

            let reader = InputReader(base: inputBytes.baseAddress, count: inputBytes.count)
            defer { withExtendedLifetime(reader) {} }
            yaml_parser_set_input(&parser, { context, buffer, size, count in
                guard let context, let buffer, let count else { return 0 }
                return Unmanaged<InputReader>.fromOpaque(context).takeUnretainedValue()
                    .read(into: buffer, capacity: size, count: count)
            }, Unmanaged.passUnretained(reader).toOpaque())

            var arena: [UInt8] = []
            let needTree = !hasStructuralComment
            if needTree {
                arena.reserveCapacity(inputBytes.count)
            }
            var nodes: [NodeKind] = []
            var seqChildren: [Int32] = []
            var mapPairs: [Pair] = []
            if needTree {
                nodes.reserveCapacity(max(32, inputBytes.count / 24))
                seqChildren.reserveCapacity(max(16, inputBytes.count / 48))
                mapPairs.reserveCapacity(max(16, inputBytes.count / 32))
            }

            var stack: [Frame] = []
            stack.reserveCapacity(32)
            var rootNode: Int32 = -1
            var docCount = 0
            var hasAnchorsOrAliases = false
            var outputUpperBound = inputBytes.count
            var mappingKeyNodes = 0
            var mappingKeyBytes = 0
            var expandedTagBytes = 0
            let clampedIndent = max(2, min(indent, 9))
            var eventCount = 0

            func scalarBytesEqual(_ a: ScalarSlice, _ b: ScalarSlice) -> Bool {
                guard a.length == b.length else { return false }
                for k in 0..<a.length where arena[a.offset + k] != arena[b.offset + k] {
                    return false
                }
                return true
            }

            func checkDuplicateKey(_ slice: ScalarSlice, in frame: inout Frame) -> Bool {
                if let list = frame.seenKeyBuckets[slice.hash] {
                    for existing in list where scalarBytesEqual(existing, slice) {
                        return true
                    }
                    frame.seenKeyBuckets[slice.hash]?.append(slice)
                    return false
                }
                frame.seenKeyBuckets[slice.hash] = [slice]
                return false
            }

            while true {
                try StructuredTextExecution.checkpoint(eventCount)
                eventCount += 1
                var event = yaml_event_t()
                guard yaml_parser_parse(&parser, &event) != 0 else {
                    if let interruption = reader.interruption { throw interruption }
                    return .fallback
                }
                defer { yaml_event_delete(&event) }

                var completedNode: Int32 = -1
                var completedWasScalar = false
                var completedHeight = 0
                var completedNodes = 1
                var completedHashBytes = 0

                switch event.type {
                case YAML_STREAM_START_EVENT:
                    continue
                case YAML_STREAM_END_EVENT:
                    try StructuredTextExecution.checkCancellation()
                    if docCount > 1 { return .fallback }
                    if hasAnchorsOrAliases {
                        return .preserveComments(hasAnchorsOrAliases: true)
                    }
                    if hasStructuralComment {
                        return .preserveComments(hasAnchorsOrAliases: false)
                    }
                    guard outputUpperBound <= StructuredTextExecution.outputByteLimit else {
                        throw StructuredTextResourceError(format: "YAML", reason: "预计序列化结果超过处理容量上限")
                    }
                    guard rootNode >= 0 else {
                        return .formatted("")
                    }
                    return try emitTree(
                        root: rootNode,
                        nodes: nodes,
                        arena: arena,
                        seqChildren: seqChildren,
                        mapPairs: &mapPairs,
                        indent: max(0, indent),
                        sortKeys: sortKeys,
                        estimatedBytes: inputBytes.count + inputBytes.count / 4
                    )

                case YAML_DOCUMENT_START_EVENT:
                    docCount += 1
                    if docCount > 1 { return .fallback }
                    outputUpperBound += 16
                    continue

                case YAML_DOCUMENT_END_EVENT:
                    continue

                case YAML_ALIAS_EVENT:
                    hasAnchorsOrAliases = true
                    return .fallback

                case YAML_MAPPING_START_EVENT:
                    guard stack.count < YAMLProcessingPreflight.maximumDepth else {
                        throw StructuredTextResourceError(format: "YAML", reason: "嵌套或别名引用深度超过 64 层处理上限")
                    }
                    if event.data.mapping_start.anchor != nil {
                        hasAnchorsOrAliases = true
                        return .fallback
                    }
                    if event.data.mapping_start.tag != nil { return .fallback }
                    expandedTagBytes += 32
                    outputUpperBound += 32 + 16 + (stack.count + 1) * clampedIndent
                    stack.append(Frame(
                        isMapping: true,
                        seqStyle: YAML_ANY_SEQUENCE_STYLE,
                        mapStyle: event.data.mapping_start.style,
                        hashBytes: 32
                    ))
                    continue

                case YAML_SEQUENCE_START_EVENT:
                    guard stack.count < YAMLProcessingPreflight.maximumDepth else {
                        throw StructuredTextResourceError(format: "YAML", reason: "嵌套或别名引用深度超过 64 层处理上限")
                    }
                    if event.data.sequence_start.anchor != nil {
                        hasAnchorsOrAliases = true
                        return .fallback
                    }
                    if event.data.sequence_start.tag != nil { return .fallback }
                    expandedTagBytes += 32
                    outputUpperBound += 32 + 16 + (stack.count + 1) * clampedIndent
                    stack.append(Frame(
                        isMapping: false,
                        seqStyle: event.data.sequence_start.style,
                        mapStyle: YAML_ANY_MAPPING_STYLE,
                        hashBytes: 32
                    ))
                    continue

                case YAML_MAPPING_END_EVENT:
                    guard let frame = stack.popLast(), frame.isMapping else { return .fallback }
                    if needTree {
                        let start = mapPairs.count
                        mapPairs.append(contentsOf: frame.pairs)
                        let idx = Int32(nodes.count)
                        nodes.append(.mapping(pairStart: start, pairCount: frame.pairs.count, style: frame.mapStyle))
                        completedNode = idx
                    } else {
                        completedNode = 0
                    }
                    completedHeight = frame.height
                    completedNodes = frame.nodeCount
                    completedHashBytes = frame.hashBytes

                case YAML_SEQUENCE_END_EVENT:
                    guard let frame = stack.popLast(), !frame.isMapping else { return .fallback }
                    if needTree {
                        let start = seqChildren.count
                        seqChildren.append(contentsOf: frame.children)
                        let idx = Int32(nodes.count)
                        nodes.append(.sequence(childStart: start, childCount: frame.children.count, style: frame.seqStyle))
                        completedNode = idx
                    } else {
                        completedNode = 0
                    }
                    completedHeight = frame.height
                    completedNodes = frame.nodeCount
                    completedHashBytes = frame.hashBytes

                case YAML_SCALAR_EVENT:
                    if event.data.scalar.anchor != nil {
                        hasAnchorsOrAliases = true
                        return .fallback
                    }
                    if event.data.scalar.tag != nil { return .fallback }
                    let len = event.data.scalar.length
                    expandedTagBytes += 32
                    outputUpperBound += 32 + 16 + (stack.count + 1) * clampedIndent
                    let isMappingKey = !stack.isEmpty && stack[stack.count - 1].isMapping && stack[stack.count - 1].pendingKey < 0

                    var sliceOffset = 0
                    var hash: UInt64 = 14695981039346656037
                    if let ptr = event.data.scalar.value, len > 0 {
                        let buf = UnsafeBufferPointer(start: ptr, count: len)
                        let newlineCharge = 2 + (stack.count + 1) * clampedIndent
                        var extra = 0
                        var bi = 0
                        var scalarOffset = 0
                        while bi < len {
                            try StructuredTextExecution.checkpoint(scalarOffset)
                            scalarOffset += 1
                            let b0 = buf[bi]
                            if b0 < 0x80 {
                                if isMappingKey {
                                    hash = (hash ^ UInt64(b0)) &* 1099511628211
                                }
                                if b0 >= 0x20 && b0 <= 0x7E {
                                    extra += (b0 == 0x5C || b0 == 0x22) ? 2 : 1
                                } else if b0 == 0x0A || b0 == 0x0D {
                                    extra += newlineCharge
                                } else {
                                    extra += 4
                                }
                                bi += 1
                            } else {
                                if isMappingKey {
                                    return .fallback
                                }
                                if b0 >= 0xC2 && b0 <= 0xDF, bi + 1 < len, (buf[bi + 1] & 0xC0) == 0x80 {
                                    extra += (b0 <= 0xC3) ? 4 : 6
                                    bi += 2
                                } else if b0 >= 0xE0 && b0 <= 0xEF, bi + 2 < len {
                                    let b1 = buf[bi + 1], b2 = buf[bi + 2]
                                    let valid = (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80
                                        && !(b0 == 0xE0 && b1 < 0xA0)
                                        && !(b0 == 0xED && b1 >= 0xA0)
                                    extra += 6
                                    bi += valid ? 3 : 1
                                } else if b0 >= 0xF0 && b0 <= 0xF4, bi + 3 < len {
                                    let b1 = buf[bi + 1], b2 = buf[bi + 2], b3 = buf[bi + 3]
                                    let valid = (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80
                                        && !(b0 == 0xF0 && b1 < 0x90)
                                        && !(b0 == 0xF4 && b1 >= 0x90)
                                    extra += valid ? 10 : 6
                                    bi += valid ? 4 : 1
                                } else {
                                    extra += 6
                                    bi += 1
                                }
                            }
                        }
                        outputUpperBound += extra
                        if needTree || isMappingKey {
                            sliceOffset = arena.count
                            arena.append(contentsOf: buf)
                        }
                    } else if needTree || isMappingKey {
                        sliceOffset = arena.count
                    }

                    if isMappingKey {
                        let slice = ScalarSlice(offset: sliceOffset, length: len, hash: hash)
                        if checkDuplicateKey(slice, in: &stack[stack.count - 1]) {
                            return .fallback
                        }
                    }

                    if needTree {
                        let idx = Int32(nodes.count)
                        nodes.append(.scalar(offset: sliceOffset, length: len, style: event.data.scalar.style))
                        completedNode = idx
                    } else {
                        completedNode = 0
                    }
                    completedWasScalar = true
                    completedHeight = 0
                    completedNodes = 1
                    completedHashBytes = len + 32

                default:
                    continue
                }

                guard expandedTagBytes <= StructuredTextExecution.maximumOutputBytes else {
                    throw StructuredTextResourceError(format: "YAML", reason: "标签展开成本超过处理容量上限")
                }
                guard completedHeight + stack.count <= YAMLProcessingPreflight.maximumDepth else {
                    throw StructuredTextResourceError(format: "YAML", reason: "嵌套或别名引用深度超过 64 层处理上限")
                }

                if stack.isEmpty {
                    rootNode = completedNode
                } else {
                    let parentIdx = stack.count - 1
                    if stack[parentIdx].isMapping {
                        if stack[parentIdx].pendingKey < 0 {
                            guard completedWasScalar else {
                                return .fallback
                            }
                            guard completedNodes <= YAMLProcessingPreflight.maximumKeyNodes - mappingKeyNodes,
                                  completedHashBytes <= YAMLProcessingPreflight.maximumKeyBytes - mappingKeyBytes else {
                                throw StructuredTextResourceError(format: "YAML", reason: "映射键累计解析成本超过处理容量上限")
                            }
                            mappingKeyNodes += completedNodes
                            mappingKeyBytes += completedHashBytes
                            stack[parentIdx].pendingKey = completedNode
                        } else {
                            let keyNode = stack[parentIdx].pendingKey
                            stack[parentIdx].pendingKey = -1
                            if needTree {
                                stack[parentIdx].pairs.append(Pair(key: keyNode, value: completedNode))
                            }
                        }
                    } else if needTree {
                        stack[parentIdx].children.append(completedNode)
                    }
                    stack[parentIdx].height = max(stack[parentIdx].height, completedHeight + 1)
                    stack[parentIdx].nodeCount = min(YAMLProcessingPreflight.maximumKeyNodes + 1, stack[parentIdx].nodeCount + completedNodes)
                    stack[parentIdx].hashBytes = min(YAMLProcessingPreflight.maximumKeyBytes + 1, stack[parentIdx].hashBytes + completedHashBytes)
                }
            }
        }
    }

    private static func compareScalarNodes(
        _ lhs: Int32,
        _ rhs: Int32,
        nodes: [NodeKind],
        arena: [UInt8]
    ) -> Bool {
        guard case let .scalar(lOff, lLen, _) = nodes[Int(lhs)],
              case let .scalar(rOff, rLen, _) = nodes[Int(rhs)] else {
            return lhs < rhs
        }
        let minLen = min(lLen, rLen)
        var i = 0
        while i < minLen {
            let a = arena[lOff + i]
            let b = arena[rOff + i]
            if a >= 0x80 || b >= 0x80 {
                let ls = String(decoding: arena[lOff..<(lOff + lLen)], as: UTF8.self)
                let rs = String(decoding: arena[rOff..<(rOff + rLen)], as: UTF8.self)
                return ls < rs
            }
            if a != b { return a < b }
            i += 1
        }
        return lLen < rLen
    }

    private static func emitTree(
        root: Int32,
        nodes: [NodeKind],
        arena: [UInt8],
        seqChildren: [Int32],
        mapPairs: inout [Pair],
        indent: Int,
        sortKeys: Bool,
        estimatedBytes: Int
    ) throws -> Outcome {
        var emitter = yaml_emitter_t()
        guard yaml_emitter_initialize(&emitter) != 0 else {
            return .fallback
        }
        defer { yaml_emitter_delete(&emitter) }

        let writer = OutputWriter(capacity: estimatedBytes, limit: StructuredTextExecution.outputByteLimit)
        defer { withExtendedLifetime(writer) {} }

        yaml_emitter_set_output(&emitter, { context, buffer, size in
            guard let context, let buffer else { return 0 }
            return Unmanaged<OutputWriter>.fromOpaque(context).takeUnretainedValue()
                .write(buffer, size: size)
        }, Unmanaged.passUnretained(writer).toOpaque())

        yaml_emitter_set_indent(&emitter, Int32(indent))
        yaml_emitter_set_width(&emitter, 0)
        yaml_emitter_set_unicode(&emitter, 0)
        yaml_emitter_set_break(&emitter, YAML_LN_BREAK)

        func emitEvent(_ event: inout yaml_event_t) throws -> Bool {
            if yaml_emitter_emit(&emitter, &event) == 1 {
                return true
            }
            if let failure = writer.failure { throw failure }
            return false
        }

        var event = yaml_event_t()
        yaml_stream_start_event_initialize(&event, YAML_UTF8_ENCODING)
        guard try emitEvent(&event) else { return .fallback }

        yaml_document_start_event_initialize(&event, nil, nil, nil, 1)
        guard try emitEvent(&event) else { return .fallback }

        var emitSteps = 0

        func emitNode(_ nodeIdx: Int32) throws -> Bool {
            try StructuredTextExecution.checkpoint(emitSteps)
            emitSteps &+= 1
            switch nodes[Int(nodeIdx)] {
            case let .scalar(offset, length, style):
                var ev = yaml_event_t()
                let ok: Int32 = arena.withUnsafeBufferPointer { buf in
                    let base = buf.baseAddress?.advanced(by: offset)
                    var emptyByte: UInt8 = 0
                    if let base, length > 0 {
                        return yaml_scalar_event_initialize(
                            &ev,
                            nil,
                            nil,
                            UnsafeMutablePointer(mutating: base),
                            Int32(length),
                            1,
                            1,
                            style
                        )
                    } else {
                        return yaml_scalar_event_initialize(
                            &ev,
                            nil,
                            nil,
                            &emptyByte,
                            0,
                            1,
                            1,
                            style
                        )
                    }
                }
                guard ok != 0 else { return false }
                return try emitEvent(&ev)

            case let .sequence(childStart, childCount, _):
                var ev = yaml_event_t()
                yaml_sequence_start_event_initialize(&ev, nil, nil, 1, YAML_ANY_SEQUENCE_STYLE)
                guard try emitEvent(&ev) else { return false }
                let end = childStart + childCount
                var i = childStart
                while i < end {
                    guard try emitNode(seqChildren[i]) else { return false }
                    i += 1
                }
                yaml_sequence_end_event_initialize(&ev)
                return try emitEvent(&ev)

            case let .mapping(pairStart, pairCount, _):
                if sortKeys && pairCount > 1 {
                    let end = pairStart + pairCount
                    mapPairs[pairStart..<end].sort { a, b in
                        compareScalarNodes(a.key, b.key, nodes: nodes, arena: arena)
                    }
                }
                var ev = yaml_event_t()
                yaml_mapping_start_event_initialize(&ev, nil, nil, 1, YAML_ANY_MAPPING_STYLE)
                guard try emitEvent(&ev) else { return false }
                let end = pairStart + pairCount
                var i = pairStart
                while i < end {
                    let pair = mapPairs[i]
                    guard try emitNode(pair.key) else { return false }
                    guard try emitNode(pair.value) else { return false }
                    i += 1
                }
                yaml_mapping_end_event_initialize(&ev)
                return try emitEvent(&ev)
            }
        }

        guard try emitNode(root) else { return .fallback }

        yaml_document_end_event_initialize(&event, 1)
        guard try emitEvent(&event) else { return .fallback }

        yaml_stream_end_event_initialize(&event)
        guard try emitEvent(&event) else { return .fallback }

        if let failure = writer.failure { throw failure }
        try StructuredTextExecution.checkCancellation()

        var end = writer.bytes.count
        while end > 0 && writer.bytes[end - 1] == 0x0A {
            end -= 1
        }
        return .formatted(String(decoding: writer.bytes[0..<end], as: UTF8.self))
    }
}
