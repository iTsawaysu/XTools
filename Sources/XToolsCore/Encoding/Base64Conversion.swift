import Foundation

/// Shared Base64 helpers for text, binary data, Data URLs, and Base64URL segments.
public enum Base64Conversion {
    public enum ConversionError: LocalizedError, Equatable {
        case invalidBase64
        case invalidDataURL
        case invalidUTF8

        public var errorDescription: String? {
            switch self {
            case .invalidBase64:
                return "输入不是有效的 Base64。"
            case .invalidDataURL:
                return "输入不是有效的 Base64 Data URL。"
            case .invalidUTF8:
                return "Base64 内容不是 UTF-8 文本。"
            }
        }
    }

    public struct DataURLPayload: Equatable, Sendable {
        public let mimeType: String
        public let base64Payload: String

        public init(mimeType: String, base64Payload: String) {
            self.mimeType = mimeType
            self.base64Payload = base64Payload
        }
    }

    public struct FileType: Equatable, Sendable {
        public let mimeType: String
        public let fileExtension: String

        public init(mimeType: String, fileExtension: String) {
            self.mimeType = mimeType
            self.fileExtension = fileExtension
        }
    }

    public struct FilePayload: Equatable, Sendable {
        public let data: Data
        public let mimeType: String
        public let fileExtension: String

        public init(data: Data, mimeType: String, fileExtension: String) {
            self.data = data
            self.mimeType = mimeType
            self.fileExtension = fileExtension
        }
    }

    public enum FileOutputMode: String, Equatable, Sendable {
        case base64
        case dataURL
    }

    public struct EncodedFileOutputPreview: Equatable, Sendable {
        public let mode: FileOutputMode
        public let mimeType: String
        public let sourceByteCount: Int
        public let characterCount: Int
        public let visibleText: String
        public let isTruncated: Bool
        public let prefixCharacterCount: Int
        public let suffixCharacterCount: Int

        public init(
            mode: FileOutputMode,
            mimeType: String,
            sourceByteCount: Int,
            characterCount: Int,
            visibleText: String,
            isTruncated: Bool,
            prefixCharacterCount: Int,
            suffixCharacterCount: Int
        ) {
            self.mode = mode
            self.mimeType = mimeType
            self.sourceByteCount = sourceByteCount
            self.characterCount = characterCount
            self.visibleText = visibleText
            self.isTruncated = isTruncated
            self.prefixCharacterCount = prefixCharacterCount
            self.suffixCharacterCount = suffixCharacterCount
        }
    }

    public static let defaultFileOutputInlineCharacterLimit = 64_000
    public static let defaultFileOutputFragmentCharacterLimit = 1_400

    public static func encode(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
    }

    public static func decode(_ value: String) throws -> String {
        let data = try decodeData(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConversionError.invalidUTF8
        }
        return text
    }

    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
    }

    public static func dataURL(for data: Data, mimeType: String = "application/octet-stream") -> String {
        "data:\(mimeType);base64,\(encode(data))"
    }

    public static func encodedOutput(
        for data: Data,
        mimeType: String = "application/octet-stream",
        mode: FileOutputMode
    ) -> String {
        switch mode {
        case .base64:
            return encode(data)
        case .dataURL:
            return dataURL(for: data, mimeType: normalizedMIMEType(mimeType))
        }
    }

    public static func encodedOutputCharacterCount(
        byteCount: Int,
        mimeType: String = "application/octet-stream",
        mode: FileOutputMode
    ) -> Int {
        let base64Length = ((max(0, byteCount) + 2) / 3) * 4

        switch mode {
        case .base64:
            return base64Length
        case .dataURL:
            return dataURLPrefix(mimeType: normalizedMIMEType(mimeType)).count + base64Length
        }
    }

    public static func decodedByteCountUpperBound(forBase64CharacterCount characterCount: Int) -> Int {
        ((max(0, characterCount) + 3) / 4) * 3
    }

    package enum BoundedDecodeError: Error, Equatable {
        case decodedTooLarge
    }

    public static func decodedByteCountUpperBound(forBase64Payload payload: String) -> Int {
        var mutable = payload
        return mutable.withUTF8 { bytes in
            decodedByteCountUpperBound(utf8: bytes, range: 0..<bytes.count)
        }
    }

    public static func encodedOutputPreview(
        for data: Data,
        mimeType: String = "application/octet-stream",
        mode: FileOutputMode,
        inlineCharacterLimit: Int = defaultFileOutputInlineCharacterLimit,
        fragmentCharacterLimit: Int = defaultFileOutputFragmentCharacterLimit
    ) -> EncodedFileOutputPreview {
        let normalizedMimeType = normalizedMIMEType(mimeType)
        let characterCount = encodedOutputCharacterCount(
            byteCount: data.count,
            mimeType: normalizedMimeType,
            mode: mode
        )
        let inlineLimit = max(0, inlineCharacterLimit)
        let fragmentLimit = max(80, fragmentCharacterLimit)

        if characterCount <= inlineLimit {
            let fullOutput = encodedOutput(for: data, mimeType: normalizedMimeType, mode: mode)
            return EncodedFileOutputPreview(
                mode: mode,
                mimeType: normalizedMimeType,
                sourceByteCount: data.count,
                characterCount: characterCount,
                visibleText: fullOutput,
                isTruncated: false,
                prefixCharacterCount: fullOutput.count,
                suffixCharacterCount: 0
            )
        }

        let prefix = encodedOutputPrefixFragment(
            for: data,
            mimeType: normalizedMimeType,
            mode: mode,
            characterLimit: fragmentLimit
        )
        let suffix = encodedOutputSuffixFragment(
            for: data,
            mode: mode,
            characterLimit: fragmentLimit
        )
        let omittedCount = max(0, characterCount - prefix.count - suffix.count)
        let visibleText = """
        \(prefix)

        [预览已截断，中间省略 \(omittedCount) 字符。复制或保存可获得完整输出。]

        \(suffix)
        """

        return EncodedFileOutputPreview(
            mode: mode,
            mimeType: normalizedMimeType,
            sourceByteCount: data.count,
            characterCount: characterCount,
            visibleText: visibleText,
            isTruncated: true,
            prefixCharacterCount: prefix.count,
            suffixCharacterCount: suffix.count
        )
    }

    package static func hasDataURLPrefix(_ value: String) -> Bool {
        value.prefix(5).lowercased() == "data:"
    }

    public static func parseDataURL(_ value: String) throws -> DataURLPayload {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasDataURLPrefix(trimmed),
              let commaIndex = trimmed.firstIndex(of: ",") else {
            throw ConversionError.invalidDataURL
        }

        let metadata = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<commaIndex])
        let payload = String(trimmed[trimmed.index(after: commaIndex)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let metadataParts = metadata
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let mediaTypeHead = metadataParts.first ?? ""
        var mediaTypeParameters: [String] = []
        var isBase64 = false

        for part in metadataParts.dropFirst() {
            if part == "base64" {
                isBase64 = true
            } else if !part.isEmpty {
                mediaTypeParameters.append(part)
            }
        }

        guard isBase64 else {
            throw ConversionError.invalidDataURL
        }

        let normalizedMimeType = if mediaTypeHead.isEmpty {
            mediaTypeParameters.isEmpty
                ? "text/plain;charset=us-ascii"
                : "text/plain;\(mediaTypeParameters.joined(separator: ";"))"
        } else {
            ([mediaTypeHead] + mediaTypeParameters).joined(separator: ";")
        }

        return DataURLPayload(
            mimeType: normalizedMimeType,
            base64Payload: payload
        )
    }

    public static func decodeFilePayload(_ value: String) throws -> FilePayload {
        try decodeFilePayload(value, maxDecodedBytes: nil)
    }

    package static func decodeFilePayload(_ value: String, maxDecodedBytes: Int?) throws -> FilePayload {
        var mutable = value
        return try mutable.withUTF8 { bytes in
            let trimmedRange = trimmedUTF8Range(in: bytes)
            let dataURLMimeType: String?
            let payloadRange: Range<Int>

            if hasDataURLPrefix(utf8: bytes, start: trimmedRange.lowerBound, end: trimmedRange.upperBound) {
                let parsed = try parseDataURLMetadata(utf8: bytes, range: trimmedRange)
                dataURLMimeType = parsed.mimeType
                payloadRange = parsed.payloadRange
            } else {
                dataURLMimeType = nil
                payloadRange = trimmedRange
            }

            let data = try decodeUTF8Range(bytes, range: payloadRange, maxDecodedBytes: maxDecodedBytes)
            let resolvedType = dataURLMimeType.flatMap { fileType(forMIMEType: $0) } ?? inferredFileType(for: data)
            let mimeType = dataURLMimeType ?? resolvedType?.mimeType ?? "application/octet-stream"
            let fileExtension = resolvedType?.fileExtension ?? "bin"

            return FilePayload(data: data, mimeType: mimeType, fileExtension: fileExtension)
        }
    }

    public static func inferredFileType(for data: Data) -> FileType? {
        guard let match = BinarySignatures.match(in: data) else {
            return nil
        }

        switch match {
        case .png, .jpeg, .gif, .pdf:
            return FileType(
                mimeType: BinarySignatures.mimeType(for: match),
                fileExtension: BinarySignatures.fileExtension(for: match)
            )
        case .zip, .gzip:
            // Base64 file helper historically only sniffs image/PDF payloads.
            return nil
        }
    }

    public static func fileType(forMIMEType mimeType: String) -> FileType? {
        let normalizedType = mimeType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            ?? ""

        switch normalizedType {
        case "image/png":
            return FileType(mimeType: "image/png", fileExtension: "png")
        case "image/jpeg", "image/jpg":
            return FileType(mimeType: "image/jpeg", fileExtension: "jpg")
        case "image/gif":
            return FileType(mimeType: "image/gif", fileExtension: "gif")
        case "application/pdf":
            return FileType(mimeType: "application/pdf", fileExtension: "pdf")
        case "text/plain":
            return FileType(mimeType: "text/plain", fileExtension: "txt")
        case "application/json":
            return FileType(mimeType: "application/json", fileExtension: "json")
        default:
            return nil
        }
    }

    public static func normalizedFileName(_ fileName: String, fileExtension: String) -> String {
        let fallbackName = "download"
        let trimmedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastPathComponent = URL(fileURLWithPath: trimmedName).lastPathComponent
        let safeName = trimmedName.isEmpty || lastPathComponent.isEmpty ? fallbackName : lastPathComponent
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))

        guard !ext.isEmpty else {
            return safeName
        }

        if !URL(fileURLWithPath: safeName).pathExtension.isEmpty {
            return safeName
        }

        return "\(safeName).\(ext)"
    }

    public static func decodeData(_ value: String) throws -> Data {
        var mutable = value
        return try mutable.withUTF8 { bytes in
            try decodeUTF8Range(bytes, range: 0..<bytes.count, maxDecodedBytes: nil)
        }
    }

    private static let base64URLEncodeTable: [UInt8] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8
    )

    public static func encodeBase64URL(_ data: Data) -> String {
        let count = data.count
        guard count > 0 else { return "" }
        let fullTriples = count / 3
        let rem = count - fullTriples * 3
        let outputLength = fullTriples * 4 + (rem == 0 ? 0 : rem + 1)

        return String(unsafeUninitializedCapacity: outputLength) { dst in
            data.withUnsafeBytes { rawSrc in
                let src = rawSrc.bindMemory(to: UInt8.self)
                base64URLEncodeTable.withUnsafeBufferPointer { table in
                    var inIdx = 0
                    var outIdx = 0
                    let tripleEnd = fullTriples * 3
                    while inIdx < tripleEnd {
                        let b0 = Int(src[inIdx])
                        let b1 = Int(src[inIdx + 1])
                        let b2 = Int(src[inIdx + 2])
                        let word = (b0 << 16) | (b1 << 8) | b2
                        dst[outIdx] = table[(word >> 18) & 0x3F]
                        dst[outIdx + 1] = table[(word >> 12) & 0x3F]
                        dst[outIdx + 2] = table[(word >> 6) & 0x3F]
                        dst[outIdx + 3] = table[word & 0x3F]
                        inIdx += 3
                        outIdx += 4
                    }
                    if rem == 1 {
                        let b0 = Int(src[inIdx])
                        dst[outIdx] = table[b0 >> 2]
                        dst[outIdx + 1] = table[(b0 & 0x03) << 4]
                    } else if rem == 2 {
                        let b0 = Int(src[inIdx])
                        let b1 = Int(src[inIdx + 1])
                        let word = (b0 << 8) | b1
                        dst[outIdx] = table[(word >> 10) & 0x3F]
                        dst[outIdx + 1] = table[(word >> 4) & 0x3F]
                        dst[outIdx + 2] = table[(word & 0x0F) << 2]
                    }
                }
            }
            return outputLength
        }
    }

    public static func decodeBase64URLData(_ value: String) throws -> Data {
        var mutable = value
        return try mutable.withUTF8 { bytes in
            let count = bytes.count
            guard count % 4 != 1 else { throw ConversionError.invalidBase64 }
            if count == 0 { return Data() }

            let outputCount = (count / 4) * 3 + (count % 4 == 2 ? 1 : (count % 4 == 3 ? 2 : 0))
            var output = Data(count: outputCount)
            try output.withUnsafeMutableBytes { dstStorage in
                let dst = dstStorage.bindMemory(to: UInt8.self)
                try base64URLDecodeTable.withUnsafeBufferPointer { table in
                    var i = 0
                    var outIdx = 0
                    while i + 4 <= count {
                        let v0 = Int32(table[Int(bytes[i])])
                        let v1 = Int32(table[Int(bytes[i + 1])])
                        let v2 = Int32(table[Int(bytes[i + 2])])
                        let v3 = Int32(table[Int(bytes[i + 3])])
                        guard (v0 | v1 | v2 | v3) >= 0 else {
                            throw ConversionError.invalidBase64
                        }
                        let word = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3
                        dst[outIdx] = UInt8(truncatingIfNeeded: word >> 16)
                        dst[outIdx + 1] = UInt8(truncatingIfNeeded: word >> 8)
                        dst[outIdx + 2] = UInt8(truncatingIfNeeded: word)
                        outIdx += 3
                        i += 4
                    }
                    let rem = count - i
                    if rem == 2 {
                        let v0 = Int32(table[Int(bytes[i])])
                        let v1 = Int32(table[Int(bytes[i + 1])])
                        guard (v0 | v1) >= 0 else { throw ConversionError.invalidBase64 }
                        dst[outIdx] = UInt8(truncatingIfNeeded: (v0 << 2) | (v1 >> 4))
                    } else if rem == 3 {
                        let v0 = Int32(table[Int(bytes[i])])
                        let v1 = Int32(table[Int(bytes[i + 1])])
                        let v2 = Int32(table[Int(bytes[i + 2])])
                        guard (v0 | v1 | v2) >= 0 else { throw ConversionError.invalidBase64 }
                        dst[outIdx] = UInt8(truncatingIfNeeded: (v0 << 2) | (v1 >> 4))
                        dst[outIdx + 1] = UInt8(truncatingIfNeeded: (v1 << 4) | (v2 >> 2))
                    }
                }
            }
            return output
        }
    }

    // -1: 非法 ASCII, -2: ASCII 空白, -3: '=' padding, -4: 非 ASCII (>=0x80，走 Unicode 空白慢路径), 0...63: Base64 值
    private static let flexibleDecodeTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for i in 0..<26 { table[Int(UInt8(ascii: "A")) + i] = Int8(i) }
        for i in 0..<26 { table[Int(UInt8(ascii: "a")) + i] = Int8(26 + i) }
        for i in 0..<10 { table[Int(UInt8(ascii: "0")) + i] = Int8(52 + i) }
        table[Int(UInt8(ascii: "+"))] = 62
        table[Int(UInt8(ascii: "-"))] = 62
        table[Int(UInt8(ascii: "/"))] = 63
        table[Int(UInt8(ascii: "_"))] = 63
        table[0x09] = -2 // \t
        table[0x0A] = -2 // \n
        table[0x0B] = -2 // \v
        table[0x0C] = -2 // \f
        table[0x0D] = -2 // \r
        table[0x20] = -2 // space
        table[Int(UInt8(ascii: "="))] = -3
        for byte in 0x80...0xFF { table[byte] = -4 }
        return table
    }()

    private static let base64URLDecodeTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for i in 0..<26 { table[Int(UInt8(ascii: "A")) + i] = Int8(i) }
        for i in 0..<26 { table[Int(UInt8(ascii: "a")) + i] = Int8(26 + i) }
        for i in 0..<10 { table[Int(UInt8(ascii: "0")) + i] = Int8(52 + i) }
        table[Int(UInt8(ascii: "-"))] = 62
        table[Int(UInt8(ascii: "_"))] = 63
        return table
    }()

    package static func containsNonWhitespace(_ value: String) -> Bool {
        var mutable = value
        return mutable.withUTF8 { bytes in
            let range = trimmedUTF8Range(in: bytes)
            return range.lowerBound < range.upperBound
        }
    }

    private static func decodeUTF8Range(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        maxDecodedBytes: Int?
    ) throws -> Data {
        let start = range.lowerBound
        let end = range.upperBound
        guard start < end else { return Data() }

        let maxOut = maxDecodedBytes ?? Int.max
        let rawSpan = end - start
        let estimatedCap = min(maxOut, ((rawSpan + 3) / 4) * 3)
        var output = Data(count: max(0, estimatedCap))

        let written = try output.withUnsafeMutableBytes { dstStorage -> Int in
            let dst = dstStorage.bindMemory(to: UInt8.self)
            return try flexibleDecodeTable.withUnsafeBufferPointer { table in
                var i = start
                var outIdx = 0
                var acc: UInt32 = 0
                var rem = 0
                var sawPadding = false

                while i < end {
                    if !sawPadding && rem == 0 {
                        // 热路径：每次直接将 4 个 Base64 字节打包为 3 个原始字节，单条件分支。
                        while i + 4 <= end && outIdx + 3 <= maxOut {
                            let v0 = Int32(table[Int(bytes[i])])
                            let v1 = Int32(table[Int(bytes[i + 1])])
                            let v2 = Int32(table[Int(bytes[i + 2])])
                            let v3 = Int32(table[Int(bytes[i + 3])])
                            if (v0 | v1 | v2 | v3) >= 0 {
                                let word = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3
                                dst[outIdx] = UInt8(truncatingIfNeeded: word >> 16)
                                dst[outIdx + 1] = UInt8(truncatingIfNeeded: word >> 8)
                                dst[outIdx + 2] = UInt8(truncatingIfNeeded: word)
                                outIdx += 3
                                i += 4
                                continue
                            }
                            break
                        }
                        if i >= end { break }
                    }

                    let b = bytes[i]
                    let v = Int32(table[Int(b)])
                    if v >= 0 {
                        guard !sawPadding else { throw ConversionError.invalidBase64 }
                        acc = (acc << 6) | UInt32(bitPattern: v)
                        rem += 1
                        if rem == 4 {
                            guard outIdx + 3 <= maxOut else { throw BoundedDecodeError.decodedTooLarge }
                            dst[outIdx] = UInt8(truncatingIfNeeded: acc >> 16)
                            dst[outIdx + 1] = UInt8(truncatingIfNeeded: acc >> 8)
                            dst[outIdx + 2] = UInt8(truncatingIfNeeded: acc)
                            outIdx += 3
                            acc = 0
                            rem = 0
                        }
                        i += 1
                    } else if v == -2 {
                        i += 1
                    } else if v == -3 {
                        sawPadding = true
                        i += 1
                    } else if v == -4 {
                        guard let (scalar, len) = decodeUTF8Scalar(in: bytes, at: i, end: end),
                              scalar.properties.isWhitespace else {
                            throw ConversionError.invalidBase64
                        }
                        i += len
                    } else {
                        throw ConversionError.invalidBase64
                    }
                }

                switch rem {
                case 0:
                    return outIdx
                case 1:
                    throw ConversionError.invalidBase64
                case 2:
                    guard outIdx + 1 <= maxOut else { throw BoundedDecodeError.decodedTooLarge }
                    dst[outIdx] = UInt8(truncatingIfNeeded: acc >> 4)
                    return outIdx + 1
                case 3:
                    guard outIdx + 2 <= maxOut else { throw BoundedDecodeError.decodedTooLarge }
                    dst[outIdx] = UInt8(truncatingIfNeeded: acc >> 10)
                    dst[outIdx + 1] = UInt8(truncatingIfNeeded: acc >> 2)
                    return outIdx + 2
                default:
                    throw ConversionError.invalidBase64
                }
            }
        }

        if written == 0 { return Data() }
        if written != output.count { output.count = written }
        return output
    }

    private static func decodedByteCountUpperBound(
        utf8 bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> Int {
        var characterCount = 0
        var i = range.lowerBound
        let end = range.upperBound

        flexibleDecodeTable.withUnsafeBufferPointer { table in
            while i < end {
                let b = bytes[i]
                let v = table[Int(b)]
                if v == -2 {
                    i += 1
                } else if v == -4 {
                    if let (scalar, len) = decodeUTF8Scalar(in: bytes, at: i, end: end) {
                        if !scalar.properties.isWhitespace {
                            characterCount += 1
                        }
                        i += len
                    } else {
                        characterCount += 1
                        i += 1
                    }
                } else {
                    characterCount += 1
                    i += 1
                }
            }
        }

        var paddingCount = 0
        var r = end
        while r > range.lowerBound && paddingCount < 2 {
            let b = bytes[r - 1]
            if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                r -= 1
                continue
            }
            if b >= 0x80 {
                if let (scalar, len) = decodeUTF8ScalarEnding(in: bytes, before: r, start: range.lowerBound),
                   scalar.properties.isWhitespace {
                    r -= len
                    continue
                }
                break
            }
            if b == UInt8(ascii: "=") {
                paddingCount += 1
                r -= 1
            } else {
                break
            }
        }

        return max(0, decodedByteCountUpperBound(forBase64CharacterCount: characterCount) - min(paddingCount, 2))
    }

    private static func trimmedUTF8Range(in bytes: UnsafeBufferPointer<UInt8>) -> Range<Int> {
        var start = 0
        var end = bytes.count
        while start < end {
            let b = bytes[start]
            if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                start += 1
            } else if b >= 0x80,
                      let (scalar, len) = decodeUTF8Scalar(in: bytes, at: start, end: end),
                      scalar.properties.isWhitespace {
                start += len
            } else {
                break
            }
        }
        while end > start {
            let b = bytes[end - 1]
            if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                end -= 1
            } else if b >= 0x80,
                      let (scalar, len) = decodeUTF8ScalarEnding(in: bytes, before: end, start: start),
                      scalar.properties.isWhitespace {
                end -= len
            } else {
                break
            }
        }
        return start..<end
    }

    private static func hasDataURLPrefix(
        utf8 bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        guard end - start >= 5 else { return false }
        return (bytes[start] | 0x20) == UInt8(ascii: "d")
            && (bytes[start + 1] | 0x20) == UInt8(ascii: "a")
            && (bytes[start + 2] | 0x20) == UInt8(ascii: "t")
            && (bytes[start + 3] | 0x20) == UInt8(ascii: "a")
            && bytes[start + 4] == UInt8(ascii: ":")
    }

    private static func parseDataURLMetadata(
        utf8 bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) throws -> (mimeType: String, payloadRange: Range<Int>) {
        var commaIndex: Int?
        var i = range.lowerBound + 5
        while i < range.upperBound {
            if bytes[i] == UInt8(ascii: ",") {
                commaIndex = i
                break
            }
            i += 1
        }
        guard let comma = commaIndex else {
            throw ConversionError.invalidDataURL
        }

        let metadataBytes = UnsafeBufferPointer(
            rebasing: bytes[(range.lowerBound + 5)..<comma]
        )
        let metadata = String(decoding: metadataBytes, as: UTF8.self)
        let metadataParts = metadata
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let mediaTypeHead = metadataParts.first ?? ""
        var mediaTypeParameters: [String] = []
        var isBase64 = false

        for part in metadataParts.dropFirst() {
            if part == "base64" {
                isBase64 = true
            } else if !part.isEmpty {
                mediaTypeParameters.append(part)
            }
        }

        guard isBase64 else {
            throw ConversionError.invalidDataURL
        }

        let normalizedMimeType = if mediaTypeHead.isEmpty {
            mediaTypeParameters.isEmpty
                ? "text/plain;charset=us-ascii"
                : "text/plain;\(mediaTypeParameters.joined(separator: ";"))"
        } else {
            ([mediaTypeHead] + mediaTypeParameters).joined(separator: ";")
        }

        return (normalizedMimeType, (comma + 1)..<range.upperBound)
    }

    private static func decodeUTF8Scalar(
        in bytes: UnsafeBufferPointer<UInt8>,
        at index: Int,
        end: Int
    ) -> (Unicode.Scalar, Int)? {
        let b0 = bytes[index]
        if b0 < 0xC2 { return nil }
        if b0 < 0xE0 {
            guard index + 2 <= end else { return nil }
            let b1 = bytes[index + 1]
            guard (b1 & 0xC0) == 0x80 else { return nil }
            let cp = (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
            return Unicode.Scalar(cp).map { ($0, 2) }
        }
        if b0 < 0xF0 {
            guard index + 3 <= end else { return nil }
            let b1 = bytes[index + 1], b2 = bytes[index + 2]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return nil }
            let cp = (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
            guard cp >= 0x800 else { return nil }
            return Unicode.Scalar(cp).map { ($0, 3) }
        }
        if b0 <= 0xF4 {
            guard index + 4 <= end else { return nil }
            let b1 = bytes[index + 1], b2 = bytes[index + 2], b3 = bytes[index + 3]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return nil }
            let cp = (UInt32(b0 & 0x07) << 18) | (UInt32(b1 & 0x3F) << 12) | (UInt32(b2 & 0x3F) << 6) | UInt32(b3 & 0x3F)
            guard cp >= 0x10000, cp <= 0x10FFFF else { return nil }
            return Unicode.Scalar(cp).map { ($0, 4) }
        }
        return nil
    }

    private static func decodeUTF8ScalarEnding(
        in bytes: UnsafeBufferPointer<UInt8>,
        before end: Int,
        start: Int
    ) -> (Unicode.Scalar, Int)? {
        var idx = end - 1
        var steps = 0
        while idx > start && (bytes[idx] & 0xC0) == 0x80 && steps < 3 {
            idx -= 1
            steps += 1
        }
        guard let (scalar, len) = decodeUTF8Scalar(in: bytes, at: idx, end: end), idx + len == end else {
            return nil
        }
        return (scalar, len)
    }

    private static func normalizedMIMEType(_ mimeType: String) -> String {
        let trimmed = mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "application/octet-stream" : trimmed
    }

    private static func dataURLPrefix(mimeType: String) -> String {
        "data:\(mimeType);base64,"
    }

    private static func encodedOutputPrefixFragment(
        for data: Data,
        mimeType: String,
        mode: FileOutputMode,
        characterLimit: Int
    ) -> String {
        let prefix = mode == .dataURL ? dataURLPrefix(mimeType: mimeType) : ""
        let remainingCharacterLimit = max(4, characterLimit - prefix.count)
        let byteCount = base64ByteWindow(forCharacterLimit: remainingCharacterLimit)
        let alignedByteCount = min(data.count, byteCount - (byteCount % 3))
        let base64Prefix = alignedByteCount > 0
            ? Data(data.prefix(alignedByteCount)).base64EncodedString()
            : ""

        return String((prefix + base64Prefix).prefix(characterLimit))
    }

    private static func encodedOutputSuffixFragment(
        for data: Data,
        mode _: FileOutputMode,
        characterLimit: Int
    ) -> String {
        guard !data.isEmpty else { return "" }

        let byteWindow = min(data.count, base64ByteWindow(forCharacterLimit: characterLimit) + 3)
        let rawStartIndex = max(0, data.count - byteWindow)
        let alignedStartIndex = rawStartIndex - (rawStartIndex % 3)
        let suffixData = Data(data[alignedStartIndex..<data.count])
        return String(suffixData.base64EncodedString().suffix(characterLimit))
    }

    private static func base64ByteWindow(forCharacterLimit characterLimit: Int) -> Int {
        max(3, ((max(4, characterLimit) + 3) / 4) * 3)
    }
}
