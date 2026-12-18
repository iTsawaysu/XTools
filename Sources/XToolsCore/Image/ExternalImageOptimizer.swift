import Foundation

public protocol ExternalImageOptimizing: Sendable {
    /// 指示外部优化器是否可能处理有损格式（如 JPEG/HEIC/WebP/AVIF）。
    /// 返回 `false` 时，`ImageProcessor.compress` 可安全跳过中间冗余质量档，直取目标质量下界。
    var supportsLossyFormats: Bool { get }
    func optimize(_ data: Data, format: ImageFileFormat, lossy: Bool) -> Data?
}

public extension ExternalImageOptimizing {
    var supportsLossyFormats: Bool { true }
}

public struct NoExternalImageOptimizer: ExternalImageOptimizing {
    public var supportsLossyFormats: Bool { false }

    public init() {}

    public func optimize(_ data: Data, format: ImageFileFormat, lossy: Bool) -> Data? {
        nil
    }
}

public protocol ImageOptimizerToolLocating: Sendable {
    var pngquantPath: String? { get }
    var oxipngPath: String? { get }
}

public struct FileSystemImageOptimizerToolLocator: ImageOptimizerToolLocating {
    private let searchDirectories: [String]

    public init(searchDirectories: [String]) {
        self.searchDirectories = searchDirectories
    }

    public var pngquantPath: String? { resolve("pngquant") }
    public var oxipngPath: String? { resolve("oxipng") }

    private func resolve(_ name: String) -> String? {
        for directory in searchDirectories {
            let candidate = (directory as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
