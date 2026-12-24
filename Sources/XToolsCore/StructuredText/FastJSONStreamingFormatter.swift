import Foundation

enum FastJSONStreamingFormatter {
    static func format(
        _ text: String,
        indentWidth: Int,
        compact: Bool
    ) throws -> JSONFormatting.FormattingResult? {
        var mutable = text
        return try mutable.withUTF8 { bytes in
            var worker = Worker(bytes: bytes, indentWidth: indentWidth, compact: compact)
            return try worker.run()
        }
    }

    static func decodeJSONStringLiteral(_ text: String, alreadyQuoted: Bool) throws -> String? {
        var mutable = text
        return try mutable.withUTF8 { bytes in
            let start = alreadyQuoted ? 1 : 0
            let end = alreadyQuoted ? bytes.count - 1 : bytes.count
            guard start <= end else { return nil }
            var out: [UInt8] = []
            out.reserveCapacity(end - start)
            var i = start
            var segStart = start
            while i < end {
                if (i & 4095) == 0 { try StructuredTextExecution.checkCancellation() }
                let b = bytes[i]
                if b < 0x20 { return nil }
                if b == 0x22 { return nil }
                if b == 0x5C {
                    if i > segStart { out.append(contentsOf: bytes[segStart..<i]) }
                    i += 1
                    guard i < end else { return nil }
                    let esc = bytes[i]
                    i += 1
                    switch esc {
                    case 0x22: out.append(0x22)
                    case 0x5C: out.append(0x5C)
                    case 0x2F: out.append(0x2F)
                    case 0x62: out.append(0x08)
                    case 0x66: out.append(0x0C)
                    case 0x6E: out.append(0x0A)
                    case 0x72: out.append(0x0D)
                    case 0x74: out.append(0x09)
                    case 0x75:
                        guard let u1 = parseHex4(bytes, at: i, limit: end) else { return nil }
                        i += 4
                        if u1 >= 0xD800 && u1 <= 0xDBFF {
                            guard i + 6 <= end, bytes[i] == 0x5C, bytes[i + 1] == 0x75,
                                  let u2 = parseHex4(bytes, at: i + 2, limit: end),
                                  u2 >= 0xDC00 && u2 <= 0xDFFF else { return nil }
                            i += 6
                            let code = 0x10000 + (UInt32(u1 - 0xD800) << 10) + UInt32(u2 - 0xDC00)
                            appendUTF8(code, to: &out)
                        } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
                            return nil
                        } else {
                            appendUTF8(UInt32(u1), to: &out)
                        }
                    default:
                        return nil
                    }
                    segStart = i
                    continue
                }
                i += 1
            }
            if segStart == start {
                return alreadyQuoted
                    ? String(decoding: bytes[start..<end], as: UTF8.self)
                    : text
            }
            if segStart < end {
                out.append(contentsOf: bytes[segStart..<end])
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    @inline(__always)
    fileprivate static func parseHex4(_ bytes: UnsafeBufferPointer<UInt8>, at pos: Int, limit: Int) -> UInt16? {
        guard pos + 4 <= limit else { return nil }
        var v: UInt16 = 0
        for k in 0..<4 {
            let b = bytes[pos + k]
            let d: UInt16
            if b >= 0x30 && b <= 0x39 { d = UInt16(b - 0x30) }
            else if b >= 0x41 && b <= 0x46 { d = UInt16(b - 0x41 + 10) }
            else if b >= 0x61 && b <= 0x66 { d = UInt16(b - 0x61 + 10) }
            else { return nil }
            v = (v << 4) | d
        }
        return v
    }

    @inline(__always)
    fileprivate static func appendUTF8(_ code: UInt32, to out: inout [UInt8]) {
        if code < 0x80 {
            out.append(UInt8(code))
        } else if code < 0x800 {
            out.append(0xC0 | UInt8(code >> 6))
            out.append(0x80 | UInt8(code & 0x3F))
        } else if code < 0x10000 {
            out.append(0xE0 | UInt8(code >> 12))
            out.append(0x80 | UInt8((code >> 6) & 0x3F))
            out.append(0x80 | UInt8(code & 0x3F))
        } else {
            out.append(0xF0 | UInt8(code >> 18))
            out.append(0x80 | UInt8((code >> 12) & 0x3F))
            out.append(0x80 | UInt8((code >> 6) & 0x3F))
            out.append(0x80 | UInt8(code & 0x3F))
        }
    }

    private struct KeySpan: Hashable {
        let inArena: Bool
        let start: Int
        let len: Int
        let hash: UInt64

        func hash(into hasher: inout Hasher) {
            hasher.combine(hash)
        }

        static func == (lhs: KeySpan, rhs: KeySpan) -> Bool {
            lhs.hash == rhs.hash && lhs.len == rhs.len && lhs.inArena == rhs.inArena && lhs.start == rhs.start
        }
    }

    private struct Worker {
        let bytes: UnsafeBufferPointer<UInt8>
        let count: Int
        let indentWidth: Int
        let compact: Bool
        let outputLimit: Int
        var index: Int = 0
        var depth: Int = 0
        var opCount: Int = 0
        var out: [UInt8] = []
        var keyArena: [UInt8] = []
        var keyStack: [KeySpan] = []
        var duplicateKeys: [String] = []
        var duplicateKeySet: Set<ExactUTF8Identity> = []

        private static let uppercaseHex: [UInt8] = Array("0123456789ABCDEF".utf8)

        init(bytes: UnsafeBufferPointer<UInt8>, indentWidth: Int, compact: Bool) {
            self.bytes = bytes
            self.count = bytes.count
            self.indentWidth = indentWidth
            self.compact = compact
            self.outputLimit = StructuredTextExecution.outputByteLimit
            let est = compact ? bytes.count : min(outputLimit, bytes.count + bytes.count / 2 + 64)
            self.out.reserveCapacity(est)
        }

        @inline(__always)
        private mutating func checkReserve(_ add: Int) throws {
            guard add >= 0 && add <= outputLimit - out.count else {
                throw StructuredTextResourceError(format: "JSON", reason: "结果超过处理容量上限")
            }
            if (opCount & 255) == 0 || add >= 4096 {
                try StructuredTextExecution.checkCancellation()
            }
            opCount &+= 1
        }

        @inline(__always)
        private mutating func appendByte(_ b: UInt8) throws {
            try checkReserve(1)
            out.append(b)
        }

        @inline(__always)
        private mutating func appendSpaces(_ n: Int) throws {
            guard n > 0 else { return }
            try checkReserve(n)
            out.append(contentsOf: repeatElement(0x20, count: n))
        }

        @inline(__always)
        private mutating func appendSlice(_ start: Int, _ end: Int) throws {
            let len = end - start
            guard len > 0 else { return }
            try checkReserve(len)
            out.append(contentsOf: bytes[start..<end])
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

        mutating func run() throws -> JSONFormatting.FormattingResult? {
            skipWhitespace()
            guard try parseValue(level: 0) else { return nil }
            skipWhitespace()
            guard index == count else { return nil }
            try StructuredTextExecution.checkCancellation()
            let text = String(decoding: out, as: UTF8.self)
            let warning = duplicateKeys.isEmpty ? nil : "JSON 含重复 key。"
            return JSONFormatting.FormattingResult(
                text: text,
                warning: warning,
                duplicateKeys: duplicateKeys,
                exactTextIdentity: ExactUTF8Identity(text)
            )
        }

        private mutating func parseValue(level: Int) throws -> Bool {
            skipWhitespace()
            guard index < count else { return false }
            let b = bytes[index]
            switch b {
            case 0x7B:
                depth += 1
                guard depth <= 32 else { return false }
                let ok = try parseObject(level: level)
                depth -= 1
                return ok
            case 0x5B:
                depth += 1
                guard depth <= 32 else { return false }
                let ok = try parseArray(level: level)
                depth -= 1
                return ok
            case 0x22:
                return try parseAndWriteString()
            case 0x74:
                guard index + 4 <= count,
                      bytes[index + 1] == 0x72,
                      bytes[index + 2] == 0x75,
                      bytes[index + 3] == 0x65 else { return false }
                try appendSlice(index, index + 4)
                index += 4
                return true
            case 0x66:
                guard index + 5 <= count,
                      bytes[index + 1] == 0x61,
                      bytes[index + 2] == 0x6C,
                      bytes[index + 3] == 0x73,
                      bytes[index + 4] == 0x65 else { return false }
                try appendSlice(index, index + 5)
                index += 5
                return true
            case 0x6E:
                guard index + 4 <= count,
                      bytes[index + 1] == 0x75,
                      bytes[index + 2] == 0x6C,
                      bytes[index + 3] == 0x6C else { return false }
                try appendSlice(index, index + 4)
                index += 4
                return true
            case 0x2D, 0x30...0x39:
                return try parseAndWriteNumber()
            default:
                return false
            }
        }

        private mutating func parseObject(level: Int) throws -> Bool {
            index += 1
            try appendByte(0x7B)
            skipWhitespace()
            if index < count && bytes[index] == 0x7D {
                index += 1
                try appendByte(0x7D)
                return true
            }

            let arenaMark = keyArena.count
            let keyMark = keyStack.count
            defer {
                keyArena.removeSubrange(arenaMark..<keyArena.count)
                keyStack.removeSubrange(keyMark..<keyStack.count)
            }

            var seenBuckets: [UInt64: [KeySpan]]?
            var memberIndex = 0
            let childIndent = (level + 1) * indentWidth

            while true {
                guard index < count && bytes[index] == 0x22 else { return false }
                if memberIndex > 0 {
                    try appendByte(0x2C)
                }
                if !compact {
                    try appendByte(0x0A)
                    try appendSpaces(childIndent)
                }

                guard let keySpan = try parseWriteAndTrackKey() else { return false }
                let isDup: Bool
                if var buckets = seenBuckets.take() {
                    isDup = isDuplicateKey(keySpan, seen: &buckets)
                    seenBuckets = buckets
                } else {
                    var found = false
                    var k = keyMark
                    let kEnd = keyStack.count
                    while k < kEnd {
                        let existing = keyStack[k]
                        if existing.hash == keySpan.hash && keysEqual(existing, keySpan) {
                            found = true
                            break
                        }
                        k += 1
                    }
                    if !found {
                        keyStack.append(keySpan)
                        if keyStack.count - keyMark == 24 {
                            var buckets: [UInt64: [KeySpan]] = [:]
                            buckets.reserveCapacity(32)
                            var idx2 = keyMark
                            while idx2 < keyStack.count {
                                let ks = keyStack[idx2]
                                buckets[ks.hash, default: []].append(ks)
                                idx2 += 1
                            }
                            seenBuckets = buckets
                        }
                    }
                    isDup = found
                }
                if isDup {
                    let keyString = materializeKey(keySpan)
                    if duplicateKeySet.insert(ExactUTF8Identity(keyString)).inserted {
                        duplicateKeys.append(keyString)
                    }
                }

                skipWhitespace()
                guard index < count && bytes[index] == 0x3A else { return false }
                index += 1
                try appendByte(0x3A)
                if !compact {
                    try appendByte(0x20)
                }

                guard try parseValue(level: level + 1) else { return false }
                memberIndex += 1
                skipWhitespace()
                guard index < count else { return false }
                let next = bytes[index]
                if next == 0x7D {
                    index += 1
                    if !compact {
                        try appendByte(0x0A)
                        try appendSpaces(level * indentWidth)
                    }
                    try appendByte(0x7D)
                    return true
                }
                guard next == 0x2C else { return false }
                index += 1
                skipWhitespace()
            }
        }

        private mutating func parseArray(level: Int) throws -> Bool {
            index += 1
            try appendByte(0x5B)
            skipWhitespace()
            if index < count && bytes[index] == 0x5D {
                index += 1
                try appendByte(0x5D)
                return true
            }

            var itemIndex = 0
            let childIndent = (level + 1) * indentWidth

            while true {
                if itemIndex > 0 {
                    try appendByte(0x2C)
                }
                if !compact {
                    try appendByte(0x0A)
                    try appendSpaces(childIndent)
                }
                guard try parseValue(level: level + 1) else { return false }
                itemIndex += 1
                skipWhitespace()
                guard index < count else { return false }
                let next = bytes[index]
                if next == 0x5D {
                    index += 1
                    if !compact {
                        try appendByte(0x0A)
                        try appendSpaces(level * indentWidth)
                    }
                    try appendByte(0x5D)
                    return true
                }
                guard next == 0x2C else { return false }
                index += 1
                skipWhitespace()
            }
        }

        private mutating func parseAndWriteString() throws -> Bool {
            let startQuote = index
            index += 1
            var i = index
            while i < count {
                if (i & 4095) == 0 { try StructuredTextExecution.checkCancellation() }
                let b = bytes[i]
                if b == 0x22 {
                    index = i + 1
                    try appendSlice(startQuote, index)
                    return true
                }
                if b == 0x5C {
                    return try parseAndWriteEscapedString(contentStart: startQuote + 1, firstEscape: i, captureKey: false) != nil
                }
                if b < 0x20 {
                    return false
                }
                i += 1
            }
            return false
        }

        private mutating func parseWriteAndTrackKey() throws -> KeySpan? {
            let startQuote = index
            let contentStart = index + 1
            index = contentStart
            var hash: UInt64 = 14695981039346656037
            var i = contentStart
            while i < count {
                if (i & 4095) == 0 { try StructuredTextExecution.checkCancellation() }
                let b = bytes[i]
                if b == 0x22 {
                    let contentEnd = i
                    index = i + 1
                    try appendSlice(startQuote, index)
                    return KeySpan(inArena: false, start: contentStart, len: contentEnd - contentStart, hash: hash)
                }
                if b == 0x5C {
                    return try parseAndWriteEscapedString(contentStart: contentStart, firstEscape: i, captureKey: true)
                }
                if b < 0x20 {
                    return nil
                }
                hash = (hash ^ UInt64(b)) &* 1099511628211
                i += 1
            }
            return nil
        }

        private mutating func parseAndWriteEscapedString(
            contentStart: Int,
            firstEscape: Int,
            captureKey: Bool
        ) throws -> KeySpan? {
            try appendByte(0x22)
            let arenaStart = keyArena.count
            if firstEscape > contentStart {
                try appendSlice(contentStart, firstEscape)
                if captureKey {
                    keyArena.append(contentsOf: bytes[contentStart..<firstEscape])
                }
            }
            var i = firstEscape
            var segStart = firstEscape
            while i < count {
                if (i & 1023) == 0 { try StructuredTextExecution.checkCancellation() }
                let b = bytes[i]
                if b == 0x22 {
                    if i > segStart {
                        try appendSlice(segStart, i)
                        if captureKey { keyArena.append(contentsOf: bytes[segStart..<i]) }
                    }
                    try appendByte(0x22)
                    index = i + 1
                    if captureKey {
                        let len = keyArena.count - arenaStart
                        var hash: UInt64 = 14695981039346656037
                        for k in arenaStart..<keyArena.count {
                            hash = (hash ^ UInt64(keyArena[k])) &* 1099511628211
                        }
                        return KeySpan(inArena: true, start: arenaStart, len: len, hash: hash)
                    }
                    return KeySpan(inArena: false, start: 0, len: 0, hash: 0)
                }
                if b < 0x20 { return nil }
                if b == 0x5C {
                    if i > segStart {
                        try appendSlice(segStart, i)
                        if captureKey { keyArena.append(contentsOf: bytes[segStart..<i]) }
                    }
                    i += 1
                    guard i < count else { return nil }
                    let esc = bytes[i]
                    i += 1
                    switch esc {
                    case 0x22:
                        try appendEscapedPair(0x5C, 0x22)
                        if captureKey { keyArena.append(0x22) }
                    case 0x5C:
                        try appendEscapedPair(0x5C, 0x5C)
                        if captureKey { keyArena.append(0x5C) }
                    case 0x2F:
                        try appendByte(0x2F)
                        if captureKey { keyArena.append(0x2F) }
                    case 0x62:
                        try appendEscapedPair(0x5C, 0x62)
                        if captureKey { keyArena.append(0x08) }
                    case 0x66:
                        try appendEscapedPair(0x5C, 0x66)
                        if captureKey { keyArena.append(0x0C) }
                    case 0x6E:
                        try appendEscapedPair(0x5C, 0x6E)
                        if captureKey { keyArena.append(0x0A) }
                    case 0x72:
                        try appendEscapedPair(0x5C, 0x72)
                        if captureKey { keyArena.append(0x0D) }
                    case 0x74:
                        try appendEscapedPair(0x5C, 0x74)
                        if captureKey { keyArena.append(0x09) }
                    case 0x75:
                        guard let u1 = FastJSONStreamingFormatter.parseHex4(bytes, at: i, limit: count) else { return nil }
                        i += 4
                        let scalar: UInt32
                        if u1 >= 0xD800 && u1 <= 0xDBFF {
                            guard i + 6 <= count, bytes[i] == 0x5C, bytes[i + 1] == 0x75,
                                  let u2 = FastJSONStreamingFormatter.parseHex4(bytes, at: i + 2, limit: count),
                                  u2 >= 0xDC00 && u2 <= 0xDFFF else { return nil }
                            i += 6
                            scalar = 0x10000 + (UInt32(u1 - 0xD800) << 10) + UInt32(u2 - 0xDC00)
                        } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
                            return nil
                        } else {
                            scalar = UInt32(u1)
                        }
                        if captureKey {
                            FastJSONStreamingFormatter.appendUTF8(scalar, to: &keyArena)
                        }
                        try appendCanonicalJSONScalar(scalar)
                    default:
                        return nil
                    }
                    segStart = i
                    continue
                }
                i += 1
            }
            return nil
        }

        @inline(__always)
        private mutating func appendEscapedPair(_ b0: UInt8, _ b1: UInt8) throws {
            try checkReserve(2)
            out.append(b0)
            out.append(b1)
        }

        private mutating func appendCanonicalJSONScalar(_ scalar: UInt32) throws {
            switch scalar {
            case 0x22: try appendEscapedPair(0x5C, 0x22)
            case 0x5C: try appendEscapedPair(0x5C, 0x5C)
            case 0x08: try appendEscapedPair(0x5C, 0x62)
            case 0x0C: try appendEscapedPair(0x5C, 0x66)
            case 0x0A: try appendEscapedPair(0x5C, 0x6E)
            case 0x0D: try appendEscapedPair(0x5C, 0x72)
            case 0x09: try appendEscapedPair(0x5C, 0x74)
            case 0x00..<0x20:
                try checkReserve(6)
                out.append(0x5C)
                out.append(0x75)
                out.append(0x30)
                out.append(0x30)
                out.append(Self.uppercaseHex[Int((scalar >> 4) & 0xF)])
                out.append(Self.uppercaseHex[Int(scalar & 0xF)])
            default:
                let needed = scalar < 0x80 ? 1 : (scalar < 0x800 ? 2 : (scalar < 0x10000 ? 3 : 4))
                try checkReserve(needed)
                FastJSONStreamingFormatter.appendUTF8(scalar, to: &out)
            }
        }

        private mutating func parseAndWriteNumber() throws -> Bool {
            let start = index
            if bytes[index] == 0x2D {
                index += 1
                guard index < count else { return false }
            }
            let firstDigit = bytes[index]
            if firstDigit == 0x30 {
                index += 1
            } else if firstDigit >= 0x31 && firstDigit <= 0x39 {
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
            try appendSlice(start, index)
            return true
        }

        private func keysEqual(_ a: KeySpan, _ b: KeySpan) -> Bool {
            guard a.len == b.len else { return false }
            let len = a.len
            if !a.inArena && !b.inArena {
                for k in 0..<len where bytes[a.start + k] != bytes[b.start + k] { return false }
                return true
            }
            if a.inArena && b.inArena {
                for k in 0..<len where keyArena[a.start + k] != keyArena[b.start + k] { return false }
                return true
            }
            if a.inArena {
                for k in 0..<len where keyArena[a.start + k] != bytes[b.start + k] { return false }
                return true
            }
            for k in 0..<len where bytes[a.start + k] != keyArena[b.start + k] { return false }
            return true
        }

        private func isDuplicateKey(_ span: KeySpan, seen: inout [UInt64: [KeySpan]]) -> Bool {
            if let existing = seen[span.hash] {
                for candidate in existing where keysEqual(candidate, span) {
                    return true
                }
                seen[span.hash]?.append(span)
                return false
            }
            seen[span.hash] = [span]
            return false
        }

        private func materializeKey(_ span: KeySpan) -> String {
            if span.inArena {
                return String(decoding: keyArena[span.start..<(span.start + span.len)], as: UTF8.self)
            }
            return String(decoding: bytes[span.start..<(span.start + span.len)], as: UTF8.self)
        }
    }
}
