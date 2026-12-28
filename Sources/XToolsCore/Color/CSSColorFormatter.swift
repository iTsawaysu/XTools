import Foundation

public enum CSSColorFormatGroup: String, Equatable, Sendable {
    case common
    case perceptual
    case extended
}

public enum CSSColorMappingStatus: Equatable, Sendable {
    case original
    case mappedToSRGB
}

public struct CSSColorFormattedValue: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let text: String
    public let group: CSSColorFormatGroup
    public let mappingStatus: CSSColorMappingStatus

    public init(id: String, label: String, text: String, group: CSSColorFormatGroup, mappingStatus: CSSColorMappingStatus) {
        self.id = id
        self.label = label
        self.text = text
        self.group = group
        self.mappingStatus = mappingStatus
    }
}

public enum CSSColorFormatter {
    private static let formatSpecs: [(id: String, label: String, group: CSSColorFormatGroup)] = [
        ("hex", "HEX", .common),
        ("rgb", "RGB", .common),
        ("hsl", "HSL", .common),
        ("hwb", "HWB", .common),
        ("lab", "Lab", .perceptual),
        ("lch", "LCH", .perceptual),
        ("oklab", "OKLab", .perceptual),
        ("oklch", "OKLCH", .perceptual),
        ("color-srgb", "sRGB", .extended),
        ("color-srgb-linear", "sRGB Linear", .extended),
        ("color-display-p3", "Display P3", .extended),
        ("color-display-p3-linear", "Display P3 Linear", .extended),
        ("color-a98-rgb", "A98 RGB", .extended),
        ("color-prophoto-rgb", "ProPhoto RGB", .extended),
        ("color-rec2020", "Rec. 2020", .extended),
        ("color-xyz-d50", "XYZ D50", .extended),
        ("color-xyz-d65", "XYZ D65", .extended)
    ]

    public static func values(for color: CSSColor) -> [CSSColorFormattedValue] {
        var raw = RustCoreBridge.colorFormatAll(
            x: color.xyzD65.x,
            y: color.xyzD65.y,
            z: color.xyzD65.z,
            alpha: color.alpha
        )
        return raw.withUTF8 { bytes -> [CSSColorFormattedValue] in
            let n = bytes.count
            guard n >= 2 else { return fallbackValues(for: color) }
            var lineRanges: [(Int, Int)] = []
            lineRanges.reserveCapacity(18)
            var start = 0
            for i in 0..<n {
                if bytes[i] == 0x0A {
                    lineRanges.append((start, i))
                    start = i + 1
                    if lineRanges.count == 18 { break }
                }
            }
            if lineRanges.count < 18 && start < n {
                lineRanges.append((start, n))
            }
            guard lineRanges.count >= 18 else {
                return fallbackValues(for: color)
            }
            let r0 = lineRanges[0]
            let mapped: CSSColorMappingStatus = (r0.1 - r0.0 == 1 && bytes[r0.0] == 0x31) ? .mappedToSRGB : .original
            var result: [CSSColorFormattedValue] = []
            result.reserveCapacity(17)
            for idx in 0..<17 {
                let spec = formatSpecs[idx]
                let rng = lineRanges[idx + 1]
                result.append(CSSColorFormattedValue(
                    id: spec.id,
                    label: spec.label,
                    text: String(decoding: bytes[rng.0..<rng.1], as: UTF8.self),
                    group: spec.group,
                    mappingStatus: spec.group == .common ? mapped : .original
                ))
            }
            return result
        }
    }

    static func inputText(
        for color: CSSColor,
        family: CSSColorSyntaxFamily,
        predefinedSpace: CSSColorSpace? = nil
    ) -> String {
        let mapped = CSSColorGamutMapping.sRGB(for: color)
        switch family {
        case .hex: return hex(mapped)
        case .rgb, .named: return rgb(mapped)
        case .hsl: return hsl(mapped)
        case .hwb: return hwb(mapped)
        case .lab: return lab(color)
        case .lch: return lch(color)
        case .oklab: return oklab(color)
        case .oklch: return oklch(color)
        case .color: return colorFunction(color, space: predefinedSpace ?? .displayP3)
        }
    }

    private static let extendedSpaces: [CSSColorSpace] = [
        .sRGB, .sRGBLinear, .displayP3, .displayP3Linear, .a98RGB,
        .proPhotoRGB, .rec2020, .xyzD50, .xyzD65
    ]

    private static func fallbackValues(for color: CSSColor) -> [CSSColorFormattedValue] {
        let mapped = CSSColorGamutMapping.sRGB(for: color)
        let mapping: CSSColorMappingStatus = mapped.wasMapped ? .mappedToSRGB : .original
        var result = [
            CSSColorFormattedValue(id: "hex", label: "HEX", text: hex(mapped), group: .common, mappingStatus: mapping),
            CSSColorFormattedValue(id: "rgb", label: "RGB", text: rgb(mapped), group: .common, mappingStatus: mapping),
            CSSColorFormattedValue(id: "hsl", label: "HSL", text: hsl(mapped), group: .common, mappingStatus: mapping),
            CSSColorFormattedValue(id: "hwb", label: "HWB", text: hwb(mapped), group: .common, mappingStatus: mapping),
            CSSColorFormattedValue(id: "lab", label: "Lab", text: lab(color), group: .perceptual, mappingStatus: .original),
            CSSColorFormattedValue(id: "lch", label: "LCH", text: lch(color), group: .perceptual, mappingStatus: .original),
            CSSColorFormattedValue(id: "oklab", label: "OKLab", text: oklab(color), group: .perceptual, mappingStatus: .original),
            CSSColorFormattedValue(id: "oklch", label: "OKLCH", text: oklch(color), group: .perceptual, mappingStatus: .original)
        ]
        for (idx, space) in extendedSpaces.enumerated() {
            let spec = formatSpecs[8 + idx]
            result.append(CSSColorFormattedValue(
                id: spec.id,
                label: spec.label,
                text: colorFunction(color, space: space),
                group: .extended,
                mappingStatus: .original
            ))
        }
        return result
    }

    private static let hexChars: [UInt8] = Array("0123456789ABCDEF".utf8)

    private static func hex(_ mapped: CSSMappedSRGB) -> String {
        let r = Int((min(max(mapped.components.x, 0), 1) * 255).rounded())
        let g = Int((min(max(mapped.components.y, 0), 1) * 255).rounded())
        let b = Int((min(max(mapped.components.z, 0), 1) * 255).rounded())
        let hasAlpha = mapped.alpha < 1 - 1e-12
        var bytes: [UInt8] = [
            0x23,
            hexChars[(r >> 4) & 0xF], hexChars[r & 0xF],
            hexChars[(g >> 4) & 0xF], hexChars[g & 0xF],
            hexChars[(b >> 4) & 0xF], hexChars[b & 0xF]
        ]
        if hasAlpha {
            let a = Int((min(max(mapped.alpha, 0), 1) * 255).rounded())
            bytes.append(hexChars[(a >> 4) & 0xF])
            bytes.append(hexChars[a & 0xF])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func rgb(_ mapped: CSSMappedSRGB) -> String {
        "rgb(\(decimal(min(max(mapped.components.x, 0), 1) * 255, digits: 4)) \(decimal(min(max(mapped.components.y, 0), 1) * 255, digits: 4)) \(decimal(min(max(mapped.components.z, 0), 1) * 255, digits: 4))\(alphaSuffix(mapped.alpha)))"
    }

    private static func hsl(_ mapped: CSSMappedSRGB) -> String {
        let components = CSSColorMath.hslFromSRGB(mapped.components)
        return hsl(components: components, alpha: mapped.alpha)
    }

    static func hsl(components: SIMD3<Double>, alpha: Double) -> String {
        "hsl(\(decimal(components.x, digits: 4)) \(decimal(components.y, digits: 4))% \(decimal(components.z, digits: 4))%\(alphaSuffix(alpha)))"
    }

    private static func hwb(_ mapped: CSSMappedSRGB) -> String {
        let components = CSSColorMath.hwbFromSRGB(mapped.components)
        return "hwb(\(decimal(components.x, digits: 4)) \(decimal(components.y, digits: 4))% \(decimal(components.z, digits: 4))%\(alphaSuffix(mapped.alpha)))"
    }

    private static func lab(_ color: CSSColor) -> String {
        let components = color.components(in: .lab)
        return "lab(\(decimal(components.x)) \(decimal(components.y)) \(decimal(components.z))\(alphaSuffix(color.alpha)))"
    }

    private static func lch(_ color: CSSColor) -> String {
        let components = color.components(in: .lch)
        return "lch(\(decimal(components.x)) \(decimal(components.y)) \(decimal(components.z))\(alphaSuffix(color.alpha)))"
    }

    private static func oklab(_ color: CSSColor) -> String {
        let components = color.components(in: .oklab)
        return "oklab(\(decimal(components.x)) \(decimal(components.y)) \(decimal(components.z))\(alphaSuffix(color.alpha)))"
    }

    private static func oklch(_ color: CSSColor) -> String {
        let components = color.components(in: .oklch)
        return "oklch(\(decimal(components.x)) \(decimal(components.y)) \(decimal(components.z))\(alphaSuffix(color.alpha)))"
    }

    private static func colorFunction(_ color: CSSColor, space: CSSColorSpace) -> String {
        let components = color.components(in: space)
        return "color(\(space.rawValue) \(decimal(components.x)) \(decimal(components.y)) \(decimal(components.z))\(alphaSuffix(color.alpha)))"
    }

    private static func alphaSuffix(_ alpha: Double) -> String {
        alpha < 1 - 1e-12 ? " / \(decimal(alpha, digits: 6))" : ""
    }

    /// Zero-Locale integer fixed-point decimal formatter (eliminates en_US_POSIX + String(format:))
    private static func decimal(_ value: Double, digits: Int = 7) -> String {
        guard value.isFinite else { return "0" }
        let scale: Double
        switch digits {
        case 4: scale = 10_000
        case 6: scale = 1_000_000
        case 7: scale = 10_000_000
        default: scale = pow(10, Double(digits))
        }
        let threshold = 0.5 / scale
        let normalized = abs(value) < threshold ? 0.0 : value
        let neg = normalized < 0
        let absVal = abs(normalized)
        guard absVal < 1e9 else { return String(normalized) }
        let scaled = UInt64(floor(absVal * scale + 0.5))
        if scaled == 0 { return "0" }
        let scaleU = UInt64(scale)
        let intPart = scaled / scaleU
        var fracPart = scaled % scaleU
        if fracPart == 0 {
            return neg ? "-\(intPart)" : "\(intPart)"
        }
        var fracDigits = [UInt8](repeating: 0x30, count: digits)
        for i in stride(from: digits - 1, through: 0, by: -1) {
            fracDigits[i] = 0x30 &+ UInt8(fracPart % 10)
            fracPart /= 10
        }
        var end = digits
        while end > 0 && fracDigits[end - 1] == 0x30 { end -= 1 }
        let fracStr = String(decoding: fracDigits[..<end], as: UTF8.self)
        return neg ? "-\(intPart).\(fracStr)" : "\(intPart).\(fracStr)"
    }
}
