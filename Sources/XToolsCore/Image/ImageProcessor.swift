import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers


public enum ImageProcessor {
    public static let highFidelityEncodingQuality: Double = 1.0
    public static let watermarkFallbackLossyQuality: Double = 0.92

    /// Longest edge of bounded transparency thumbnails. Images with no more
    /// than this squared pixel count are scanned at their original dimensions.
    public static let inspectTransparencyProbeMaxPixelLength = 2_048

    public static func inspect(data: Data, filenameExtension: String?) throws -> ImageMetadata {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let properties = try imageProperties(from: source)
        try ImageProcessingBudget.validateDimensions(width: properties.width, height: properties.height)

        // Fast path: ImageIO reports no alpha → skip decode and pixel scan.
        if properties.hasAlpha == false {
            return ImageMetadata(
                format: detectedFormat(source: source, filenameExtension: filenameExtension),
                pixelWidth: properties.width,
                pixelHeight: properties.height,
                byteCount: data.count,
                hasAlpha: false,
                transparency: .opaque
            )
        }

        // A long, narrow image can fit the pixel budget without downsampling.
        // A thumbnail can reveal transparency, but quantization can hide a tiny
        // transparent region, so it cannot prove the original is fully opaque.
        let fullScanPixelLimit = inspectTransparencyProbeMaxPixelLength * inspectTransparencyProbeMaxPixelLength
        let pixelCount = properties.width * properties.height // validated above
        let probeLimit = pixelCount > fullScanPixelLimit ? inspectTransparencyProbeMaxPixelLength : nil
        let decoded = try makeImage(from: source, maxPixelLength: probeLimit)
        let hasAlpha = properties.hasAlpha ?? decoded.image.hasAlpha
        let sampledTransparency = try transparencyState(for: decoded.image)
        let transparency: ImageTransparencyState = decoded.wasResized && sampledTransparency == .opaque
            ? .unknown : sampledTransparency

        return ImageMetadata(
            format: detectedFormat(source: source, filenameExtension: filenameExtension),
            pixelWidth: properties.width,
            pixelHeight: properties.height,
            byteCount: data.count,
            hasAlpha: hasAlpha,
            transparency: transparency
        )
    }

    public static func previewImageData(data: Data, maxPixelLength: Int = 1024) throws -> Data {
        let image = try previewCGImage(data: data, maxPixelLength: maxPixelLength)
        try checkCancellation()
        return try encode(image: image, format: .png, quality: nil, fastPNG: true)
    }

    public static func previewCGImage(data: Data, maxPixelLength: Int = 1024) throws -> CGImage {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let properties = try imageProperties(from: source)
        try ImageProcessingBudget.validateDimensions(width: properties.width, height: properties.height)
        let decoded = try makeImage(from: source, maxPixelLength: maxPixelLength)
        try checkCancellation()
        return decoded.image
    }

    /// 单遍 `CGImageSource` 同时完成元数据检查、透明探测与有界预览 `CGImage` 解码，
    /// 供导入流程直接送入 `NSImage(cgImage:size:)`，彻底省去重复建源与 PNG 编解码往返。
    public static func inspectAndPreviewCGImage(
        data: Data,
        filenameExtension: String?,
        maxPreviewPixelLength: Int = 1024
    ) throws -> (metadata: ImageMetadata, previewImage: CGImage) {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let properties = try imageProperties(from: source)
        try ImageProcessingBudget.validateDimensions(width: properties.width, height: properties.height)
        let format = detectedFormat(source: source, filenameExtension: filenameExtension)

        if properties.hasAlpha == false {
            let preview = try makeImage(from: source, maxPixelLength: maxPreviewPixelLength)
            try checkCancellation()
            let metadata = ImageMetadata(
                format: format,
                pixelWidth: properties.width,
                pixelHeight: properties.height,
                byteCount: data.count,
                hasAlpha: false,
                transparency: .opaque
            )
            return (metadata, preview.image)
        }

        let fullScanPixelLimit = inspectTransparencyProbeMaxPixelLength * inspectTransparencyProbeMaxPixelLength
        let pixelCount = properties.width * properties.height
        let probeLimit = pixelCount > fullScanPixelLimit ? inspectTransparencyProbeMaxPixelLength : nil
        let decoded = try makeImage(from: source, maxPixelLength: probeLimit)
        let hasAlpha = properties.hasAlpha ?? decoded.image.hasAlpha
        let sampledTransparency = try transparencyState(for: decoded.image)
        let transparency: ImageTransparencyState = decoded.wasResized && sampledTransparency == .opaque
            ? .unknown : sampledTransparency
        let metadata = ImageMetadata(
            format: format,
            pixelWidth: properties.width,
            pixelHeight: properties.height,
            byteCount: data.count,
            hasAlpha: hasAlpha,
            transparency: transparency
        )

        let previewImage: CGImage
        if max(decoded.image.width, decoded.image.height) <= maxPreviewPixelLength {
            previewImage = decoded.image
        } else {
            previewImage = try makeImage(from: source, maxPixelLength: maxPreviewPixelLength).image
        }
        try checkCancellation()
        return (metadata, previewImage)
    }

    public static func generateIcons(data: Data, sizes: [Int]) throws -> [GeneratedIcon] {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        guard !sizes.isEmpty else {
            return []
        }
        if let invalidSize = sizes.first(where: { $0 <= 0 }) {
            throw ImageProcessorError.invalidIconSize(invalidSize)
        }

        let source = try makeSource(from: data)
        let properties = try imageProperties(from: source)
        try ImageProcessingBudget.validateDimensions(width: properties.width, height: properties.height)

        let maxTarget = sizes.max() ?? 512
        // 避免从 50MP 原图反复全核重采样 6 次：在通过 50MP 尺寸校验后，以有界 2x 边长
        // （至少 1024px，且防止 2x 溢出）解码，兼顾抗锯齿质量与速度。
        let doubled = maxTarget <= Int.max / 2 ? maxTarget * 2 : maxTarget
        let decodeLimit = max(1_024, doubled)
        let decoded = try makeImage(from: source, maxPixelLength: decodeLimit)

        // 按边长降序级联缩放（每级利用前一级高质量位图），再按调用方请求的 sizes 顺序返回。
        let uniqueDescending = Array(Set(sizes)).sorted(by: >)
        var renderedBySize: [Int: GeneratedIcon] = [:]
        renderedBySize.reserveCapacity(uniqueDescending.count)
        var baseForNext = decoded.image
        let baseIsSquare = decoded.image.width == decoded.image.height

        for size in uniqueDescending {
            try checkCancellation()
            let scaleSource = (baseIsSquare && baseForNext.width >= size * 2) ? baseForNext : decoded.image
            let icon = try renderIcon(sourceImage: scaleSource, size: size)
            if baseIsSquare { baseForNext = icon }
            let encoded = try encode(image: icon, format: .png, quality: nil)
            try checkCancellation()
            renderedBySize[size] = GeneratedIcon(
                size: size,
                data: encoded,
                pixelWidth: icon.width,
                pixelHeight: icon.height,
                format: .png
            )
        }

        return sizes.compactMap { renderedBySize[$0] }
    }

    public static func convert(
        data: Data,
        to format: ImageFileFormat,
        quality: Double?,
        maxPixelLength: Int?,
        transparencyFill: ImageRGBColor? = nil
    ) throws -> ProcessedImage {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let decoded = try makeImage(from: try makeSource(from: data), maxPixelLength: maxPixelLength)
        try checkCancellation()
        if !format.preservesAlpha, transparencyFill == nil,
           try transparencyState(for: decoded.image) != .opaque {
            throw ImageProcessorError.missingTransparencyFill
        }
        let outputQuality = format.supportsLossyQuality ? clampedQuality(quality ?? format.defaultConversionQuality ?? 0.82) : nil
        return try makeProcessedImage(
            image: decoded.image,
            format: format,
            originalByteCount: data.count,
            quality: outputQuality,
            wasResized: decoded.wasResized,
            transparencyFill: transparencyFill
        )
    }

    public static func compress(
        data: Data,
        sourceFilenameExtension: String?,
        quality: Double,
        minimumQuality: Double = 0.25,
        maxPixelLength: Int?,
        optimizer: any ExternalImageOptimizing = NoExternalImageOptimizer(),
        lossyOptimization: Bool = true
    ) throws -> ProcessedImage {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let decoded = try makeImage(from: source, maxPixelLength: maxPixelLength)
        try checkCancellation()
        let sourceFormat = detectedFormat(source: source, filenameExtension: sourceFilenameExtension)
        let transparency = try transparencyState(for: decoded.image)
        let formats = compressionCandidateFormats(for: sourceFormat, hasAlpha: transparency != .opaque)
        let maximumQuality = clampedQuality(quality)
        var best: ProcessedImage?
        var lastError: Error?

        let fastLossyDirectTarget = !optimizer.supportsLossyFormats

        for format in formats {
            try checkCancellation()
            let candidates: [Double?]
            let stopAfterFirstSuccess: Bool
            if format.supportsLossyQuality {
                let all = qualityCandidates(maximum: maximumQuality, minimum: minimumQuality)
                if fastLossyDirectTarget, all.count > 1 {
                    // 有损编码器体积随质量单调递减，先尝试目标下界质量（1 次即得最小体积），
                    // 仅当该质量点编码异常失败时才依次回退其余候选质量。
                    candidates = all.reversed().map(Optional.some)
                    stopAfterFirstSuccess = true
                } else {
                    candidates = all.map(Optional.some)
                    stopAfterFirstSuccess = false
                }
            } else {
                candidates = [nil]
                stopAfterFirstSuccess = false
            }

            for candidate in candidates {
                try checkCancellation()
                do {
                    var output = try makeProcessedImage(
                        image: decoded.image,
                        format: format,
                        originalByteCount: data.count,
                        quality: candidate,
                        wasResized: decoded.wasResized
                    )

                    try checkCancellation()
                    if let optimized = optimizer.optimize(output.data, format: format, lossy: lossyOptimization),
                       optimized.count < output.byteCount {
                        output = ProcessedImage(
                            data: optimized,
                            format: output.format,
                            pixelWidth: output.pixelWidth,
                            pixelHeight: output.pixelHeight,
                            originalByteCount: output.originalByteCount,
                            quality: output.quality,
                            wasResized: output.wasResized
                        )
                    }

                    if best.map({ output.byteCount < $0.byteCount }) ?? true {
                        best = output
                    }
                    if stopAfterFirstSuccess {
                        break
                    }
                } catch let cancellation as CancellationError {
                    throw cancellation
                } catch {
                    lastError = error
                }
            }

            // 前面的格式若有更小输出已提前返回，保留当前全局最小值即可。
            if let best, best.isSmallerThanOriginal { return best }
        }

        if let best {
            return best
        }
        if let processorError = lastError as? ImageProcessorError {
            throw processorError
        }
        let fallback = formats.first ?? .jpeg
        throw ImageProcessorError.encodingFailed(fallback)
    }

    public static func compressionCandidateFormats(
        for sourceFormat: ImageFileFormat?,
        hasAlpha: Bool,
        supportedOutputFormats: [ImageFileFormat] = ImageFileFormat.supportedOutputFormats
    ) -> [ImageFileFormat] {
        var formats: [ImageFileFormat] = []

        func append(_ format: ImageFileFormat) {
            guard supportedOutputFormats.contains(format), !formats.contains(format) else { return }
            formats.append(format)
        }

        if let sourceFormat,
           sourceFormat != .tiff,
           sourceFormat != .webP,
           (!hasAlpha || sourceFormat.preservesAlpha) {
            append(sourceFormat)
        }

        if hasAlpha {
            append(.png)
            append(.avif)
        } else {
            append(.avif)
            append(.heic)
            append(.jpeg)
        }

        if formats.isEmpty {
            formats.append(compressionFormat(
                for: sourceFormat,
                hasAlpha: hasAlpha,
                supportedOutputFormats: supportedOutputFormats
            ))
        }

        return formats
    }

    public static func watermark(
        data: Data,
        sourceFilenameExtension: String?,
        recipe: ImageWatermarkRecipe,
        outputFormat: ImageFileFormat?
    ) throws -> ProcessedImage {
        try watermark(
            data: data,
            sourceFilenameExtension: sourceFilenameExtension,
            recipe: recipe,
            outputFormat: outputFormat,
            lossyQualityOverride: nil
        )
    }

    static func watermarkEncodingQuality(
        for format: ImageFileFormat,
        sourceData: Data
    ) -> Double? {
        switch format {
        case .jpeg:
            return JPEGSourceEncodingQuality.matchedImageIOQuality(for: sourceData)
                ?? watermarkFallbackLossyQuality
        case .heic, .webP, .avif:
            return watermarkFallbackLossyQuality
        case .png, .tiff:
            return nil
        }
    }

    private static func watermark(
        data: Data,
        sourceFilenameExtension: String?,
        recipe: ImageWatermarkRecipe,
        outputFormat: ImageFileFormat?,
        lossyQualityOverride: Double?
    ) throws -> ProcessedImage {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let sourceFormat = detectedFormat(source: source, filenameExtension: sourceFilenameExtension)
        let format = outputFormat ?? sourceFormat ?? .png
        let sourceProperties = sanitizedEncodingProperties(from: source)
        let decoded = try makeImage(from: source, maxPixelLength: nil)
        try checkCancellation()
        let watermarked = try renderWatermark(recipe: recipe, on: decoded.image)
        let outputQuality = format.supportsLossyQuality
            ? lossyQualityOverride.map(clampedQuality)
                ?? watermarkEncodingQuality(for: format, sourceData: data)
            : nil

        return try makeProcessedImage(
            image: watermarked,
            format: format,
            originalByteCount: data.count,
            quality: outputQuality,
            wasResized: false,
            encodingProperties: sourceProperties
        )
    }

    /// 直接基于已解码底图 CGImage 渲染水印预览图，彻底避免 PNG 编解码往返。
    public static func watermarkPreviewImage(
        baseImage: CGImage,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        recipe: ImageWatermarkRecipe
    ) throws -> CGImage {
        try checkCancellation()
        let directScale = min(
            Double(baseImage.width) / Double(max(1, sourcePixelWidth)),
            Double(baseImage.height) / Double(max(1, sourcePixelHeight))
        )
        // ImageIO applies EXIF orientation while preparing the bounded
        // preview. Metadata dimensions can still be reported in the encoded
        // (unrotated) order, so also consider the transposed aspect ratio.
        // Taking the larger valid scale keeps preview and final typography
        // aligned for orientation 5–8 without changing the normal path.
        let transposedScale = min(
            Double(baseImage.width) / Double(max(1, sourcePixelHeight)),
            Double(baseImage.height) / Double(max(1, sourcePixelWidth))
        )
        let scale = max(directScale, transposedScale)
        let previewRecipe = ImageWatermarkRecipe(
            text: recipe.text,
            opacity: recipe.opacity,
            fontSize: max(1, recipe.fontSize * scale),
            position: recipe.position,
            color: recipe.color
        )
        return try renderWatermark(recipe: previewRecipe, on: baseImage)
    }

    public static func watermarkPreview(
        data: Data,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        recipe: ImageWatermarkRecipe
    ) throws -> Data {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let decoded = try makeImage(from: source, maxPixelLength: nil)
        let watermarked = try watermarkPreviewImage(
            baseImage: decoded.image,
            sourcePixelWidth: sourcePixelWidth,
            sourcePixelHeight: sourcePixelHeight,
            recipe: recipe
        )
        return try encode(image: watermarked, format: .png, quality: nil, fastPNG: true)
    }

    public static func watermark(
        data: Data,
        sourceFilenameExtension: String?,
        text: String,
        opacity: Double,
        fontSize: Double,
        position: ImageWatermarkPosition,
        outputFormat: ImageFileFormat?,
        quality: Double
    ) throws -> ProcessedImage {
        try watermark(
            data: data,
            sourceFilenameExtension: sourceFilenameExtension,
            recipe: ImageWatermarkRecipe(
                text: text,
                opacity: opacity,
                fontSize: fontSize,
                position: position,
                color: .white
            ),
            outputFormat: outputFormat,
            lossyQualityOverride: quality
        )
    }

    public static func grayscale(
        data: Data,
        sourceFilenameExtension: String?,
        outputFormat: ImageFileFormat?,
        quality: Double
    ) throws -> ProcessedImage {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let sourceFormat = detectedFormat(source: source, filenameExtension: sourceFilenameExtension)
        let format = outputFormat ?? sourceFormat ?? .png
        let decoded = try makeImage(from: source, maxPixelLength: nil)
        try checkCancellation()
        let grayscale = try renderGrayscale(decoded.image)
        let outputQuality = format.supportsLossyQuality ? clampedQuality(quality) : nil

        return try makeProcessedImage(
            image: grayscale,
            format: format,
            originalByteCount: data.count,
            quality: outputQuality,
            wasResized: false
        )
    }
}
