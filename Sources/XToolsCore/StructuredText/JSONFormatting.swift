import Foundation

public enum JSONFormatting {
    public struct FormattingResult: Equatable {
        public let text: String
        public let warning: String?
        public let duplicateKeys: [String]
        public let exactTextIdentity: ExactUTF8Identity

        public init(
            text: String,
            warning: String? = nil,
            duplicateKeys: [String] = [],
            exactTextIdentity: ExactUTF8Identity? = nil
        ) {
            self.text = text
            self.warning = warning
            self.duplicateKeys = duplicateKeys
            self.exactTextIdentity = exactTextIdentity ?? ExactUTF8Identity(text)
        }
    }

    public enum FormattingError: Error, LocalizedError, Equatable {
        case invalidJSON(FormatDiagnostic)
        case resourceLimit(FormatDiagnostic)

        public var errorDescription: String? {
            diagnostic.workspaceMessage
        }

        public var diagnostic: FormatDiagnostic {
            switch self {
            case .invalidJSON(let diagnostic), .resourceLimit(let diagnostic):
                return diagnostic
            }
        }
    }

    public static func format(_ text: String, sortKeys: Bool, sortArrays: Bool = false, indentWidth: Int) throws -> String {
        try formatResult(text, sortKeys: sortKeys, sortArrays: sortArrays, indentWidth: indentWidth).text
    }

    public static func minify(_ text: String) throws -> String {
        try minifyResult(text).text
    }

    static func isValidSample(_ text: String, maximumDepth: Int) -> Bool {
        isValidJSON(text, maximumDepth: maximumDepth)
    }

    package static func isValidJSON(_ text: String, maximumDepth: Int = 32) -> Bool {
        guard text.utf8.count <= StructuredTextExecution.maximumInputBytes else {
            return false
        }
        return RustCoreBridge.jsonValidate(text, maxDepth: maximumDepth)
    }

    private static func rustFormatResult(
        _ text: String,
        sortKeys: Bool,
        sortArrays: Bool,
        indentWidth: Int,
        compact: Bool
    ) throws -> FormattingResult? {
        let res = RustCoreBridge.jsonFormat(
            text,
            indent: indentWidth,
            sortKeys: sortKeys,
            sortArrays: sortArrays,
            compact: compact
        )
        if res.code == -1 {
            throw CancellationError()
        }
        guard res.code == 0 else {
            return nil
        }
        let data = res.payload
        guard data.count >= 8 else { return nil }
        return try data.withUnsafeBytes { raw -> FormattingResult? in
            var off = 0
            guard off + 4 <= raw.count else { return nil }
            let dupCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            off += 4
            var dups: [String] = []
            dups.reserveCapacity(dupCount)
            for _ in 0..<dupCount {
                guard off + 4 <= raw.count else { return nil }
                let dLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                off += 4
                guard off + dLen <= raw.count else { return nil }
                let bytes = UnsafeBufferPointer(
                    start: raw.baseAddress!.advanced(by: off).assumingMemoryBound(to: UInt8.self),
                    count: dLen
                )
                dups.append(String(decoding: bytes, as: UTF8.self))
                off += dLen
            }
            guard off + 4 <= raw.count else { return nil }
            let outLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            off += 4
            guard off + outLen <= raw.count else { return nil }
            guard outLen <= StructuredTextExecution.outputByteLimit else {
                throw StructuredTextResourceError(format: "JSON", reason: "格式化结果超过处理容量上限")
            }
            let outBytes = UnsafeBufferPointer(
                start: raw.baseAddress!.advanced(by: off).assumingMemoryBound(to: UInt8.self),
                count: outLen
            )
            let rendered = String(decoding: outBytes, as: UTF8.self)
            let uniqueDups = uniqueDuplicateKeys(dups)
            return FormattingResult(
                text: rendered,
                warning: duplicateKeyWarning(from: uniqueDups),
                duplicateKeys: uniqueDups,
                exactTextIdentity: ExactUTF8Identity(rendered)
            )
        }
    }

    public static func formatResult(_ text: String, sortKeys: Bool, sortArrays: Bool = false, indentWidth: Int) throws -> FormattingResult {
        try formatResult(
            text,
            sortKeys: sortKeys,
            sortArrays: sortArrays,
            indentWidth: indentWidth,
            parserDidStart: nil
        )
    }

    static func formatResult(
        _ text: String,
        sortKeys: Bool,
        sortArrays: Bool = false,
        indentWidth: Int,
        parserDidStart: (@Sendable () -> Void)?
    ) throws -> FormattingResult {
        try StructuredTextExecution.validateInput(text, format: "JSON")
        let normalizedIndent = max(0, indentWidth)
        try StructuredTextExecution.validateIndent(normalizedIndent, format: "JSON")
        parserDidStart?()
        try StructuredTextExecution.checkCancellation()
        if let rustResult = try rustFormatResult(
            text,
            sortKeys: sortKeys,
            sortArrays: sortArrays,
            indentWidth: normalizedIndent,
            compact: false
        ) {
            try StructuredTextExecution.checkCancellation()
            return rustResult
        }
        // Fallback to OrderedJSONParser on syntax error for rich Chinese diagnostic reporting
        var parser = OrderedJSONParser(text)
        let document = try parser.parse()
        let duplicateKeys = uniqueDuplicateKeys(document.duplicateKeys)
        let rendered = try render(
            document.value,
            sortKeys: sortKeys,
            sortArrays: sortArrays,
            indentWidth: normalizedIndent,
            level: 0
        )
        return FormattingResult(
            text: rendered,
            warning: duplicateKeyWarning(from: duplicateKeys),
            duplicateKeys: duplicateKeys,
            exactTextIdentity: ExactUTF8Identity(rendered)
        )
    }

    public static func minifyResult(_ text: String, sortKeys: Bool = false, sortArrays: Bool = false) throws -> FormattingResult {
        try StructuredTextExecution.validateInput(text, format: "JSON")
        try StructuredTextExecution.checkCancellation()
        if !sortKeys && !sortArrays,
           let fast = try FastJSONStreamingFormatter.format(text, indentWidth: 0, compact: true) {
            return fast
        }
        if let rustResult = try rustFormatResult(
            text,
            sortKeys: sortKeys,
            sortArrays: sortArrays,
            indentWidth: 0,
            compact: true
        ) {
            try StructuredTextExecution.checkCancellation()
            return rustResult
        }
        let document = try parseOrderedJSON(text, parserDidStart: nil)
        let duplicateKeys = uniqueDuplicateKeys(document.duplicateKeys)
        let rendered = try renderCompact(document.value, sortKeys: sortKeys, sortArrays: sortArrays)
        return FormattingResult(
            text: rendered,
            warning: duplicateKeyWarning(from: duplicateKeys),
            duplicateKeys: duplicateKeys,
            exactTextIdentity: ExactUTF8Identity(rendered)
        )
    }

    public static func escapeJSONChecked(_ string: String) throws -> String {
        try StructuredTextExecution.checkCancellation()
        var output = StructuredTextOutput(format: "JSON")
        try appendEscaped(string, to: &output)
        return output.text
    }

    public static func unescapeJSONChecked(_ string: String) throws -> String {
        try StructuredTextExecution.validateInput(string, format: "JSON")
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.utf8.count >= 2,
           let decoded = try FastJSONStreamingFormatter.decodeJSONStringLiteral(trimmed, alreadyQuoted: true) {
            return decoded
        }
        if let decoded = try FastJSONStreamingFormatter.decodeJSONStringLiteral(trimmed, alreadyQuoted: false) {
            return decoded
        }
        if !isValidJSON(string, maximumDepth: 512) {
            var result = ""
            result.reserveCapacity(trimmed.utf8.count)
            var iterator = trimmed.makeIterator()
            var offset = 0
            while let char = iterator.next() {
                try StructuredTextExecution.checkpoint(offset)
                offset += 1
                if char == "\\" {
                    if let next = iterator.next() {
                        switch next {
                        case "\"": result.append("\"")
                        case "n": result.append("\n")
                        case "r": result.append("\r")
                        case "t": result.append("\t")
                        case "/": result.append("/")
                        case "\\": result.append("\\")
                        default:
                            result.append(char)
                            result.append(next)
                        }
                    } else {
                        result.append(char)
                    }
                } else {
                    result.append(char)
                }
            }
            return result
        }
        return string
    }

    private static func parseOrderedJSON(
        _ text: String,
        parserDidStart: (@Sendable () -> Void)?
    ) throws -> OrderedJSONDocument {
        try StructuredTextExecution.validateInput(text, format: "JSON")
        parserDidStart?()
        try StructuredTextExecution.checkCancellation()
        var parser = OrderedJSONParser(text)
        return try parser.parse()
    }

    private static func duplicateKeyWarning(from keys: [String]) -> String? {
        guard !keys.isEmpty else {
            return nil
        }

        return "JSON 含重复 key。"
    }

    private static func uniqueDuplicateKeys(_ keys: [String]) -> [String] {
        var identities = Set<ExactUTF8Identity>()
        return keys.filter { key in
            identities.insert(ExactUTF8Identity(key)).inserted
        }
    }

    private static func render(
        _ value: OrderedJSONValue,
        sortKeys: Bool,
        sortArrays: Bool,
        indentWidth: Int,
        level: Int
    ) throws -> String {
        try StructuredTextExecution.validateIndent(indentWidth, format: "JSON")
        let normalizedValue = sortArrays
            ? try canonicalizeForArraySorting(value, sortKeys: sortKeys).value
            : value
        var output = StructuredTextOutput(format: "JSON")
        try append(normalizedValue, to: &output, sortKeys: sortArrays ? false : sortKeys, sortArrays: false,
                   indentWidth: indentWidth, level: level, compact: false)
        return output.text
    }

    private static func canonicalizeForArraySorting(
        _ value: OrderedJSONValue,
        sortKeys: Bool
    ) throws -> (value: OrderedJSONValue, compactKey: String) {
        try StructuredTextExecution.checkCancellation()
        switch value {
        case .object(let pairs):
            let orderedPairs = try orderedObjectPairs(pairs, sortKeys: sortKeys)
            var canonicalPairs: [(key: String, value: OrderedJSONValue)] = []
            canonicalPairs.reserveCapacity(orderedPairs.count)
            var compact = StructuredTextOutput(format: "JSON")
            try compact.append("{")
            for (index, pair) in orderedPairs.enumerated() {
                if index > 0 { try compact.append(",") }
                try appendEscaped(pair.key, to: &compact)
                try compact.append(":")
                let child = try canonicalizeForArraySorting(pair.value, sortKeys: sortKeys)
                canonicalPairs.append((key: pair.key, value: child.value))
                try compact.append(child.compactKey)
            }
            try compact.append("}")
            return (.object(canonicalPairs), compact.text)

        case .array(let values):
            var entries: [(offset: Int, value: OrderedJSONValue, compactKey: String, identity: ExactUTF8Identity)] = []
            entries.reserveCapacity(values.count)
            for (offset, item) in values.enumerated() {
                let child = try canonicalizeForArraySorting(item, sortKeys: sortKeys)
                entries.append((offset: offset, value: child.value, compactKey: child.compactKey, identity: ExactUTF8Identity(child.compactKey)))
            }
            if entries.count > 1 {
                try entries.sort { left, right in
                    try StructuredTextExecution.checkCancellation()
                    if left.identity == right.identity {
                        return left.offset < right.offset
                    }
                    return left.identity < right.identity
                }
            }
            var sortedValues: [OrderedJSONValue] = []
            sortedValues.reserveCapacity(entries.count)
            var compact = StructuredTextOutput(format: "JSON")
            try compact.append("[")
            for (index, entry) in entries.enumerated() {
                if index > 0 { try compact.append(",") }
                sortedValues.append(entry.value)
                try compact.append(entry.compactKey)
            }
            try compact.append("]")
            return (.array(sortedValues), compact.text)

        case .string(let string):
            var compact = StructuredTextOutput(format: "JSON")
            try appendEscaped(string, to: &compact)
            return (value, compact.text)
        case .number(let number):
            return (value, number)
        case .bool(let flag):
            return (value, flag ? "true" : "false")
        case .null:
            return (value, "null")
        }
    }

    private static func renderCompact(_ value: OrderedJSONValue, sortKeys: Bool, sortArrays: Bool) throws -> String {
        var output = StructuredTextOutput(format: "JSON")
        try append(value, to: &output, sortKeys: sortKeys, sortArrays: sortArrays,
                   indentWidth: 0, level: 0, compact: true)
        return output.text
    }

    private static func append(
        _ value: OrderedJSONValue, to output: inout StructuredTextOutput,
        sortKeys: Bool, sortArrays: Bool, indentWidth: Int, level: Int, compact: Bool
    ) throws {
        try StructuredTextExecution.checkCancellation()
        switch value {
        case .object(let pairs):
            let ordered = try orderedObjectPairs(pairs, sortKeys: sortKeys)
            try output.append("{")
            for (index, pair) in ordered.enumerated() {
                if index > 0 { try output.append(",") }
                if !compact {
                    try output.append("\n")
                    try output.spaces((level + 1) * indentWidth)
                }
                try appendEscaped(pair.key, to: &output)
                try output.append(compact ? ":" : ": ")
                try append(pair.value, to: &output, sortKeys: sortKeys, sortArrays: sortArrays,
                           indentWidth: indentWidth, level: level + 1, compact: compact)
            }
            if !compact, !pairs.isEmpty {
                try output.append("\n")
                try output.spaces(level * indentWidth)
            }
            try output.append("}")
        case .array(let values):
            if compact, sortArrays, values.count > 1 {
                let entries = try orderedArrayEntries(values, sortKeys: sortKeys, sortArrays: sortArrays)
                try output.append("[")
                for (index, entry) in entries.enumerated() {
                    if index > 0 { try output.append(",") }
                    try output.append(entry.compactText)
                }
                try output.append("]")
                return
            }
            let ordered = try orderedArrayValues(values, sortKeys: sortKeys, sortArrays: sortArrays)
            try output.append("[")
            for (index, item) in ordered.enumerated() {
                if index > 0 { try output.append(",") }
                if !compact {
                    try output.append("\n")
                    try output.spaces((level + 1) * indentWidth)
                }
                try append(item, to: &output, sortKeys: sortKeys, sortArrays: sortArrays,
                           indentWidth: indentWidth, level: level + 1, compact: compact)
            }
            if !compact, !values.isEmpty {
                try output.append("\n")
                try output.spaces(level * indentWidth)
            }
            try output.append("]")
        case .string(let string): try appendEscaped(string, to: &output)
        case .number(let number): try output.append(number)
        case .bool(let value): try output.append(value ? "true" : "false")
        case .null: try output.append("null")
        }
    }

    private static func appendEscaped(_ string: String, to output: inout StructuredTextOutput) throws {
        let needsEscape: Bool = string.utf8.withContiguousStorageIfAvailable { bytes in
            for b in bytes where b == 0x22 || b == 0x5C || b < 0x20 {
                return true
            }
            return false
        } ?? string.utf8.contains { $0 == 0x22 || $0 == 0x5C || $0 < 0x20 }

        if !needsEscape {
            try output.append("\"")
            if !string.isEmpty { try output.append(string) }
            try output.append("\"")
            return
        }

        try output.append("\"")
        var chunk = ""
        for (offset, scalar) in string.unicodeScalars.enumerated() {
            if offset & 1023 == 0 {
                if !chunk.isEmpty {
                    try output.append(chunk)
                    chunk = ""
                }
            }
            appendEscapedScalar(scalar, to: &chunk)
        }
        if !chunk.isEmpty { try output.append(chunk) }
        try output.append("\"")
    }

    private static func appendEscapedScalar(_ scalar: Unicode.Scalar, to string: inout String) {
        switch scalar {
        case "\"": string += "\\\""
        case "\\": string += "\\\\"
        case "\u{08}": string += "\\b"
        case "\u{0C}": string += "\\f"
        case "\n": string += "\\n"
        case "\r": string += "\\r"
        case "\t": string += "\\t"
        case let scalar where scalar.value < 0x20:
            string += String(format: "\\u%04X", scalar.value)
        default: string.unicodeScalars.append(scalar)
        }
    }

    private static func orderedObjectPairs(
        _ pairs: [(key: String, value: OrderedJSONValue)],
        sortKeys: Bool
    ) throws -> [(key: String, value: OrderedJSONValue)] {
        guard sortKeys else {
            return pairs
        }

        return try pairs.enumerated()
            .map { offset, pair in
                (offset: offset, pair: pair, identity: ExactUTF8Identity(pair.key))
            }
            .sorted { left, right in
                try StructuredTextExecution.checkCancellation()
                if left.identity == right.identity {
                    return left.offset < right.offset
                }
                return left.identity < right.identity
            }
            .map(\.pair)
    }

    private static func orderedArrayValues(
        _ values: [OrderedJSONValue],
        sortKeys: Bool,
        sortArrays: Bool
    ) throws -> [OrderedJSONValue] {
        guard sortArrays, values.count > 1 else {
            return values
        }

        return try orderedArrayEntries(values, sortKeys: sortKeys, sortArrays: sortArrays)
            .map(\.value)
    }

    private static func orderedArrayEntries(
        _ values: [OrderedJSONValue],
        sortKeys: Bool,
        sortArrays: Bool
    ) throws -> [(value: OrderedJSONValue, compactText: String)] {
        return try values.enumerated()
            .map { offset, value in
                let compact = try renderCompact(value, sortKeys: sortKeys, sortArrays: sortArrays)
                return (
                    offset: offset,
                    value: value,
                    compactText: compact,
                    identity: ExactUTF8Identity(compact)
                )
            }
            .sorted { left, right in
                try StructuredTextExecution.checkCancellation()
                if left.identity == right.identity {
                    return left.offset < right.offset
                }
                return left.identity < right.identity
            }
            .map { (value: $0.value, compactText: $0.compactText) }
    }
}

private struct FastJSONValidator {
    let bytes: UnsafeBufferPointer<UInt8>
    let count: Int
    let maximumDepth: Int
    var index = 0
    var depth = 0

    init(bytes: UnsafeBufferPointer<UInt8>, maximumDepth: Int) {
        self.bytes = bytes
        self.count = bytes.count
        self.maximumDepth = maximumDepth
    }

    mutating func validate() -> Bool {
        skipWhitespace()
        guard parseValue() else { return false }
        skipWhitespace()
        return index == count
    }

    @inline(__always)
    private mutating func skipWhitespace() {
        while index < count {
            let b = bytes[index]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                index += 1
            } else {
                break
            }
        }
    }

    private mutating func parseValue() -> Bool {
        skipWhitespace()
        guard index < count else { return false }
        switch bytes[index] {
        case 0x7B:
            depth += 1
            guard depth <= maximumDepth else { return false }
            let ok = parseObject()
            depth -= 1
            return ok
        case 0x5B:
            depth += 1
            guard depth <= maximumDepth else { return false }
            let ok = parseArray()
            depth -= 1
            return ok
        case 0x22:
            return parseString()
        case 0x74:
            guard index + 4 <= count,
                  bytes[index + 1] == 0x72,
                  bytes[index + 2] == 0x75,
                  bytes[index + 3] == 0x65 else { return false }
            index += 4
            return true
        case 0x66:
            guard index + 5 <= count,
                  bytes[index + 1] == 0x61,
                  bytes[index + 2] == 0x6C,
                  bytes[index + 3] == 0x73,
                  bytes[index + 4] == 0x65 else { return false }
            index += 5
            return true
        case 0x6E:
            guard index + 4 <= count,
                  bytes[index + 1] == 0x75,
                  bytes[index + 2] == 0x6C,
                  bytes[index + 3] == 0x6C else { return false }
            index += 4
            return true
        case 0x2D, 0x30...0x39:
            return parseNumber()
        default:
            return false
        }
    }

    private mutating func parseObject() -> Bool {
        index += 1
        skipWhitespace()
        if index < count && bytes[index] == 0x7D {
            index += 1
            return true
        }
        while true {
            guard index < count && bytes[index] == 0x22 else { return false }
            guard parseString() else { return false }
            skipWhitespace()
            guard index < count && bytes[index] == 0x3A else { return false }
            index += 1
            guard parseValue() else { return false }
            skipWhitespace()
            guard index < count else { return false }
            let b = bytes[index]
            if b == 0x7D {
                index += 1
                return true
            }
            guard b == 0x2C else { return false }
            index += 1
            skipWhitespace()
        }
    }

    private mutating func parseArray() -> Bool {
        index += 1
        skipWhitespace()
        if index < count && bytes[index] == 0x5D {
            index += 1
            return true
        }
        while true {
            guard parseValue() else { return false }
            skipWhitespace()
            guard index < count else { return false }
            let b = bytes[index]
            if b == 0x5D {
                index += 1
                return true
            }
            guard b == 0x2C else { return false }
            index += 1
        }
    }

    private mutating func parseString() -> Bool {
        index += 1
        while index < count {
            let b = bytes[index]
            if b == 0x22 {
                index += 1
                return true
            }
            if b == 0x5C {
                index += 1
                guard index < count else { return false }
                let esc = bytes[index]
                index += 1
                switch esc {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                    break
                case 0x75:
                    guard let unit = parseHex4() else { return false }
                    if (0xD800...0xDBFF).contains(unit) {
                        guard index + 2 <= count,
                              bytes[index] == 0x5C,
                              bytes[index + 1] == 0x75 else { return false }
                        index += 2
                        guard let low = parseHex4(), (0xDC00...0xDFFF).contains(low) else {
                            return false
                        }
                    } else if (0xDC00...0xDFFF).contains(unit) {
                        return false
                    }
                default:
                    return false
                }
                continue
            }
            if b < 0x20 { return false }
            index += 1
        }
        return false
    }

    @inline(__always)
    private mutating func parseHex4() -> UInt32? {
        guard index + 4 <= count else { return nil }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let b = bytes[index]
            let digit: UInt32
            if b >= 0x30 && b <= 0x39 {
                digit = UInt32(b - 0x30)
            } else if b >= 0x41 && b <= 0x46 {
                digit = UInt32(b - 0x41 + 10)
            } else if b >= 0x61 && b <= 0x66 {
                digit = UInt32(b - 0x61 + 10)
            } else {
                return nil
            }
            value = (value << 4) | digit
            index += 1
        }
        return value
    }

    private mutating func parseNumber() -> Bool {
        if index < count && bytes[index] == 0x2D {
            index += 1
        }
        guard index < count else { return false }
        let first = bytes[index]
        if first == 0x30 {
            index += 1
            if index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                return false
            }
        } else if first >= 0x31 && first <= 0x39 {
            index += 1
            while index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                index += 1
            }
        } else {
            return false
        }

        if index < count && bytes[index] == 0x2E {
            index += 1
            guard index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 else { return false }
            index += 1
            while index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                index += 1
            }
        }

        if index < count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
            index += 1
            if index < count && (bytes[index] == 0x2B || bytes[index] == 0x2D) {
                index += 1
            }
            guard index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 else { return false }
            index += 1
            while index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                index += 1
            }
        }

        return true
    }
}

private enum OrderedJSONValue {
    case object([(key: String, value: OrderedJSONValue)])
    case array([OrderedJSONValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null
}

private struct OrderedJSONDocument {
    let value: OrderedJSONValue
    let duplicateKeys: [String]
}

private enum JSONParseContext {
    case root
    case array
    case objectValue
}

private enum JSONNumberComponent {
    case integer
    case fraction
    case exponent
}

private enum JSONNumberIssue {
    case invalid
    case leadingZero
    case leadingPlusSign
    case hexLiteral
    case missingIntegerAfterMinus
    case nonASCIIDigit(JSONNumberComponent)
    case invalidTrailingCharacter(Unicode.Scalar)
    case missingFractionDigit
    case missingExponentDigit
}

private enum JSONStringIssue {
    case unterminated
    case unterminatedEscape
    case invalidEscape
    case invalidUnicodeEscape
    case missingLowSurrogate
    case invalidLowSurrogate
    case loneLowSurrogate
    case invalidUnicodeScalar
    case unescapedControlCharacter
}

private enum ContainerKind {
    case object
    case array
}

private struct OpenContainer {
    let kind: ContainerKind
    let startIndex: Int
    let key: String?
}

private enum JSONParseIssue {
    case trailingContent
    case unexpectedEnd
    case objectTrailingComma
    case objectRepeatedComma
    case objectKeyMustBeDoubleQuoted
    case objectNotClosed
    case arrayTrailingComma
    case arrayRepeatedComma
    case arrayNotClosed
    case singleQuotedString
    case commentNotAllowed
    case unsupportedLiteral(String)
    case missingColonAfterObjectKey
    case missingObjectValue
    case missingCommaOrClose
    case invalidNumber(JSONNumberIssue)
    case invalidString(JSONStringIssue)
    case incompleteLiteral(String)
    case unexpectedCharacter(Unicode.Scalar)
    case exceededMaxDepth
    case containerNotClosed(kind: ContainerKind, startIndex: Int, key: String?)
}

private struct OrderedJSONParser {
    private let text: String
    private let bytes: [UInt8]
    private var index: Int
    private var duplicateKeys: [String] = []
    private var openContainers: [OpenContainer] = []
    private var depth: Int = 0
    private let maximumDepth: Int

    init(_ text: String, maximumDepth: Int = 32) {
        self.text = text
        self.bytes = Array(text.utf8)
        self.index = 0
        self.maximumDepth = maximumDepth
    }

    mutating func parse() throws -> OrderedJSONDocument {
        try skipWhitespace()
        let value = try parseValue()
        try skipWhitespace()
        guard index == bytes.count else {
            throw error(.trailingContent)
        }
        return OrderedJSONDocument(value: value, duplicateKeys: duplicateKeys)
    }

    private mutating func parseValue() throws -> OrderedJSONValue {
        try skipWhitespace()
        return try parseValue(context: .root, currentKey: nil)
    }

    private mutating func parseValue(context: JSONParseContext, currentKey: String? = nil) throws -> OrderedJSONValue {
        try skipWhitespace()
        guard let b = peekByte() else {
            throw error(.unexpectedEnd)
        }

        switch b {
        case 0x7B:
            depth += 1
            defer { depth -= 1 }
            guard depth <= maximumDepth else {
                throw error(.exceededMaxDepth)
            }
            return try parseObject(currentKey: currentKey)
        case 0x5B:
            depth += 1
            defer { depth -= 1 }
            guard depth <= maximumDepth else {
                throw error(.exceededMaxDepth)
            }
            return try parseArray(currentKey: currentKey)
        case 0x22:
            return .string(try parseString())
        case 0x74:
            try consumeLiteral("true", bytes: (0x74, 0x72, 0x75, 0x65))
            return .bool(true)
        case 0x66:
            try consumeFalseLiteral()
            return .bool(false)
        case 0x6E:
            try consumeLiteral("null", bytes: (0x6E, 0x75, 0x6C, 0x6C))
            return .null
        case 0x2B:
            throw error(.invalidNumber(.leadingPlusSign))
        case 0x2D, 0x30...0x39:
            return .number(try parseNumber())
        case 0x27:
            throw error(.singleQuotedString)
        case 0x2F:
            if isCommentStart() {
                throw error(.commentNotAllowed)
            }
            throw error(.unexpectedCharacter(Unicode.Scalar(b)))
        case 0x4E:
            if startsASCII("NaN") {
                throw error(.unsupportedLiteral("NaN"))
            }
            throw error(.unexpectedCharacter(Unicode.Scalar(b)))
        case 0x49:
            if startsASCII("Infinity") {
                throw error(.unsupportedLiteral("Infinity"))
            }
            throw error(.unexpectedCharacter(Unicode.Scalar(b)))
        case 0x5D:
            throw error(context == .array ? .arrayNotClosed : .unexpectedCharacter(Unicode.Scalar(b)))
        case 0x7D:
            throw error(context == .objectValue ? .objectNotClosed : .unexpectedCharacter(Unicode.Scalar(b)))
        default:
            let scalar = peekScalar() ?? Unicode.Scalar(b)
            if b >= 0x80, isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.integer)))
            }
            throw error(.unexpectedCharacter(scalar))
        }
    }

    private mutating func parseObject(currentKey: String? = nil) throws -> OrderedJSONValue {
        let openIndex = index
        try consumeByte(0x7B)
        try skipWhitespace()

        openContainers.append(OpenContainer(kind: .object, startIndex: openIndex, key: currentKey))
        defer { openContainers.removeLast() }

        var pairs: [(key: String, value: OrderedJSONValue)] = []
        var seenKeys = Set<ExactUTF8Identity>()
        if try consumeByteIfPresent(0x7D) {
            return .object(pairs)
        }

        while true {
            try skipWhitespace()
            guard let next = peekByte() else {
                throw error(.containerNotClosed(kind: .object, startIndex: openIndex, key: currentKey))
            }
            guard next == 0x22 else {
                throw error(objectMemberStartIssue(for: peekScalar() ?? Unicode.Scalar(next), afterComma: false))
            }
            let key = try parseString()
            let keyIdentity = ExactUTF8Identity(key)
            if !seenKeys.insert(keyIdentity).inserted {
                duplicateKeys.append(key)
            }
            try skipWhitespace()
            guard try consumeByteIfPresent(0x3A) else {
                throw error(.missingColonAfterObjectKey)
            }
            try skipWhitespace()
            let afterColon = peekByte()
            if afterColon == nil || afterColon == 0x7D || afterColon == 0x2C {
                throw error(.missingObjectValue)
            }
            let value = try parseValue(context: .objectValue, currentKey: key)
            pairs.append((key, value))
            try skipWhitespace()

            if try consumeByteIfPresent(0x7D) {
                return .object(pairs)
            }
            guard try consumeByteIfPresent(0x2C) else {
                if peekByte() == nil {
                    throw error(.containerNotClosed(kind: .object, startIndex: openIndex, key: currentKey))
                }
                if isCommentStart() {
                    throw error(.commentNotAllowed)
                }
                throw error(.missingCommaOrClose)
            }

            try skipWhitespace()
            guard let nextMember = peekByte() else {
                throw error(.containerNotClosed(kind: .object, startIndex: openIndex, key: currentKey))
            }
            if nextMember == 0x7D {
                throw error(.objectTrailingComma)
            }
            if nextMember != 0x22 {
                throw error(objectMemberStartIssue(for: peekScalar() ?? Unicode.Scalar(nextMember), afterComma: true))
            }
        }
    }

    private mutating func parseArray(currentKey: String? = nil) throws -> OrderedJSONValue {
        let openIndex = index
        try consumeByte(0x5B)
        try skipWhitespace()

        openContainers.append(OpenContainer(kind: .array, startIndex: openIndex, key: currentKey))
        defer { openContainers.removeLast() }

        var values: [OrderedJSONValue] = []
        if try consumeByteIfPresent(0x5D) {
            return .array(values)
        }

        while true {
            values.append(try parseValue(context: .array, currentKey: currentKey))
            try skipWhitespace()

            if try consumeByteIfPresent(0x5D) {
                return .array(values)
            }
            guard try consumeByteIfPresent(0x2C) else {
                if peekByte() == nil {
                    throw error(.containerNotClosed(kind: .array, startIndex: openIndex, key: currentKey))
                }
                if isCommentStart() {
                    throw error(.commentNotAllowed)
                }
                throw error(.missingCommaOrClose)
            }

            try skipWhitespace()
            guard let nextValue = peekByte() else {
                throw error(.containerNotClosed(kind: .array, startIndex: openIndex, key: currentKey))
            }
            if nextValue == 0x5D {
                throw error(.arrayTrailingComma)
            }
            if nextValue == 0x2C {
                throw error(.arrayRepeatedComma)
            }
        }
    }

    private mutating func parseString() throws -> String {
        try consumeByte(0x22)
        var segmentStart = index
        var assembled: String?
        let count = bytes.count

        while index < count {
            try StructuredTextExecution.checkpoint(index)
            let b = bytes[index]
            if b == 0x22 {
                let end = index
                index += 1
                if var result = assembled.take() {
                    if end > segmentStart {
                        result += String(decoding: bytes[segmentStart..<end], as: UTF8.self)
                    }
                    return result
                }
                if end == segmentStart { return "" }
                return String(decoding: bytes[segmentStart..<end], as: UTF8.self)
            }
            if b == 0x5C {
                var result = assembled.take() ?? ""
                if index > segmentStart {
                    result += String(decoding: bytes[segmentStart..<index], as: UTF8.self)
                }
                index += 1
                try appendEscapedCharacter(into: &result)
                assembled = result
                segmentStart = index
                continue
            }
            if b < 0x20 {
                index += 1
                throw error(.invalidString(.unescapedControlCharacter))
            }
            index += 1
        }

        throw error(.invalidString(.unterminated))
    }

    private mutating func appendEscapedCharacter(into result: inout String) throws {
        guard index < bytes.count else {
            throw error(.invalidString(.unterminatedEscape))
        }
        try StructuredTextExecution.checkpoint(index)
        let escape = bytes[index]
        if escape >= 0x80 {
            _ = advanceScalar()
            throw error(.invalidString(.invalidEscape))
        }
        index += 1

        switch escape {
        case 0x22: result.append("\"")
        case 0x5C: result.append("\\")
        case 0x2F: result.append("/")
        case 0x62: result.append("\u{08}")
        case 0x66: result.append("\u{0C}")
        case 0x6E: result.append("\n")
        case 0x72: result.append("\r")
        case 0x74: result.append("\t")
        case 0x75:
            result.unicodeScalars.append(try parseUnicodeEscapeScalar())
        default:
            throw error(.invalidString(.invalidEscape))
        }
    }

    private mutating func parseUnicodeEscapeScalar() throws -> Unicode.Scalar {
        let first = try parseHexUnit()

        if (0xD800...0xDBFF).contains(first) {
            let savedIndex = index
            guard try consumeByteIfPresent(0x5C), try consumeByteIfPresent(0x75) else {
                index = savedIndex
                throw error(.invalidString(.missingLowSurrogate))
            }

            let second = try parseHexUnit()
            guard (0xDC00...0xDFFF).contains(second) else {
                throw error(.invalidString(.invalidLowSurrogate))
            }

            let scalarValue = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
            guard let scalar = UnicodeScalar(scalarValue) else {
                throw error(.invalidString(.invalidUnicodeScalar))
            }
            return scalar
        }

        if (0xDC00...0xDFFF).contains(first) {
            throw error(.invalidString(.loneLowSurrogate))
        }

        guard let scalar = UnicodeScalar(first) else {
            throw error(.invalidString(.invalidUnicodeEscape))
        }

        return scalar
    }

    private mutating func parseHexUnit() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            guard index < bytes.count else {
                throw error(.invalidString(.invalidUnicodeEscape))
            }
            let b = bytes[index]
            let nibble: Int
            if b >= 0x30 && b <= 0x39 {
                nibble = Int(b - 0x30)
            } else if b >= 0x61 && b <= 0x66 {
                nibble = Int(b - 0x61 + 10)
            } else if b >= 0x41 && b <= 0x46 {
                nibble = Int(b - 0x41 + 10)
            } else {
                throw error(.invalidString(.invalidUnicodeEscape))
            }
            try StructuredTextExecution.checkpoint(index)
            index += 1
            value = (value << 4) | nibble
        }
        return value
    }

    private mutating func parseNumber() throws -> String {
        let start = index
        let hasMinus = try consumeByteIfPresent(0x2D)

        guard let first = peekByte() else {
            throw error(hasMinus ? .invalidNumber(.missingIntegerAfterMinus) : .invalidNumber(.invalid))
        }

        if hasMinus, let literal = unsupportedLiteralPrefix() {
            throw error(.unsupportedLiteral("-\(literal)"))
        }

        if first == 0x30 {
            try advanceASCII()
            if let next = peekByte() {
                if Self.isASCIIDigit(next) {
                    throw error(.invalidNumber(.leadingZero))
                }
                if next == 0x78 || next == 0x58 {
                    throw error(.invalidNumber(.hexLiteral))
                }
                if next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                    throw error(.invalidNumber(.nonASCIIDigit(.integer)))
                }
            }
        } else if first >= 0x31 && first <= 0x39 {
            while let b = peekByte(), Self.isASCIIDigit(b) {
                try advanceASCII()
            }
            if let next = peekByte(), next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.integer)))
            }
        } else if first >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
            throw error(.invalidNumber(.nonASCIIDigit(.integer)))
        } else if hasMinus {
            throw error(.invalidNumber(.missingIntegerAfterMinus))
        } else {
            throw error(.invalidNumber(.invalid))
        }

        if try consumeByteIfPresent(0x2E) {
            if let next = peekByte(), next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.fraction)))
            }
            guard let b = peekByte(), Self.isASCIIDigit(b) else {
                throw error(.invalidNumber(.missingFractionDigit))
            }
            while let digit = peekByte(), Self.isASCIIDigit(digit) {
                try advanceASCII()
            }
            if let next = peekByte(), next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.fraction)))
            }
        }

        if let b = peekByte(), b == 0x65 || b == 0x45 {
            try advanceASCII()
            if let sign = peekByte(), sign == 0x2B || sign == 0x2D {
                try advanceASCII()
            }
            if let next = peekByte(), next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.exponent)))
            }
            guard let digit = peekByte(), Self.isASCIIDigit(digit) else {
                throw error(.invalidNumber(.missingExponentDigit))
            }
            while let d = peekByte(), Self.isASCIIDigit(d) {
                try advanceASCII()
            }
            if let next = peekByte(), next >= 0x80, let scalar = peekScalar(), isNonASCIIDecimalDigit(scalar) {
                throw error(.invalidNumber(.nonASCIIDigit(.exponent)))
            }
        }

        if let next = peekByte() {
            if next < 0x80 {
                if Self.isASCIINumberTrailingInvalid(next) {
                    throw error(.invalidNumber(.invalidTrailingCharacter(Unicode.Scalar(next))))
                }
            } else if let scalar = peekScalar(), isInvalidNumberTrailingCharacter(scalar) {
                throw error(.invalidNumber(.invalidTrailingCharacter(scalar)))
            }
        }

        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func consumeLiteral(_ name: String, bytes expected: (UInt8, UInt8, UInt8, UInt8)) throws {
        guard peekByte() == expected.0 else { throw error(.incompleteLiteral(name)) }
        try advanceASCII()
        guard peekByte() == expected.1 else { throw error(.incompleteLiteral(name)) }
        try advanceASCII()
        guard peekByte() == expected.2 else { throw error(.incompleteLiteral(name)) }
        try advanceASCII()
        guard peekByte() == expected.3 else { throw error(.incompleteLiteral(name)) }
        try advanceASCII()
    }

    private mutating func consumeFalseLiteral() throws {
        guard peekByte() == 0x66 else { throw error(.incompleteLiteral("false")) }
        try advanceASCII()
        guard peekByte() == 0x61 else { throw error(.incompleteLiteral("false")) }
        try advanceASCII()
        guard peekByte() == 0x6C else { throw error(.incompleteLiteral("false")) }
        try advanceASCII()
        guard peekByte() == 0x73 else { throw error(.incompleteLiteral("false")) }
        try advanceASCII()
        guard peekByte() == 0x65 else { throw error(.incompleteLiteral("false")) }
        try advanceASCII()
    }

    private mutating func skipWhitespace() throws {
        let count = bytes.count
        while index < count {
            let b = bytes[index]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                try StructuredTextExecution.checkpoint(index)
                index += 1
            } else {
                break
            }
        }
    }

    @inline(__always)
    private func peekByte() -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    @inline(__always)
    private mutating func advanceASCII() throws {
        try StructuredTextExecution.checkpoint(index)
        index += 1
    }

    private mutating func consumeByte(_ expected: UInt8) throws {
        guard peekByte() == expected else {
            switch expected {
            case 0x7B, 0x5B:
                throw error(.unexpectedCharacter(peekScalar() ?? Unicode.Scalar(expected)))
            case 0x22:
                throw error(.invalidString(.unterminated))
            default:
                throw error(.unexpectedCharacter(peekScalar() ?? Unicode.Scalar(expected)))
            }
        }
        try advanceASCII()
    }

    @inline(__always)
    private mutating func consumeByteIfPresent(_ expected: UInt8) throws -> Bool {
        guard index < bytes.count, bytes[index] == expected else {
            return false
        }
        try StructuredTextExecution.checkpoint(index)
        index += 1
        return true
    }

    private func peekScalar() -> Unicode.Scalar? {
        guard index < bytes.count else { return nil }
        return decodeScalar(at: index)?.scalar
    }

    private mutating func advanceScalar() -> Unicode.Scalar? {
        guard let decoded = decodeScalar(at: index) else { return nil }
        index += decoded.length
        return decoded.scalar
    }

    private func decodeScalar(at offset: Int) -> (scalar: Unicode.Scalar, length: Int)? {
        guard offset < bytes.count else { return nil }
        let b0 = bytes[offset]
        if b0 < 0x80 {
            return (Unicode.Scalar(b0), 1)
        }
        if (b0 & 0xE0) == 0xC0, offset + 1 < bytes.count {
            let value = (UInt32(b0 & 0x1F) << 6) | UInt32(bytes[offset + 1] & 0x3F)
            if let scalar = Unicode.Scalar(value) { return (scalar, 2) }
        } else if (b0 & 0xF0) == 0xE0, offset + 2 < bytes.count {
            let value = (UInt32(b0 & 0x0F) << 12)
                | (UInt32(bytes[offset + 1] & 0x3F) << 6)
                | UInt32(bytes[offset + 2] & 0x3F)
            if let scalar = Unicode.Scalar(value) { return (scalar, 3) }
        } else if (b0 & 0xF8) == 0xF0, offset + 3 < bytes.count {
            let value = (UInt32(b0 & 0x07) << 18)
                | (UInt32(bytes[offset + 1] & 0x3F) << 12)
                | (UInt32(bytes[offset + 2] & 0x3F) << 6)
                | UInt32(bytes[offset + 3] & 0x3F)
            if let scalar = Unicode.Scalar(value) { return (scalar, 4) }
        }
        return (Unicode.Scalar(b0), 1)
    }

    private func objectMemberStartIssue(for character: Unicode.Scalar, afterComma: Bool) -> JSONParseIssue {
        switch character {
        case "}":
            return afterComma ? .objectTrailingComma : .objectNotClosed
        case ",":
            return .objectRepeatedComma
        case "'":
            return .singleQuotedString
        case "/":
            return isCommentStart() ? .commentNotAllowed : .unexpectedCharacter(character)
        default:
            return .objectKeyMustBeDoubleQuoted
        }
    }

    private func isCommentStart() -> Bool {
        index + 1 < bytes.count && bytes[index] == 0x2F && (bytes[index + 1] == 0x2F || bytes[index + 1] == 0x2A)
    }

    private func startsASCII(_ identifier: StaticString) -> Bool {
        let len = identifier.utf8CodeUnitCount
        guard index + len <= bytes.count else { return false }
        return identifier.withUTF8Buffer { buf in
            for i in 0..<len where bytes[index + i] != buf[i] {
                return false
            }
            return true
        }
    }

    private func unsupportedLiteralPrefix() -> String? {
        if startsASCII("Infinity") { return "Infinity" }
        if startsASCII("NaN") { return "NaN" }
        return nil
    }

    @inline(__always)
    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func isASCIINumberTrailingInvalid(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39)
            || (b >= 0x41 && b <= 0x5A)
            || (b >= 0x61 && b <= 0x7A)
            || b == 0x5F
            || b == 0x2E
    }

    private static let unicodeDecimalDigits = CharacterSet.decimalDigits

    private func isUnicodeDecimalDigit(_ character: Unicode.Scalar) -> Bool {
        Self.unicodeDecimalDigits.contains(character)
    }

    private func isNonASCIIDecimalDigit(_ character: Unicode.Scalar) -> Bool {
        isUnicodeDecimalDigit(character) && !(character.value >= 0x30 && character.value <= 0x39)
    }

    private func isInvalidNumberTrailingCharacter(_ character: Unicode.Scalar) -> Bool {
        if (character.value >= 0x30 && character.value <= 0x39) || isNonASCIIDecimalDigit(character) {
            return true
        }

        return character.properties.isAlphabetic || character == "_" || character == "."
    }

    private func error(_ issue: JSONParseIssue) -> JSONFormatting.FormattingError {
        let detail = diagnostic(for: issue)
        if case .exceededMaxDepth = issue { return .resourceLimit(detail) }
        return .invalidJSON(detail)
    }

    private func diagnostic(for issue: JSONParseIssue) -> FormatDiagnostic {
        let byteOffset: Int
        switch issue {
        case .containerNotClosed(_, let startIndex, _):
            byteOffset = startIndex
        default:
            byteOffset = index
        }
        let clampedOffset = min(byteOffset, bytes.count)
        let diagnosticIndex = text.utf8.index(text.utf8.startIndex, offsetBy: clampedOffset)
        return FormatDiagnostic(
            formatName: "JSON",
            message: mappedJSONMessage(issue),
            input: text,
            index: diagnosticIndex
        )
    }

    private func mappedJSONMessage(_ issue: JSONParseIssue) -> String {
        switch issue {
        case .trailingContent:
            return "JSON 根值后还有额外内容"
        case .unexpectedEnd:
            return "输入在值还未完成时结束"
        case .objectTrailingComma:
            return "对象末尾多了逗号"
        case .objectRepeatedComma:
            return "对象成员之间多了逗号或缺少成员"
        case .objectKeyMustBeDoubleQuoted:
            return "对象键必须使用双引号包裹"
        case .objectNotClosed:
            return "对象没有完整闭合"
        case .arrayTrailingComma:
            return "数组末尾多了逗号"
        case .arrayRepeatedComma:
            return "数组元素之间多了逗号或缺少元素"
        case .arrayNotClosed:
            return "数组没有完整闭合"
        case .containerNotClosed(let kind, _, _):
            return "\(kind == .object ? "对象" : "数组")没有完整闭合（缺少匹配的 '\(kind == .object ? "}" : "]")'）"
        case .exceededMaxDepth:
            return "JSON 嵌套层级过深，超过最大安全深度 (32 层)"
        case .singleQuotedString:
            return "JSON 字符串和对象键必须使用双引号"
        case .commentNotAllowed:
            return "JSON 不支持注释"
        case .unsupportedLiteral(let literal):
            return "JSON 不支持 \(literal)"
        case .missingColonAfterObjectKey:
            return "对象键后缺少冒号"
        case .missingObjectValue:
            return "对象键后缺少值"
        case .missingCommaOrClose:
            return "成员或元素之间缺少逗号"
        case .invalidString(.unterminated):
            return "字符串没有闭合"
        case .invalidString(.unterminatedEscape):
            return "转义序列没有写完整"
        case .invalidString(.invalidEscape):
            return "字符串中包含非法转义序列"
        case .invalidString(.invalidUnicodeEscape):
            return "Unicode 转义必须是 \\u 后跟 4 位十六进制数字"
        case .invalidString(.missingLowSurrogate):
            return "高位代理项后缺少低位代理项"
        case .invalidString(.invalidLowSurrogate):
            return "低位代理项不合法"
        case .invalidString(.loneLowSurrogate):
            return "低位代理项不能单独出现"
        case .invalidString(.invalidUnicodeScalar):
            return "Unicode 标量不合法"
        case .invalidNumber(.leadingZero):
            return "数字不能有前导零"
        case .invalidNumber(.leadingPlusSign):
            return "JSON 数字前不能写加号"
        case .invalidNumber(.hexLiteral):
            return "JSON 不支持十六进制数字"
        case .invalidNumber(.missingIntegerAfterMinus):
            return "负号后缺少数字"
        case .invalidNumber(.nonASCIIDigit(.integer)):
            return "JSON 数字只能使用半角 0 到 9"
        case .invalidNumber(.nonASCIIDigit(.fraction)):
            return "JSON 小数部分只能使用半角 0 到 9"
        case .invalidNumber(.nonASCIIDigit(.exponent)):
            return "JSON 指数部分只能使用半角 0 到 9"
        case .invalidNumber(.invalidTrailingCharacter(let character)):
            return "数字后面不能直接跟字符 \(character)"
        case .invalidNumber(.invalid):
            return "数字格式不合法"
        case .invalidNumber(.missingFractionDigit):
            return "小数点后缺少数字"
        case .invalidNumber(.missingExponentDigit):
            return "指数部分缺少数字"
        case .incompleteLiteral("true"):
            return "true 字面量没有写完整"
        case .incompleteLiteral("false"):
            return "false 字面量没有写完整"
        case .incompleteLiteral("null"):
            return "null 字面量没有写完整"
        case .invalidString(.unescapedControlCharacter):
            return "字符串中包含未转义的控制字符"
        case .unexpectedCharacter(let character):
            let value = String(character)
            if character.properties.isAlphabetic || character == "_" || character == "$" {
                return "值不能是未加引号的标识符 \(value)"
            }
            return "遇到不能作为 JSON 值开头的字符 \(value)"
        case .incompleteLiteral(let literal):
            return "\(literal) 字面量没有写完整"
        }
    }
}
