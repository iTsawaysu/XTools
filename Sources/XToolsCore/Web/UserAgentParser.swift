import Foundation

public enum UserAgentParser {
    public enum ValidationIssue: LocalizedError, Equatable, Sendable {
        case containsControlCharacter
        case missingProductToken

        public var errorDescription: String? {
            switch self {
            case .containsControlCharacter:
                return "User-Agent 不能包含控制字符。"
            case .missingProductToken:
                return "User-Agent 缺少 product/version 结构。"
            }
        }
    }

    public struct Result: Equatable {
        public let browser: String
        public let browserVersion: String
        public let os: String
        public let osVersion: String
        public let device: String

        public init(browser: String, browserVersion: String, os: String, osVersion: String, device: String) {
            self.browser = browser
            self.browserVersion = browserVersion
            self.os = os
            self.osVersion = osVersion
            self.device = device
        }
    }

    private static let unknown = "(未知)"

    private static let httpTokenTable: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for b in UInt8(ascii: "0")...UInt8(ascii: "9") { t[Int(b)] = 1 }
        for b in UInt8(ascii: "A")...UInt8(ascii: "Z") { t[Int(b)] = 1 }
        for b in UInt8(ascii: "a")...UInt8(ascii: "z") { t[Int(b)] = 1 }
        for b in "!#$%&'*+-.^_`|~".utf8 { t[Int(b)] = 1 }
        return t
    }()

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    @inline(__always)
    private static func matchesAt(
        _ bytes: UnsafeBufferPointer<UInt8>,
        pos: Int,
        end: Int,
        _ needle: StaticString
    ) -> Bool {
        let len = needle.utf8CodeUnitCount
        guard pos + len <= end else { return false }
        return needle.withUTF8Buffer { nb in
            var k = 0
            while k < len {
                if asciiLower(bytes[pos + k]) != nb[k] { return false }
                k += 1
            }
            return true
        }
    }

    @inline(__always)
    private static func readVersion(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        end: Int,
        allowUnderscore: Bool
    ) -> (Int, Int)? {
        var vEnd = start
        while vEnd < end {
            let b = bytes[vEnd]
            if (b >= 0x30 && b <= 0x39) || (allowUnderscore ? b == 0x5F : b == 0x2E) {
                vEnd += 1
            } else {
                break
            }
        }
        return vEnd > start ? (start, vEnd) : nil
    }

    @inline(__always)
    private static func materializeVersion(
        _ bytes: UnsafeBufferPointer<UInt8>,
        span: (Int, Int)?,
        replaceUnderscore: Bool = false
    ) -> String {
        guard let (s, e) = span else { return unknown }
        let len = e - s
        if replaceUnderscore {
            return String(unsafeUninitializedCapacity: len) { out in
                for i in 0..<len {
                    let b = bytes[s + i]
                    out[i] = b == 0x5F ? 0x2E : b
                }
                return len
            }
        }
        return String(decoding: bytes[s..<e], as: UTF8.self)
    }

    private static func trimmedByteRange(in bytes: UnsafeBufferPointer<UInt8>) -> (Int, Int)? {
        let count = bytes.count
        var start = 0
        var end = count
        while start < end && isASCIIWhitespace(bytes[start]) { start += 1 }
        while end > start && isASCIIWhitespace(bytes[end - 1]) { end -= 1 }
        if start < end && (bytes[start] >= 0x80 || bytes[end - 1] >= 0x80) {
            return nil
        }
        return (start, end)
    }

    public static func parse(_ userAgent: String) -> Result? {
        var mutable = userAgent
        if let fast = mutable.withUTF8({ bytes -> Result?? in
            guard let (start, end) = trimmedByteRange(in: bytes) else { return nil }
            return parseSpanSinglePass(bytes: bytes, start: start, end: end)
        }) {
            return fast
        }
        var trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.withUTF8 { bytes in
            parseSpanSinglePass(bytes: bytes, start: 0, end: bytes.count)
        }
    }

    private static func parseSpanSinglePass(
        bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Result? {
        guard start < end else { return nil }

        var productHasChar = false
        var isReadingVersion = false
        var versionStartsWithDigit = false
        var versionHasChar = false
        var foundProduct = false

        var hasEdge = false
        var hasOpera = false
        var hasFirefox = false
        var hasChrome = false
        var hasChromeWord = false
        var hasSafari = false

        var hasWindowsNT = false
        var winPreset: UInt8 = 0
        var hasIPhone = false
        var hasIPad = false
        var hasIPod = false
        var hasAndroid = false
        var hasMacOSX = false
        var hasLinux = false
        var hasMobile = false
        var hasTablet = false

        var vEdg: (Int, Int)?
        var vEdgiOS: (Int, Int)?
        var vEdgA: (Int, Int)?
        var vOPR: (Int, Int)?
        var vOPiOS: (Int, Int)?
        var vOpera: (Int, Int)?
        var vVersion: (Int, Int)?
        var vFirefox: (Int, Int)?
        var vFxiOS: (Int, Int)?
        var vChrome: (Int, Int)?
        var vCriOS: (Int, Int)?
        var vChromium: (Int, Int)?
        var vWindowsNT: (Int, Int)?
        var vIOSCPU: (Int, Int)?
        var vIOSLikeMac: (Int, Int)?
        var vAndroid: (Int, Int)?
        var vMacOSX: (Int, Int)?

        let valid: Bool = httpTokenTable.withUnsafeBufferPointer { table in
            var i = start
            while i < end {
                let b = bytes[i]
                if b < 0x20 || b == 0x7F {
                    return false
                }
                if !foundProduct {
                    if table[Int(b)] == 1 {
                        if isReadingVersion {
                            if !versionHasChar { versionStartsWithDigit = (b >= 0x30 && b <= 0x39) }
                            versionHasChar = true
                        } else {
                            productHasChar = true
                        }
                    } else if b == 0x2F, productHasChar, !isReadingVersion {
                        isReadingVersion = true
                    } else {
                        if productHasChar && isReadingVersion && versionStartsWithDigit && versionHasChar {
                            foundProduct = true
                        }
                        productHasChar = false
                        isReadingVersion = false
                        versionStartsWithDigit = false
                        versionHasChar = false
                    }
                }

                if i + 1 < end {
                    let lb = asciiLower(b)
                    let b1 = asciiLower(bytes[i + 1])
                    switch lb {
                    case 0x65:
                        if b1 == 0x64 {
                            if matchesAt(bytes, pos: i, end: end, "edg/") {
                                hasEdge = true
                                if vEdg == nil { vEdg = readVersion(bytes, from: i + 4, end: end, allowUnderscore: false) }
                            } else if matchesAt(bytes, pos: i, end: end, "edgios/") {
                                hasEdge = true
                                if vEdgiOS == nil { vEdgiOS = readVersion(bytes, from: i + 7, end: end, allowUnderscore: false) }
                            } else if matchesAt(bytes, pos: i, end: end, "edga/") {
                                hasEdge = true
                                if vEdgA == nil { vEdgA = readVersion(bytes, from: i + 5, end: end, allowUnderscore: false) }
                            }
                        }
                    case 0x6F:
                        if b1 == 0x70 {
                            if matchesAt(bytes, pos: i, end: end, "opr/") {
                                hasOpera = true
                                if vOPR == nil { vOPR = readVersion(bytes, from: i + 4, end: end, allowUnderscore: false) }
                            } else if matchesAt(bytes, pos: i, end: end, "opera/") {
                                hasOpera = true
                                if vOpera == nil { vOpera = readVersion(bytes, from: i + 6, end: end, allowUnderscore: false) }
                            } else if matchesAt(bytes, pos: i, end: end, "opios/") {
                                hasOpera = true
                                if vOPiOS == nil { vOPiOS = readVersion(bytes, from: i + 6, end: end, allowUnderscore: false) }
                            }
                        } else if b1 == 0x73 && vIOSLikeMac == nil && i + 2 < end && bytes[i + 2] == 0x20 {
                            if let span = readVersion(bytes, from: i + 3, end: end, allowUnderscore: true),
                               matchesAt(bytes, pos: span.1, end: end, " like mac os x") {
                                vIOSLikeMac = span
                            }
                        }
                    case 0x66:
                        if b1 == 0x69 {
                            if matchesAt(bytes, pos: i, end: end, "firefox/") {
                                hasFirefox = true
                                if vFirefox == nil { vFirefox = readVersion(bytes, from: i + 8, end: end, allowUnderscore: false) }
                            }
                        } else if b1 == 0x78 {
                            if matchesAt(bytes, pos: i, end: end, "fxios/") {
                                hasFirefox = true
                                if vFxiOS == nil { vFxiOS = readVersion(bytes, from: i + 6, end: end, allowUnderscore: false) }
                            }
                        }
                    case 0x63:
                        if b1 == 0x68 {
                            if matchesAt(bytes, pos: i, end: end, "chrome") {
                                hasChromeWord = true
                                if i + 6 < end && bytes[i + 6] == 0x2F {
                                    hasChrome = true
                                    if vChrome == nil { vChrome = readVersion(bytes, from: i + 7, end: end, allowUnderscore: false) }
                                }
                            } else if matchesAt(bytes, pos: i, end: end, "chromium/") {
                                hasChrome = true
                                if vChromium == nil { vChromium = readVersion(bytes, from: i + 9, end: end, allowUnderscore: false) }
                            }
                        } else if b1 == 0x72 {
                            if matchesAt(bytes, pos: i, end: end, "crios/") {
                                hasChrome = true
                                if vCriOS == nil { vCriOS = readVersion(bytes, from: i + 6, end: end, allowUnderscore: false) }
                            }
                        } else if b1 == 0x70 && vIOSCPU == nil {
                            if matchesAt(bytes, pos: i, end: end, "cpu iphone os ") {
                                vIOSCPU = readVersion(bytes, from: i + 14, end: end, allowUnderscore: true)
                            } else if matchesAt(bytes, pos: i, end: end, "cpu os ") {
                                vIOSCPU = readVersion(bytes, from: i + 7, end: end, allowUnderscore: true)
                            }
                        }
                    case 0x73:
                        if !hasSafari && b1 == 0x61 && matchesAt(bytes, pos: i, end: end, "safari/") {
                            hasSafari = true
                        }
                    case 0x76:
                        if vVersion == nil && b1 == 0x65 && matchesAt(bytes, pos: i, end: end, "version/") {
                            vVersion = readVersion(bytes, from: i + 8, end: end, allowUnderscore: false)
                        }
                    case 0x77:
                        if b1 == 0x69 && matchesAt(bytes, pos: i, end: end, "windows nt") {
                            hasWindowsNT = true
                            if matchesAt(bytes, pos: i, end: end, "windows nt 10.0") {
                                winPreset = 4
                            } else if winPreset < 3 && matchesAt(bytes, pos: i, end: end, "windows nt 6.3") {
                                winPreset = 3
                            } else if winPreset < 2 && matchesAt(bytes, pos: i, end: end, "windows nt 6.2") {
                                winPreset = 2
                            } else if winPreset < 1 && matchesAt(bytes, pos: i, end: end, "windows nt 6.1") {
                                winPreset = 1
                            }
                            if vWindowsNT == nil && i + 10 < end && bytes[i + 10] == 0x20 {
                                vWindowsNT = readVersion(bytes, from: i + 11, end: end, allowUnderscore: false)
                            }
                        }
                    case 0x69:
                        if b1 == 0x70 {
                            if !hasIPhone && matchesAt(bytes, pos: i, end: end, "iphone") { hasIPhone = true }
                            else if !hasIPad && matchesAt(bytes, pos: i, end: end, "ipad") { hasIPad = true }
                            else if !hasIPod && matchesAt(bytes, pos: i, end: end, "ipod") { hasIPod = true }
                        }
                    case 0x61:
                        if b1 == 0x6E && matchesAt(bytes, pos: i, end: end, "android") {
                            hasAndroid = true
                            if vAndroid == nil && i + 7 < end && bytes[i + 7] == 0x20 {
                                vAndroid = readVersion(bytes, from: i + 8, end: end, allowUnderscore: false)
                            }
                        }
                    case 0x6D:
                        if b1 == 0x61 {
                            if matchesAt(bytes, pos: i, end: end, "mac os x") {
                                hasMacOSX = true
                                if vMacOSX == nil && i + 8 < end && bytes[i + 8] == 0x20 {
                                    vMacOSX = readVersion(bytes, from: i + 9, end: end, allowUnderscore: true)
                                }
                            }
                        } else if b1 == 0x6F && !hasMobile && matchesAt(bytes, pos: i, end: end, "mobile") {
                            hasMobile = true
                        }
                    case 0x6C:
                        if !hasLinux && b1 == 0x69 && matchesAt(bytes, pos: i, end: end, "linux") { hasLinux = true }
                    case 0x74:
                        if !hasTablet && b1 == 0x61 && matchesAt(bytes, pos: i, end: end, "tablet") { hasTablet = true }
                    default:
                        break
                    }
                }

                i += 1
            }
            return foundProduct || (productHasChar && isReadingVersion && versionStartsWithDigit && versionHasChar)
        }

        guard valid else { return nil }

        let browser: String
        let browserVersion: String
        if hasEdge {
            browser = "Microsoft Edge"
            browserVersion = materializeVersion(bytes, span: vEdg ?? vEdgiOS ?? vEdgA)
        } else if hasOpera {
            browser = "Opera"
            browserVersion = materializeVersion(bytes, span: vOPR ?? vOPiOS ?? vVersion ?? vOpera)
        } else if hasFirefox {
            browser = "Mozilla Firefox"
            browserVersion = materializeVersion(bytes, span: vFirefox ?? vFxiOS)
        } else if hasChrome {
            browser = "Google Chrome"
            browserVersion = materializeVersion(bytes, span: vChrome ?? vCriOS ?? vChromium)
        } else if hasSafari && !hasChromeWord {
            browser = "Apple Safari"
            browserVersion = materializeVersion(bytes, span: vVersion)
        } else {
            browser = unknown
            browserVersion = unknown
        }

        let os: String
        let osVersion: String
        if hasWindowsNT {
            os = "Windows"
            switch winPreset {
            case 4: osVersion = "10"
            case 3: osVersion = "8.1"
            case 2: osVersion = "8"
            case 1: osVersion = "7"
            default: osVersion = materializeVersion(bytes, span: vWindowsNT)
            }
        } else if hasIPhone || hasIPad {
            os = "iOS"
            osVersion = materializeVersion(bytes, span: vIOSCPU ?? vIOSLikeMac, replaceUnderscore: true)
        } else if hasAndroid {
            os = "Android"
            osVersion = materializeVersion(bytes, span: vAndroid)
        } else if hasMacOSX {
            os = "macOS"
            osVersion = materializeVersion(bytes, span: vMacOSX, replaceUnderscore: true)
        } else if hasLinux {
            os = "Linux"
            osVersion = unknown
        } else {
            os = unknown
            osVersion = unknown
        }

        let device: String
        if hasIPad || hasTablet || (hasAndroid && !hasMobile) {
            device = "Tablet"
        } else if hasMobile || hasIPhone || hasIPod || hasAndroid {
            device = "Mobile"
        } else if browser != unknown, os == "Windows" || os == "macOS" || os == "Linux" {
            device = "Desktop"
        } else {
            device = unknown
        }

        return Result(browser: browser, browserVersion: browserVersion, os: os, osVersion: osVersion, device: device)
    }

    public static func validationIssue(_ userAgent: String) -> ValidationIssue? {
        var mutable = userAgent
        if let fast = mutable.withUTF8({ bytes -> ValidationIssue?? in
            guard let (start, end) = trimmedByteRange(in: bytes) else { return nil }
            guard start < end else { return .some(nil) }
            return .some(validateBytes(bytes, start: start, end: end))
        }) {
            return fast
        }
        var trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.withUTF8 { bytes in
            validateBytes(bytes, start: 0, end: bytes.count)
        }
    }

    private static func validateBytes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> ValidationIssue? {
        var productHasChar = false
        var isReadingVersion = false
        var versionStartsWithDigit = false
        var versionHasChar = false
        var foundProduct = false

        return httpTokenTable.withUnsafeBufferPointer { table in
            var i = start
            while i < end {
                let b = bytes[i]
                if b < 0x20 || b == 0x7F { return .containsControlCharacter }
                if !foundProduct {
                    if table[Int(b)] == 1 {
                        if isReadingVersion {
                            if !versionHasChar { versionStartsWithDigit = (b >= 0x30 && b <= 0x39) }
                            versionHasChar = true
                        } else {
                            productHasChar = true
                        }
                    } else if b == 0x2F, productHasChar, !isReadingVersion {
                        isReadingVersion = true
                    } else {
                        if productHasChar && isReadingVersion && versionStartsWithDigit && versionHasChar {
                            foundProduct = true
                        }
                        productHasChar = false
                        isReadingVersion = false
                        versionStartsWithDigit = false
                        versionHasChar = false
                    }
                }
                i += 1
            }
            if foundProduct || (productHasChar && isReadingVersion && versionStartsWithDigit && versionHasChar) {
                return nil
            }
            return .missingProductToken
        }
    }
}
