import Foundation
// Yams exposes only recursive composition publicly. Its existing CYaml module
// supplies the public libyaml event API needed to bound work before composition.
internal import CYaml

/// Uses the same libyaml event grammar as Yams, before Yams recursively composes
/// nodes. It neither guesses YAML structure from indentation nor expands aliases.
enum YAMLProcessingPreflight {
    static let maximumDepth = 64
    static let maximumKeyNodes = 1_000_000
    @TaskLocal static var maximumKeyBytes = StructuredTextExecution.maximumOutputBytes

    struct Summary {
        var hasAliases = false
        var hasAnchors = false
        var outputUpperBound = 0
    }

    private struct Shape {
        var height = 0
        var nodes = 1
        var hashBytes = 0
    }

    private struct Frame {
        let anchor: String?
        let mapping: Bool
        var children = 0
        var shape = Shape(height: 1)
    }

    static func inspect(_ input: String, indent: Int = 2, constructsValues: Bool = false) throws -> Summary {
        try StructuredTextExecution.validateInput(input, format: "YAML")
        var mutableInput = input
        return try mutableInput.withUTF8 { inputBytes in
            var parser = yaml_parser_t()
            guard yaml_parser_initialize(&parser) != 0 else {
                throw StructuredTextResourceError(format: "YAML", reason: "解析资源不足")
            }
            defer { yaml_parser_delete(&parser) }
            var summary = Summary()
            var stack: [Frame] = []
            var anchors: [String: Shape] = [:]
            var mappingKeyNodes = 0
            var mappingKeyBytes = 0
            var expandedTagBytes = 0
            let clampedIndent = max(2, min(indent, 9))
            // Token contents, tags and directives are bounded by the source. Each
            // event adds structural punctuation/indent; scalars add escaped bytes.
            summary.outputUpperBound = inputBytes.count
            let reader = InputReader(base: inputBytes.baseAddress, count: inputBytes.count)
            defer { withExtendedLifetime(reader) {} }
            yaml_parser_set_input(&parser, { context, buffer, size, count in
                guard let context, let buffer, let count else { return 0 }
                return Unmanaged<InputReader>.fromOpaque(context).takeUnretainedValue()
                    .read(into: buffer, capacity: size, count: count)
            }, Unmanaged.passUnretained(reader).toOpaque())

            var eventCount = 0
            while true {
                try StructuredTextExecution.checkpoint(eventCount)
                eventCount += 1
                var event = yaml_event_t()
                guard yaml_parser_parse(&parser, &event) != 0 else {
                    if let interruption = reader.interruption { throw interruption }
                    // Let Yams translate malformed syntax using the existing
                    // error/mark/context contract. No unsafe tree was built here.
                    return summary
                }
                defer { yaml_event_delete(&event) }
                var completed: Shape?
                var anchor: String?
                switch event.type {
                case YAML_DOCUMENT_START_EVENT:
                    anchors.removeAll(keepingCapacity: true)
                    summary.outputUpperBound += 16
                case YAML_MAPPING_START_EVENT, YAML_SEQUENCE_START_EVENT:
                    guard stack.count < maximumDepth else { throw depthError() }
                    anchor = string(event.type == YAML_MAPPING_START_EVENT
                        ? event.data.mapping_start.anchor : event.data.sequence_start.anchor)
                    let tag = event.type == YAML_MAPPING_START_EVENT
                        ? event.data.mapping_start.tag : event.data.sequence_start.tag
                    let tagBytes = hashTagBytes(tag)
                    expandedTagBytes += tagBytes
                    summary.outputUpperBound += tagBytes
                    stack.append(Frame(anchor: anchor, mapping: event.type == YAML_MAPPING_START_EVENT,
                        shape: Shape(height: 1, hashBytes: tagBytes)))
                case YAML_MAPPING_END_EVENT, YAML_SEQUENCE_END_EVENT:
                    guard let frame = stack.popLast() else { continue }
                    completed = frame.shape
                    anchor = frame.anchor
                case YAML_ALIAS_EVENT:
                    summary.hasAliases = true
                    completed = string(event.data.alias.anchor).flatMap { anchors[$0] } ?? Shape()
                case YAML_SCALAR_EVENT:
                    let tagBytes = hashTagBytes(event.data.scalar.tag)
                    expandedTagBytes += tagBytes
                    summary.outputUpperBound += tagBytes
                    let scalarLen = event.data.scalar.length
                    completed = Shape(hashBytes: scalarLen + tagBytes)
                    anchor = string(event.data.scalar.anchor)
                    // 直接在 libyaml UTF-8 缓冲上核算输出上界，避免为每个标量分配 Swift String。
                    if scalarLen > 0, let ptr = event.data.scalar.value {
                        let newlineCharge = 2 + (stack.count + 1) * clampedIndent
                        summary.outputUpperBound += try scalarOutputUpperBound(
                            bytes: UnsafeBufferPointer(start: ptr, count: scalarLen),
                            newlineCharge: newlineCharge
                        )
                    }
                case YAML_STREAM_END_EVENT:
                    try StructuredTextExecution.checkCancellation()
                    return summary
                default:
                    break
                }
                if anchor != nil { summary.hasAnchors = true }
                guard expandedTagBytes <= StructuredTextExecution.maximumOutputBytes else {
                    throw StructuredTextResourceError(format: "YAML", reason: "标签展开成本超过处理容量上限")
                }
                summary.outputUpperBound += 16 + (stack.count + 1) * clampedIndent
                if let completed {
                    // Node-only consumers retain shared value aliases. Yams.load
                    // constructs Any recursively, so its entire expanded tree
                    // (including ignored x- fields) needs a separate cost gate.
                    if constructsValues {
                        guard completed.nodes <= maximumKeyNodes,
                              completed.hashBytes <= maximumKeyBytes else {
                            throw StructuredTextResourceError(format: "YAML", reason: "值展开成本超过处理容量上限")
                        }
                    }
                    guard completed.height + stack.count <= maximumDepth else { throw depthError() }
                    if let anchor { anchors[anchor] = completed }
                    if !stack.isEmpty {
                        let index = stack.count - 1
                        // Yams hashes mapping keys recursively for duplicate-key
                        // validation. Shared aliases in values are not expanded
                        // and must not be rejected merely for large reuse counts.
                        if stack[index].mapping, stack[index].children.isMultiple(of: 2) {
                            guard completed.nodes <= maximumKeyNodes - mappingKeyNodes,
                                  completed.hashBytes <= maximumKeyBytes - mappingKeyBytes else {
                                throw StructuredTextResourceError(format: "YAML", reason: "映射键累计解析成本超过处理容量上限")
                            }
                            mappingKeyNodes += completed.nodes
                            mappingKeyBytes += completed.hashBytes
                        }
                        stack[index].children += 1
                        stack[index].shape.height = max(stack[index].shape.height, completed.height + 1)
                        stack[index].shape.nodes = min(maximumKeyNodes + 1, stack[index].shape.nodes + completed.nodes)
                        stack[index].shape.hashBytes = min(maximumKeyBytes + 1,
                            stack[index].shape.hashBytes + completed.hashBytes)
                    }
                }
            }
        }
    }

    private static func scalarOutputUpperBound(
        bytes: UnsafeBufferPointer<UInt8>,
        newlineCharge: Int
    ) throws -> Int {
        let count = bytes.count
        var i = 0
        var scalarOffset = 0
        var total = 0
        while i < count {
            try StructuredTextExecution.checkpoint(scalarOffset)
            scalarOffset += 1
            let b0 = bytes[i]
            if b0 < 0x80 {
                if b0 >= 0x20 && b0 <= 0x7E {
                    total += (b0 == 0x5C || b0 == 0x22) ? 2 : 1
                } else if b0 == 0x0A || b0 == 0x0D {
                    total += newlineCharge
                } else {
                    total += 4
                }
                i += 1
            } else if b0 >= 0xC2 && b0 <= 0xDF, i + 1 < count, (bytes[i + 1] & 0xC0) == 0x80 {
                total += (b0 <= 0xC3) ? 4 : 6
                i += 2
            } else if b0 >= 0xE0 && b0 <= 0xEF, i + 2 < count {
                let b1 = bytes[i + 1], b2 = bytes[i + 2]
                let valid = (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80
                    && !(b0 == 0xE0 && b1 < 0xA0)
                    && !(b0 == 0xED && b1 >= 0xA0)
                if valid {
                    total += 6
                    i += 3
                } else {
                    total += 6
                    i += 1
                }
            } else if b0 >= 0xF0 && b0 <= 0xF4, i + 3 < count {
                let b1 = bytes[i + 1], b2 = bytes[i + 2], b3 = bytes[i + 3]
                let valid = (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80
                    && !(b0 == 0xF0 && b1 < 0x90)
                    && !(b0 == 0xF4 && b1 >= 0x90)
                if valid {
                    total += 10
                    i += 4
                } else {
                    total += 6
                    i += 1
                }
            } else {
                // 非法 UTF-8 字节经解码替换为 U+FFFD，按 0xFFFF 内 6 字节计。
                total += 6
                i += 1
            }
        }
        return total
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

    private static func hashTagBytes(_ tag: UnsafePointer<UInt8>?) -> Int {
        guard let tag else { return 32 } // longest built-in resolved tag fits
        return max(32, Int(strlen(UnsafeRawPointer(tag).assumingMemoryBound(to: CChar.self))))
    }

    private static func string(_ value: UnsafePointer<UInt8>?) -> String? {
        value.map { String(cString: $0) }
    }

    private static func depthError() -> StructuredTextResourceError {
        StructuredTextResourceError(format: "YAML", reason: "嵌套或别名引用深度超过 64 层处理上限")
    }
}
