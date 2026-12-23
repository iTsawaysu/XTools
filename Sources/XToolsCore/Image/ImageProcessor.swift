import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageProcessor {
    public static let highFidelityEncodingQuality: Double = 1.0
    public static let watermarkFallbackLossyQuality: Double = 0.92

    public static let inspectTransparencyProbeMaxPixelLength = 2_048

    public static func inspect(data: Data, filenameExtension: String?) throws -> ImageMetadata {
        try checkCancellation()
        try ImageProcessingBudget.validateInputByteCount(data.count)
        let source = try makeSource(from: data)
        let properties = try imageProperties(from: source)
        try ImageProcessingBudget.validateDimensions(width: properties.width, height: properties.height)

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

        let fullScanPixelLimit = inspectTransparencyProbeMaxPixelLength * inspectTransparencyProbeMaxPixelLength
        let pixelCount = properties.width * properties.height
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
        let doubled = maxTarget <= Int.max / 2 ? maxTarget * 2 : maxTarget
        let decodeLimit = max(1_024, doubled)
        let decoded = try makeImage(from: source, maxPixelLength: decodeLimit)

        let uniqueDescending = Array(Set(sizes)).sorted(by: >)
        let baseIsSquare = decoded.image.width == decoded.image.height

        // Fast parallel vImage Lanczos scaling for square images (system Accelerate, zero binary bloat!)
        if baseIsSquare,
           let srcRGBA = extractRGBA8Premultiplied(from: decoded.image) {
            final class Slot: @unchecked Sendable {
                var icon: GeneratedIcon?
                var error: Error?
            }
            let slots = uniqueDescending.map { _ in Slot() }
            let srcW = decoded.image.width
            let srcH = decoded.image.height
            DispatchQueue.concurrentPerform(iterations: uniqueDescending.count) { idx in
                let size = uniqueDescending[idx]
                do {
                    try checkCancellation()
                    let cgImg: CGImage
                    if size == srcW {
                        cgImg = decoded.image
                    } else {
                        var dst = [UInt8](repeating: 0, count: size * size * 4)
                        let ok: Bool = srcRGBA.withUnsafeBytes { sRaw in
                            dst.withUnsafeMutableBytes { dRaw in
                                guard let sBase = sRaw.baseAddress, let dBase = dRaw.baseAddress else {
                                    return false
                                }
                                var sBuf = vImage_Buffer(
                                    data: UnsafeMutableRawPointer(mutating: sBase),
                                    height: vImagePixelCount(srcH),
                                    width: vImagePixelCount(srcW),
                                    rowBytes: srcW * 4
                                )
                                var dBuf = vImage_Buffer(
                                    data: dBase,
                                    height: vImagePixelCount(size),
                                    width: vImagePixelCount(size),
                                    rowBytes: size * 4
                                )
                                return vImageScale_ARGB8888(
                                    &sBuf,
                                    &dBuf,
                                    nil,
                                    vImage_Flags(kvImageHighQualityResampling)
                                ) == kvImageNoError
                            }
                        }
                        if ok, let made = makeCGImageRGBA8Premultiplied(bytes: dst, width: size, height: size) {
                            cgImg = made
                        } else {
                            cgImg = try renderIcon(sourceImage: decoded.image, size: size)
                        }
                    }
                    let encoded = try encode(image: cgImg, format: .png, quality: nil, fastPNG: true)
                    slots[idx].icon = GeneratedIcon(
                        size: size,
                        data: encoded,
                        pixelWidth: cgImg.width,
                        pixelHeight: cgImg.height,
                        format: .png
                    )
                } catch {
                    slots[idx].error = error
                }
            }
            var renderedBySize: [Int: GeneratedIcon] = [:]
            renderedBySize.reserveCapacity(uniqueDescending.count)
            for (idx, size) in uniqueDescending.enumerated() {
                if let err = slots[idx].error { throw err }
                if let icon = slots[idx].icon { renderedBySize[size] = icon }
            }
            return sizes.compactMap { renderedBySize[$0] }
        }

        // Parallel non-square letterboxed fallback
        final class Slot: @unchecked Sendable {
            var icon: GeneratedIcon?
            var error: Error?
        }
        let slots = uniqueDescending.map { _ in Slot() }
        DispatchQueue.concurrentPerform(iterations: uniqueDescending.count) { idx in
            let size = uniqueDescending[idx]
            do {
                try checkCancellation()
                let icon = try renderIcon(sourceImage: decoded.image, size: size)
                let encoded = try encode(image: icon, format: .png, quality: nil, fastPNG: true)
                slots[idx].icon = GeneratedIcon(
                    size: size,
                    data: encoded,
                    pixelWidth: icon.width,
                    pixelHeight: icon.height,
                    format: .png
                )
            } catch {
                slots[idx].error = error
            }
        }
        var renderedBySize: [Int: GeneratedIcon] = [:]
        renderedBySize.reserveCapacity(uniqueDescending.count)
        for (idx, size) in uniqueDescending.enumerated() {
            if let err = slots[idx].error { throw err }
            if let icon = slots[idx].icon { renderedBySize[size] = icon }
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
