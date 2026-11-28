import Foundation

public enum FaviconArtifactGroup: String, CaseIterable, Codable, Hashable, Sendable {
    case browser
    case apple
    case pwa
    case configuration

    public var displayName: String {
        switch self {
        case .browser: return "Browser"
        case .apple: return "Apple"
        case .pwa: return "PWA"
        case .configuration: return "Configuration"
        }
    }
}

public enum FaviconArtifactID: String, CaseIterable, Codable, Hashable, Sendable {
    case faviconICO = "favicon.ico"
    case appleTouchIcon = "apple-touch-icon.png"
    case webAppManifest192 = "web-app-manifest-192x192.png"
    case webAppManifest512 = "web-app-manifest-512x512.png"
    case siteWebManifest = "site.webmanifest"
}

public struct FaviconArtifact: Equatable, Identifiable, Sendable {
    public let id: FaviconArtifactID
    public let filename: String
    public let mediaType: String
    public let group: FaviconArtifactGroup
    public let purpose: String
    public let details: String
    public let data: Data
    public let previewSizes: [Int]

    public init(
        id: FaviconArtifactID,
        mediaType: String,
        group: FaviconArtifactGroup,
        purpose: String,
        details: String,
        data: Data,
        previewSizes: [Int] = []
    ) {
        self.id = id
        self.filename = id.rawValue
        self.mediaType = mediaType
        self.group = group
        self.purpose = purpose
        self.details = details
        self.data = data
        self.previewSizes = previewSizes
    }
}

public struct FaviconPackage: Equatable, Sendable {
    public let artifacts: [FaviconArtifact]
    public let htmlSnippet: String
    public let iconPreviews: [GeneratedIcon]

    public init(artifacts: [FaviconArtifact], htmlSnippet: String, iconPreviews: [GeneratedIcon]) {
        self.artifacts = artifacts
        self.htmlSnippet = htmlSnippet
        self.iconPreviews = iconPreviews
    }

    public var saveableArtifacts: [FaviconArtifact] { artifacts }

    public func artifact(_ id: FaviconArtifactID) -> FaviconArtifact? {
        artifacts.first { $0.id == id }
    }

    public func icon(size: Int) -> GeneratedIcon? {
        iconPreviews.first { $0.size == size }
    }
}

public enum FaviconPackageError: Error, Equatable, Sendable {
    case missingIcon(size: Int)
    case duplicateIcon(size: Int)
    case invalidIcon(size: Int)
    case integerOverflow
}

extension FaviconPackageError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .missingIcon(size): return "缺少 Favicon 的 \(size)×\(size) 图标。"
        case let .duplicateIcon(size): return "Favicon 包中重复出现 \(size)×\(size) 图标。"
        case let .invalidIcon(size): return "Favicon 图标尺寸无效：\(size)×\(size)。"
        case .integerOverflow: return "Favicon ICO 容器大小超出支持范围。"
        }
    }
}

public enum FaviconICOBuilder {
    public static let requiredSizes = [16, 32, 48]

    /// The PNG payloads are copied byte-for-byte. The builder deliberately
    /// does not decode or re-encode them, so the generated container remains
    /// deterministic and the image processor's existing resize semantics are
    /// preserved.
    public static func build(icons: [GeneratedIcon]) throws -> Data {
        let indexed = try indexFaviconIcons(icons, requiredSizes: requiredSizes)
        return try encode(indexed)
    }

    fileprivate static func encode(_ indexed: [Int: GeneratedIcon]) throws -> Data {
        let headerLength = 6
        let entryLength = 16
        let payloadOffset = headerLength + entryLength * requiredSizes.count

        var totalLength = payloadOffset
        for size in requiredSizes {
            guard let icon = indexed[size], icon.data.count <= Int(UInt32.max) else {
                throw FaviconPackageError.integerOverflow
            }
            let (next, overflow) = totalLength.addingReportingOverflow(icon.data.count)
            guard !overflow, next <= Int(UInt32.max) else {
                throw FaviconPackageError.integerOverflow
            }
            totalLength = next
        }

        var output = Data(capacity: totalLength)
        appendUInt16LE(0, to: &output)
        appendUInt16LE(1, to: &output)
        appendUInt16LE(UInt16(requiredSizes.count), to: &output)

        var offset = payloadOffset
        for size in requiredSizes {
            guard let icon = indexed[size],
                  let offset32 = UInt32(exactly: offset),
                  let length32 = UInt32(exactly: icon.data.count) else {
                throw FaviconPackageError.integerOverflow
            }
            output.append(UInt8(size))
            output.append(UInt8(size))
            output.append(0) // palette count
            output.append(0) // reserved
            appendUInt16LE(1, to: &output) // color planes
            appendUInt16LE(32, to: &output) // bits per pixel
            appendUInt32LE(length32, to: &output)
            appendUInt32LE(offset32, to: &output)
            offset += icon.data.count
        }

        for size in requiredSizes {
            guard let icon = indexed[size] else {
                fatalError("FaviconICOBuilder invariant broken: missing icon for size \(size)")
            }
            output.append(icon.data)
        }
        return output
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

public enum FaviconPackageBuilder {
    private static let appleTouchIconSize = 180
    private static let manifestIconSmallSize = 192
    private static let manifestIconLargeSize = 512

    public static let requiredSizes = FaviconICOBuilder.requiredSizes
        + [appleTouchIconSize, manifestIconSmallSize, manifestIconLargeSize]

    public static func build(icons: [GeneratedIcon]) throws -> FaviconPackage {
        let indexed = try indexFaviconIcons(icons, requiredSizes: requiredSizes)
        let ico = try FaviconICOBuilder.encode(indexed)
        let manifest = manifestText()
        guard let appleTouchIcon = indexed[appleTouchIconSize],
              let manifestIconSmall = indexed[manifestIconSmallSize],
              let manifestIconLarge = indexed[manifestIconLargeSize] else {
            fatalError("FaviconPackageBuilder invariant broken: missing required icon size")
        }
        let icoSizes = FaviconICOBuilder.requiredSizes
        let icoSizeDetails = icoSizes.map { "\($0)×\($0)" }.joined(separator: "、")
        let artifacts = [
            FaviconArtifact(
                id: .faviconICO,
                mediaType: "image/x-icon",
                group: .browser,
                purpose: "传统浏览器标签页与书签图标",
                details: "ICO 容器，内含 \(icoSizeDetails) PNG",
                data: ico,
                previewSizes: icoSizes
            ),
            FaviconArtifact(
                id: .appleTouchIcon,
                mediaType: "image/png",
                group: .apple,
                purpose: "Apple Touch Icon / iOS 主屏幕图标",
                details: "\(appleTouchIconSize)×\(appleTouchIconSize) PNG",
                data: appleTouchIcon.data,
                previewSizes: [appleTouchIconSize]
            ),
            FaviconArtifact(
                id: .webAppManifest192,
                mediaType: "image/png",
                group: .pwa,
                purpose: "普通 Web App 图标",
                details: "\(manifestIconSmallSize)×\(manifestIconSmallSize) PNG，purpose 为 any",
                data: manifestIconSmall.data,
                previewSizes: [manifestIconSmallSize]
            ),
            FaviconArtifact(
                id: .webAppManifest512,
                mediaType: "image/png",
                group: .pwa,
                purpose: "普通 Web App 大尺寸图标",
                details: "\(manifestIconLargeSize)×\(manifestIconLargeSize) PNG，purpose 为 any",
                data: manifestIconLarge.data,
                previewSizes: [manifestIconLargeSize]
            ),
            FaviconArtifact(
                id: .siteWebManifest,
                mediaType: "application/manifest+json",
                group: .configuration,
                purpose: "图标清单配置",
                details: "只包含 \(manifestIconSmallSize)/\(manifestIconLargeSize) 图标，不是完整 PWA manifest",
                data: Data(manifest.utf8)
            )
        ]
        let iconPreviews = requiredSizes.map { size -> GeneratedIcon in
            guard let icon = indexed[size] else {
                fatalError("FaviconPackageBuilder invariant broken: missing icon for size \(size)")
            }
            return icon
        }
        return FaviconPackage(
            artifacts: artifacts,
            htmlSnippet: htmlSnippet,
            iconPreviews: iconPreviews
        )
    }

    public static let htmlSnippet = """
<link rel="icon" href="/\(FaviconArtifactID.faviconICO.rawValue)" sizes="any">
<link rel="apple-touch-icon" href="/\(FaviconArtifactID.appleTouchIcon.rawValue)">
<link rel="manifest" href="/\(FaviconArtifactID.siteWebManifest.rawValue)">
"""

    public static func sourceWarning(metadata: ImageMetadata) -> String? {
        var reasons: [String] = []
        if metadata.hasAlpha || metadata.transparency != .opaque {
            reasons.append("源图片含透明区域")
        }
        if metadata.pixelWidth != metadata.pixelHeight {
            reasons.append("源图片不是正方形，生成结果会以透明画布居中")
        }
        guard !reasons.isEmpty else { return nil }
        return reasons.joined(separator: "；") + "。Apple Touch 外观请在真实设备或不透明背景下确认。"
    }

    private static func manifestText() -> String {
        """
{
  "icons": [
    {
      "src": "/\(FaviconArtifactID.webAppManifest192.rawValue)",
      "sizes": "\(manifestIconSmallSize)x\(manifestIconSmallSize)",
      "type": "image/png",
      "purpose": "any"
    },
    {
      "src": "/\(FaviconArtifactID.webAppManifest512.rawValue)",
      "sizes": "\(manifestIconLargeSize)x\(manifestIconLargeSize)",
      "type": "image/png",
      "purpose": "any"
    }
  ]
}
"""
    }
}

private func indexFaviconIcons(_ icons: [GeneratedIcon], requiredSizes: [Int]) throws -> [Int: GeneratedIcon] {
    var indexed: [Int: GeneratedIcon] = [:]
    for icon in icons {
        guard requiredSizes.contains(icon.size) else { continue }
        guard icon.pixelWidth == icon.size, icon.pixelHeight == icon.size, icon.format == .png else {
            throw FaviconPackageError.invalidIcon(size: icon.size)
        }
        guard indexed[icon.size] == nil else {
            throw FaviconPackageError.duplicateIcon(size: icon.size)
        }
        indexed[icon.size] = icon
    }
    for size in requiredSizes where indexed[size] == nil {
        throw FaviconPackageError.missingIcon(size: size)
    }
    return indexed
}
