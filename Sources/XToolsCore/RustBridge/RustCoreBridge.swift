import CXToolsCore
import Foundation

/// Safe, zero-leak Swift FFI bridge over `libxtools_core_rs.a`.
/// Every `XtBuf` returned from Rust is freed via `defer { xt_buf_free(buf) }`.
public enum RustCoreBridge {
    public static var coreVersion: UInt32 { xt_core_version() }

    @inline(__always)
    static func consumeString(_ buf: XtBuf) -> (code: Int32, text: String) {
        defer { xt_buf_free(buf) }
        guard let ptr = buf.ptr, buf.len > 0 else {
            return (buf.code, "")
        }
        let bytes = UnsafeBufferPointer(start: ptr, count: buf.len)
        return (buf.code, String(decoding: bytes, as: UTF8.self))
    }

    @inline(__always)
    static func consumeData(_ buf: XtBuf) -> (code: Int32, data: Data) {
        guard let ptr = buf.ptr, buf.len > 0 else {
            xt_buf_free(buf)
            return (buf.code, Data())
        }
        // Zero-copy transfer of Rust Vec buffer ownership into Foundation.Data!
        let cap = buf.cap
        let len = buf.len
        let code = buf.code
        let data = Data(bytesNoCopy: ptr, count: len, deallocator: .custom { rawPtr, _ in
            let owned = XtBuf(ptr: rawPtr.assumingMemoryBound(to: UInt8.self), len: len, cap: cap, code: code)
            xt_buf_free(owned)
        })
        return (code, data)
    }

    /// Cooperative cancellation flag box for passing a `const uint8_t *` to Rust.
    final class CancelToken: @unchecked Sendable {
        let pointer: UnsafeMutablePointer<UInt8>
        init(initiallyCancelled: Bool = false) {
            pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            pointer.initialize(to: initiallyCancelled ? 1 : 0)
        }
        func cancel() { xt_cancel_set(pointer) }
        deinit {
            pointer.deinitialize(count: 1)
            pointer.deallocate()
        }
    }

    @inline(__always)
    static func withUTF8<R>(_ string: String, _ body: (UnsafePointer<UInt8>?, Int) throws -> R) rethrows -> R {
        var copy = string
        return try copy.withUTF8 { buf in
            try body(buf.baseAddress, buf.count)
        }
    }

    // MARK: - JSON

    static func jsonFormat(
        _ input: String,
        indent: Int,
        sortKeys: Bool,
        sortArrays: Bool,
        compact: Bool,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, payload: Data) {
        withUTF8(input) { ptr, len in
            let buf = xt_json_format(
                ptr, len,
                UInt32(max(0, indent)),
                sortKeys ? 1 : 0,
                sortArrays ? 1 : 0,
                compact ? 1 : 0,
                cancel
            )
            let res = consumeData(buf)
            return (code: res.code, payload: res.data)
        }
    }

    static func jsonValidate(_ input: String, maxDepth: Int) -> Bool {
        withUTF8(input) { ptr, len in
            xt_json_validate(ptr, len, UInt32(max(1, maxDepth))) == 1
        }
    }

    static func jsonStructuralDiff(
        left: String,
        right: String,
        sortArrays: Bool,
        maxOutputBytes: Int,
        maxLines: Int,
        maxLCSCells: Int,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, payload: Data) {
        withUTF8(left) { lPtr, lLen in
            withUTF8(right) { rPtr, rLen in
                let buf = xt_json_structural_diff(
                    lPtr, lLen,
                    rPtr, rLen,
                    sortArrays ? 1 : 0,
                    UInt64(max(0, maxOutputBytes)),
                    UInt32(max(1, maxLines)),
                    UInt64(max(1, maxLCSCells)),
                    cancel
                )
                let res = consumeData(buf)
                return (code: res.code, payload: res.data)
            }
        }
    }

    // MARK: - YAML

    static func yamlValidate(
        _ input: String,
        checkExpansion: Bool = false,
        maxKeyBytes: Int = 60 * 1024 * 1024,
        maxOutputBytes: Int = 60 * 1024 * 1024,
        indent: Int = 2,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, text: String) {
        withUTF8(input) { ptr, len in
            consumeString(xt_yaml_validate(
                ptr, len,
                checkExpansion ? 1 : 0,
                UInt64(max(0, maxKeyBytes)),
                UInt64(max(0, maxOutputBytes)),
                UInt32(max(0, indent)),
                cancel
            ))
        }
    }

    static func yamlValidateData(
        _ input: String,
        checkExpansion: Bool = false,
        maxKeyBytes: Int = 60 * 1024 * 1024,
        maxOutputBytes: Int = 60 * 1024 * 1024,
        indent: Int = 2,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, data: Data) {
        withUTF8(input) { ptr, len in
            consumeData(xt_yaml_validate(
                ptr, len,
                checkExpansion ? 1 : 0,
                UInt64(max(0, maxKeyBytes)),
                UInt64(max(0, maxOutputBytes)),
                UInt32(max(0, indent)),
                cancel
            ))
        }
    }

    static func yamlFormat(
        _ input: String,
        indent: Int,
        sortKeys: Bool,
        allowMultiDoc: Bool = false,
        maxKeyBytes: Int = 60 * 1024 * 1024,
        maxOutputBytes: Int = 60 * 1024 * 1024,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, text: String) {
        withUTF8(input) { ptr, len in
            consumeString(xt_yaml_format(
                ptr, len,
                UInt32(max(0, indent)),
                sortKeys ? 1 : 0,
                allowMultiDoc ? 1 : 0,
                UInt64(max(0, maxKeyBytes)),
                UInt64(max(0, maxOutputBytes)),
                cancel
            ))
        }
    }

    static func yamlToJSON(_ input: String, cancel: UnsafePointer<UInt8>? = nil) -> (code: Int32, text: String) {
        withUTF8(input) { ptr, len in
            consumeString(xt_yaml_to_json(ptr, len, cancel))
        }
    }

    // MARK: - XML & SQL

    static func xmlFormat(
        _ input: String,
        indent: Int,
        minify: Bool,
        maxOutputBytes: Int,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, text: String) {
        withUTF8(input) { ptr, len in
            consumeString(xt_xml_format(
                ptr, len,
                UInt32(max(0, indent)),
                minify ? 1 : 0,
                UInt64(max(0, maxOutputBytes)),
                cancel
            ))
        }
    }

    static func sqlFormat(
        _ input: String,
        indent: Int,
        uppercase: Bool,
        compact: Bool,
        maxOutputBytes: Int,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, text: String) {
        withUTF8(input) { ptr, len in
            consumeString(xt_sql_format(
                ptr, len,
                UInt32(max(0, indent)),
                uppercase ? 1 : 0,
                compact ? 1 : 0,
                UInt64(max(0, maxOutputBytes)),
                cancel
            ))
        }
    }

    // MARK: - Diff

    static func diffLines(
        left: String,
        right: String,
        ignoreWhitespace: Bool,
        ignoreCase: Bool,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, data: Data) {
        withUTF8(left) { lPtr, lLen in
            withUTF8(right) { rPtr, rLen in
                let buf = xt_diff_lines(
                    lPtr, lLen,
                    rPtr, rLen,
                    ignoreWhitespace ? 1 : 0,
                    ignoreCase ? 1 : 0,
                    cancel
                )
                return consumeData(buf)
            }
        }
    }

    static func diffAlignedFast(
        left: String,
        right: String,
        maxLines: Int,
        maxLCSCells: Int,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, data: Data) {
        withUTF8(left) { lPtr, lLen in
            withUTF8(right) { rPtr, rLen in
                let buf = xt_diff_aligned_fast(
                    lPtr, lLen,
                    rPtr, rLen,
                    UInt32(min(max(1, maxLines), Int(UInt32.max))),
                    UInt64(max(1, maxLCSCells)),
                    cancel
                )
                return consumeData(buf)
            }
        }
    }

    // MARK: - HTML Readability & Markdown

    public static func htmlReadability(html: String, baseURL: String) -> (code: Int32, json: String) {
        withUTF8(html) { hPtr, hLen in
            withUTF8(baseURL) { uPtr, uLen in
                let res = consumeString(xt_html_readability(hPtr, hLen, uPtr, uLen))
                return (code: res.code, json: res.text)
            }
        }
    }

    public static func markdownParseJSON(_ markdown: String, cancel: UnsafePointer<UInt8>? = nil) -> (code: Int32, json: String) {
        withUTF8(markdown) { ptr, len in
            let res = consumeString(xt_markdown_parse(ptr, len, cancel))
            return (code: res.code, json: res.text)
        }
    }

    // MARK: - Regex

    static func regexAnalyze(
        pattern: String,
        flags: String,
        text: String,
        maxMatches: Int,
        maxCaptures: Int,
        cancel: UnsafePointer<UInt8>? = nil
    ) -> (code: Int32, data: Data) {
        withUTF8(pattern) { pPtr, pLen in
            withUTF8(flags) { fPtr, fLen in
                withUTF8(text) { tPtr, tLen in
                    let buf = xt_regex_analyze(
                        pPtr, pLen,
                        fPtr, fLen,
                        tPtr, tLen,
                        UInt32(max(0, maxMatches)),
                        UInt32(max(0, maxCaptures)),
                        cancel
                    )
                    return consumeData(buf)
                }
            }
        }
    }

    // MARK: - Crypto & Base64

    static func hashAllParallel(_ bytes: [UInt8], cancel: UnsafePointer<UInt8>? = nil) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: 292)
        let rc: Int32 = bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                xt_hash_all_parallel(src.baseAddress, src.count, cancel, dst.baseAddress)
            }
        }
        return rc == 0 ? out : nil
    }

    static func sha3_512(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 64)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                xt_sha3_512(src.baseAddress, src.count, dst.baseAddress)
            }
        }
        return out
    }

    static func sha224(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 28)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                xt_sha224(src.baseAddress, src.count, dst.baseAddress)
            }
        }
        return out
    }

    static func ripemd160(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 20)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                xt_ripemd160(src.baseAddress, src.count, dst.baseAddress)
            }
        }
        return out
    }

    static func base64Encode(_ data: Data, urlSafe: Bool = false) -> String {
        data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return consumeString(xt_base64_encode(ptr, raw.count, urlSafe ? 1 : 0)).text
        }
    }

    static func base64Decode(_ text: String, urlSafe: Bool = false) -> Data? {
        let res = withUTF8(text) { ptr, len in
            consumeData(xt_base64_decode(ptr, len, urlSafe ? 1 : 0))
        }
        return res.code == 0 ? res.data : nil
    }

    static func stripASCIIWhitespace(_ text: String) -> String {
        withUTF8(text) { ptr, len in
            consumeString(xt_strip_ascii_whitespace(ptr, len)).text
        }
    }

    // MARK: - CSS Color

    static func colorFormatAll(x: Double, y: Double, z: Double, alpha: Double) -> String {
        consumeString(xt_color_format_all(x, y, z, alpha)).text
    }

    // MARK: - Text Statistics

    static func textStats(_ input: String, cancel: UnsafePointer<UInt8>? = nil) -> XtTextStats {
        withUTF8(input) { ptr, len in
            xt_text_stats(ptr, len, cancel)
        }
    }

    static func textStatsCancellable(
        _ input: String,
        shouldCancel: @Sendable () -> Bool
    ) -> XtTextStats {
        withoutActuallyEscaping(shouldCancel) { escapingClosure in
            var box = escapingClosure
            return withUnsafeMutablePointer(to: &box) { ctxPtr in
                let cb: XtCancelCallback = { rawCtx in
                    guard let rawCtx else { return 0 }
                    let fn = rawCtx.assumingMemoryBound(to: (@Sendable () -> Bool).self).pointee
                    return fn() ? 1 : 0
                }
                return withUTF8(input) { ptr, len in
                    xt_text_stats_cancellable(ptr, len, cb, UnsafeMutableRawPointer(ctxPtr))
                }
            }
        }
    }

    // MARK: - Image SIMD

    static func imageHasTransparencyRGBA8(
        ptr: UnsafePointer<UInt8>, pixelCount: Int, alphaOffset: UInt8
    ) -> Bool {
        xt_image_has_transparency_rgba8(ptr, pixelCount, alphaOffset) != 0
    }

    static func imageGrayscaleRGBA8(
        src: UnsafePointer<UInt8>, dst: UnsafeMutablePointer<UInt8>, pixelCount: Int
    ) {
        xt_image_grayscale_rgba8(src, dst, pixelCount)
    }

    // MARK: - Emoji zero-copy mmap search

    static func emojiSearchMmap(catalogData: Data, query: String, limit: Int) -> (truncated: Bool, indices: [Int])? {
        let res: (code: Int32, data: Data) = catalogData.withUnsafeBytes { catRaw in
            let catPtr = catRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return withUTF8(query) { qPtr, qLen in
                consumeData(xt_emoji_search_mmap(catPtr, catRaw.count, qPtr, qLen, UInt32(max(0, limit))))
            }
        }
        guard res.code == 0, res.data.count >= 5 else { return nil }
        return res.data.withUnsafeBytes { raw in
            let truncated = raw.load(fromByteOffset: 0, as: UInt8.self) != 0
            let count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 1, as: UInt32.self)))
            guard res.data.count >= 5 + count * 4 else { return nil }
            var indices = [Int]()
            indices.reserveCapacity(count)
            for i in 0..<count {
                let idx = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 5 + i * 4, as: UInt32.self)))
                indices.append(idx)
            }
            return (truncated, indices)
        }
    }
}
