import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import XTools
@testable import XToolsCore

struct Base64FileWorkspaceRetentionTests {
    @MainActor
    @Test func workflowStateSurvivesNavigationAndOnlyOutputModeRelaunches() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let session = repository.model(for: Base64FileWorkflowSession.workspaceKey)

        session.changeDirection(to: .decode)
        session.updateReverseInput("session-only-base64")
        session.outputFileName = "session-only-name"
        session.changeOutputMode(to: .base64)

        let restored = repository.model(for: Base64FileWorkflowSession.workspaceKey)
        #expect(restored === session)
        #expect(restored.direction == .decode)
        #expect(restored.reverseInput == "session-only-base64")
        #expect(restored.outputFileName == "session-only-name")
        #expect(restored.outputMode == .base64)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: Base64FileWorkflowSession.workspaceKey)
        #expect(relaunched !== session)
        #expect(relaunched.direction == .encode)
        #expect(relaunched.outputMode == .base64)
        #expect(relaunched.reverseInput.isEmpty)
        #expect(relaunched.outputFileName == "download")
        #expect(relaunched.selectedFile == nil)
        #expect(relaunched.outputPreview == nil)
        #expect(relaunched.decodedPayload == nil)
        #expect(relaunched.previewImage == nil)
    }

    @MainActor
    @Test func invalidStoredOutputModeFallsBackToDataURL() {
        let defaults = Self.defaults()
        defaults.set("future-mode", forKey: MediaToolPreferenceKeys.base64FileOutputMode.rawKey)

        let session = ToolWorkspaceRepository(defaults: defaults)
            .model(for: Base64FileWorkflowSession.workspaceKey)
        #expect(session.outputMode == .dataURL)
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "Base64FileWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

struct ImageWorkspaceRetentionTests {
    @MainActor
    @Test func singleOutputImageSessionsAndApprovedRecipesSurviveNavigation() async throws {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let converter = repository.model(for: ImageConverterToolWorkspaceModel.key)
        converter.targetFormat = .jpeg
        converter.quality = 0.64
        converter.session.receiveImageURLs(
            [URL(fileURLWithPath: "/tmp/converter-invalid.png")],
            allowedContentTypes: [.png],
            client: ImageWorkflowClient(reader: .constant(data: Data("not an image".utf8)))
        )
        try await waitUntil { converter.session.error != nil }

        let compressor = repository.model(for: ImageCompressorToolWorkspaceModel.key)
        compressor.compressionPreference = .smallerFile
        compressor.limitsDimensions = true
        compressor.maxPixelLength = 2560
        compressor.session.rejectImageInput("compressor-session-error")

        let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)
        watermark.watermarkText = "session-only-watermark"
        watermark.opacity = 0.7
        watermark.sizeRatio = 0.18
        watermark.position = .topLeft
        watermark.session.rejectImageInput("watermark-session-error")

        let grayscale = repository.model(for: ImageProcessedOutputSession.grayscaleWorkspaceKey)
        grayscale.rejectImageInput("grayscale-session-error")

        #expect(repository.model(for: ImageConverterToolWorkspaceModel.key) === converter)
        #expect(converter.session.items.isEmpty)
        #expect(converter.session.error != nil)
        #expect(repository.model(for: ImageCompressorToolWorkspaceModel.key) === compressor)
        #expect(compressor.session.error == "compressor-session-error")
        #expect(repository.model(for: ImageWatermarkToolWorkspaceModel.key) === watermark)
        #expect(watermark.watermarkText == "session-only-watermark")
        #expect(watermark.session.error == "watermark-session-error")
        #expect(repository.model(for: ImageProcessedOutputSession.grayscaleWorkspaceKey) === grayscale)
        #expect(grayscale.error == "grayscale-session-error")
    }

    @MainActor
    @Test func imageSessionResetPreservesApprovedRecipesAndWatermarkDraft() async throws {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let converter = repository.model(for: ImageConverterToolWorkspaceModel.key)
        converter.targetFormat = .jpeg
        converter.quality = 0.64
        converter.session.receiveImageURLs(
            [URL(fileURLWithPath: "/tmp/converter-invalid.png")],
            allowedContentTypes: [.png],
            client: ImageWorkflowClient(reader: .constant(data: Data("not an image".utf8)))
        )
        try await waitUntil { converter.session.error != nil }

        let compressor = repository.model(for: ImageCompressorToolWorkspaceModel.key)
        compressor.compressionPreference = .smallerFile
        compressor.limitsDimensions = true
        compressor.maxPixelLength = 2560
        compressor.session.rejectImageInput("compressor-session-error")

        let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)
        watermark.watermarkText = "session-only-watermark"
        watermark.opacity = 0.7
        watermark.sizeRatio = 0.18
        watermark.position = .topLeft
        watermark.session.rejectImageInput("watermark-session-error")

        converter.session.reset()
        compressor.session.reset()
        watermark.session.reset()

        #expect(converter.targetFormat == .jpeg)
        #expect(converter.quality == 0.64)
        #expect(converter.session.error == nil)
        #expect(compressor.compressionPreference == .smallerFile)
        #expect(compressor.limitsDimensions)
        #expect(compressor.maxPixelLength == 2560)
        #expect(compressor.session.error == nil)
        #expect(watermark.watermarkText == "session-only-watermark")
        #expect(watermark.opacity == 0.7)
        #expect(watermark.sizeRatio == 0.18)
        #expect(watermark.position == .topLeft)
        #expect(watermark.session.error == nil)
    }

    @MainActor
    @Test func imageRenderCompletesAfterVisiblePageOwnerDisappears() async throws {
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        let imageData = try Self.makePNGData()
        let url = URL(fileURLWithPath: "/tmp/retained-image.png")
        let client = ImageWorkflowClient(reader: .constant(data: imageData))
        let originalIdentifier: ObjectIdentifier

        do {
            let workspace = repository.model(for: ImageConverterToolWorkspaceModel.key)
            originalIdentifier = ObjectIdentifier(workspace)
            workspace.session.receiveImageURLs(
                [url],
                allowedContentTypes: [.png],
                client: client,
                onImport: {
                    workspace.session.convertAll(rendererProvider: {
                        { input in
                            Thread.sleep(forTimeInterval: 0.15)
                            return ProcessedImage(
                                data: input.data,
                                format: .png,
                                pixelWidth: input.metadata.pixelWidth,
                                pixelHeight: input.metadata.pixelHeight,
                                originalByteCount: input.data.count,
                                quality: nil,
                                wasResized: false
                            )
                        }
                    })
                }
            )
        }

        let restoredWhileRunning = repository.model(for: ImageConverterToolWorkspaceModel.key)
        #expect(ObjectIdentifier(restoredWhileRunning) == originalIdentifier)
        try await waitUntil {
            if case .done = restoredWhileRunning.session.items.first?.state { return true }
            return false
        }
        #expect(restoredWhileRunning.session.items.first?.url == url)
        if case let .done(output) = restoredWhileRunning.session.items[0].state {
            #expect(try Data(contentsOf: output.tempURL) == imageData)
        } else {
            Issue.record("Expected the retained batch conversion to finish with a done item")
        }
        #expect(!restoredWhileRunning.session.isProcessing)
        #expect(restoredWhileRunning.session.error == nil)
    }

    @MainActor
    @Test func newRepositoryRestoresOnlyApprovedImageRecipes() async throws {
        let defaults = Self.defaults()
        let first = ToolWorkspaceRepository(defaults: defaults)
        let converter = first.model(for: ImageConverterToolWorkspaceModel.key)
        converter.targetFormat = .jpeg
        converter.quality = 0.64
        converter.transparencyFillMode = .custom
        converter.customTransparencyFillHex = "#336699"
        converter.session.receiveImageURLs(
            [URL(fileURLWithPath: "/tmp/converter-must-not-persist.png")],
            allowedContentTypes: [.png],
            client: ImageWorkflowClient(reader: .constant(data: Data("not an image".utf8)))
        )
        try await waitUntil { converter.session.error != nil }

        let compressor = first.model(for: ImageCompressorToolWorkspaceModel.key)
        compressor.compressionPreference = .smallerFile
        compressor.limitsDimensions = true
        compressor.maxPixelLength = 2560
        compressor.session.rejectImageInput("must-not-persist")

        let watermark = first.model(for: ImageWatermarkToolWorkspaceModel.key)
        watermark.watermarkText = "must-not-persist"
        watermark.opacity = 0.7
        watermark.sizeRatio = 0.18
        watermark.position = .topLeft
        watermark.textColor = .black
        watermark.session.rejectImageInput("must-not-persist")

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedConverter = relaunched.model(for: ImageConverterToolWorkspaceModel.key)
        let relaunchedCompressor = relaunched.model(for: ImageCompressorToolWorkspaceModel.key)
        let relaunchedWatermark = relaunched.model(for: ImageWatermarkToolWorkspaceModel.key)
        let relaunchedGrayscale = relaunched.model(for: ImageProcessedOutputSession.grayscaleWorkspaceKey)

        #expect(relaunchedConverter.targetFormat == .jpeg)
        #expect(relaunchedConverter.quality == 0.64)
        #expect(relaunchedConverter.transparencyFillMode == .custom)
        #expect(relaunchedConverter.customTransparencyFillHex == "#336699")
        #expect(relaunchedConverter.transparencyFill == ImageRGBColor(red: 0x33, green: 0x66, blue: 0x99))
        #expect(relaunchedConverter.session.items.isEmpty)
        #expect(relaunchedConverter.session.error == nil)

        #expect(relaunchedCompressor.compressionPreference == .smallerFile)
        #expect(relaunchedCompressor.limitsDimensions)
        #expect(relaunchedCompressor.maxPixelLength == 2560)
        #expect(relaunchedCompressor.session.source == nil)
        #expect(relaunchedCompressor.session.output == nil)
        #expect(relaunchedCompressor.session.error == nil)

        #expect(relaunchedWatermark.watermarkText == "Watermark")
        #expect(relaunchedWatermark.opacity == 0.7)
        #expect(relaunchedWatermark.sizeRatio == 0.18)
        #expect(relaunchedWatermark.position == .topLeft)
        #expect(relaunchedWatermark.textColor == .black)
        #expect(relaunchedWatermark.session.source == nil)
        #expect(relaunchedWatermark.session.output == nil)
        #expect(relaunchedWatermark.session.error == nil)

        #expect(relaunchedGrayscale.source == nil)
        #expect(relaunchedGrayscale.output == nil)
        #expect(relaunchedGrayscale.error == nil)
    }

    @MainActor
    @Test func invalidImagePreferencesUseTypedFallbackOrContinuousClamping() {
        let defaults = Self.defaults()
        defaults.set("future-format", forKey: MediaToolPreferenceKeys.imageConverterTargetFormat.rawKey)
        defaults.set(9.0, forKey: MediaToolPreferenceKeys.imageConverterQuality.rawKey)
        defaults.set("future-fill", forKey: MediaToolPreferenceKeys.imageConverterTransparencyFillMode.rawKey)
        defaults.set("invalid", forKey: MediaToolPreferenceKeys.imageConverterCustomTransparencyFillHex.rawKey)
        defaults.set("future-preference", forKey: MediaToolPreferenceKeys.imageCompressorPreference.rawKey)
        defaults.set(99_999, forKey: MediaToolPreferenceKeys.imageCompressorMaxPixelLength.rawKey)
        defaults.set(0.0, forKey: MediaToolPreferenceKeys.imageWatermarkOpacity.rawKey)
        defaults.set(5_000.0, forKey: "tools.imageWatermark.fontSize.v1")
        defaults.set(5.0, forKey: MediaToolPreferenceKeys.imageWatermarkSizeRatio.rawKey)
        defaults.set("future-position", forKey: MediaToolPreferenceKeys.imageWatermarkPosition.rawKey)
        defaults.set("future-color", forKey: MediaToolPreferenceKeys.imageWatermarkColor.rawKey)

        let repository = ToolWorkspaceRepository(defaults: defaults)
        let converter = repository.model(for: ImageConverterToolWorkspaceModel.key)
        let compressor = repository.model(for: ImageCompressorToolWorkspaceModel.key)
        let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)

        #expect(converter.targetFormat == .png)
        #expect(converter.quality == 1.0)
        #expect(converter.transparencyFillMode == .unset)
        #expect(converter.customTransparencyFillHex == "#FFFFFF")
        #expect(converter.transparencyFill == nil)
        #expect(compressor.compressionPreference == .balanced)
        #expect(compressor.maxPixelLength == 1920)
        #expect(watermark.opacity == 0.1)
        #expect(watermark.sizeRatio == 0.80)
        #expect(watermark.position == .bottomRight)
        #expect(watermark.textColor == .white)
    }

    @MainActor
    @Test func watermarkSizeRatioRestoresApprovedRelativeValue() {
        let defaults = Self.defaults()
        defaults.set(0.32, forKey: MediaToolPreferenceKeys.imageWatermarkSizeRatio.rawKey)

        let repository = ToolWorkspaceRepository(defaults: defaults)
        let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)

        #expect(watermark.sizeRatio == 0.32)
    }

    @MainActor
    @Test func legacyAbsoluteWatermarkFontSizeDoesNotOverrideRelativeDefault() {
        let suiteName = "LegacyWatermarkFontSizeAudit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let legacyKey = "tools.imageWatermark.fontSize.v1"
        for legacyFontSize in [500.0, 5_000.0] {
            defaults.set(legacyFontSize, forKey: legacyKey)
            let before = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((before as NSDictionary).isEqual(to: [legacyKey: legacyFontSize]))

            let repository = ToolWorkspaceRepository(defaults: defaults)
            let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)
            #expect(watermark.sizeRatio == 0.30)
            let after = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((after as NSDictionary).isEqual(to: before))

            let reloaded = ToolWorkspaceRepository(defaults: defaults)
                .model(for: ImageWatermarkToolWorkspaceModel.key)
            #expect(reloaded !== watermark)
            #expect(reloaded.sizeRatio == 0.30)
            let afterReload = defaults.persistentDomain(forName: suiteName) ?? [:]
            #expect((afterReload as NSDictionary).isEqual(to: [legacyKey: legacyFontSize]))
        }
    }

    @MainActor
    @Test func mediaRecipesPersistExactNormalizedValuesWithoutSessionContent() async throws {
        let suiteName = "MediaRecipePersistenceAudit.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let base64 = repository.model(for: Base64FileWorkflowSession.workspaceKey)
        let converter = repository.model(for: ImageConverterToolWorkspaceModel.key)
        let compressor = repository.model(for: ImageCompressorToolWorkspaceModel.key)
        let watermark = repository.model(for: ImageWatermarkToolWorkspaceModel.key)
        #expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty)

        base64.changeOutputMode(to: .base64)
        converter.targetFormat = .jpeg
        converter.quality = 1.5
        converter.transparencyFillMode = .custom
        converter.customTransparencyFillHex = "#aabbcc"
        compressor.compressionPreference = .smallerFile
        compressor.limitsDimensions = true
        compressor.maxPixelLength = 99_999
        watermark.opacity = 0.0
        watermark.sizeRatio = 2.0
        watermark.position = .topLeft
        watermark.textColor = .black

        let imageData = try Self.makePNGData()
        try #require(!imageData.isEmpty)
        let encodedImage = imageData.base64EncodedString()
        base64.changeDirection(to: .decode)
        base64.updateReverseInput(encodedImage)
        let decoding = try #require(base64.decodeReverseInput())
        await decoding.value
        let decoded = try #require(base64.decodedPayload)
        #expect(decoded.data == imageData)
        base64.outputFileName = "media-output-name-never-persist"

        let converterURL = URL(fileURLWithPath: "/tmp/media-converter-path-never-persist.png")
        let compressorURL = URL(fileURLWithPath: "/tmp/media-compressor-path-never-persist.png")
        let watermarkURL = URL(fileURLWithPath: "/tmp/media-watermark-path-never-persist.png")
        let client = ImageWorkflowClient(reader: .constant(data: imageData))
        let render: ImageBackgroundOutputRenderer = { input in
            ProcessedImage(
                data: input.data,
                format: .png,
                pixelWidth: input.metadata.pixelWidth,
                pixelHeight: input.metadata.pixelHeight,
                originalByteCount: input.data.count,
                quality: nil,
                wasResized: false
            )
        }
        converter.session.receiveImageURLs([converterURL], allowedContentTypes: [.png], client: client)
        compressor.session.receiveImageURL(
            compressorURL, allowedContentTypes: [.png], client: client,
            operation: .compression, render: render
        )
        watermark.watermarkText = "watermark-text-never-persist"
        watermark.session.receiveImageURL(
            watermarkURL, allowedContentTypes: [.png], client: client,
            operation: .watermark, render: render
        )
        try await waitUntil {
            !converter.session.isImporting
                && !compressor.session.isProcessing
                && !watermark.session.isProcessing
        }
        let imported = try #require(converter.session.items.first)
        #expect(imported.url == converterURL)
        #expect(converter.session.sourceImage != nil)
        let compressed = try #require(compressor.session.output)
        let watermarked = try #require(watermark.session.output)
        #expect(compressor.session.source?.url == compressorURL)
        #expect(watermark.session.source?.url == watermarkURL)
        #expect(compressor.session.source?.data == imageData)
        #expect(watermark.session.source?.data == imageData)
        #expect(compressed.data == imageData)
        #expect(watermarked.data == imageData)
        #expect(base64.reverseInput == encodedImage)
        #expect(base64.outputFileName == "media-output-name-never-persist")
        #expect(watermark.watermarkText == "watermark-text-never-persist")
        #expect(converter.quality == 1.5)
        #expect(converter.customTransparencyFillHex == "#aabbcc")
        #expect(compressor.maxPixelLength == 99_999)
        #expect(watermark.opacity == 0.0)
        #expect(watermark.sizeRatio == 2.0)

        let expectedValues: [String: Any] = [
            "tools.base64File.outputMode.v1": "base64",
            "tools.imageConverter.targetFormat.v1": "jpeg",
            "tools.imageConverter.quality.v1": 1.0,
            "tools.imageConverter.transparencyFillMode.v1": "custom",
            "tools.imageConverter.customTransparencyFillHex.v1": "#AABBCC",
            "tools.imageCompressor.preference.v1": "smallerFile",
            "tools.imageCompressor.limitsDimensions.v1": true,
            "tools.imageCompressor.maxPixelLength.v1": 1920,
            "tools.imageWatermark.opacity.v1": 0.1,
            "tools.imageWatermark.sizeRatio.v2": 0.80,
            "tools.imageWatermark.position.v1": "topLeft",
            "tools.imageWatermark.color.v1": "black"
        ]
        let persisted = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect(Set(persisted.keys) == Set(expectedValues.keys))
        #expect((persisted as NSDictionary).isEqual(to: expectedValues))
        for rawKey in persisted.keys {
            let normalized = rawKey.lowercased()
            #expect(!normalized.contains("path"))
            #expect(!normalized.contains("url"))
            #expect(!normalized.contains("filename"))
            #expect(!normalized.contains("text"))
            #expect(!normalized.contains("source"))
            #expect(!normalized.contains("preview"))
            #expect(!normalized.contains("outputdata"))
            #expect(!normalized.contains("result"))
            #expect(!normalized.contains("error"))
        }
        let forbiddenValues = [
            converterURL.path, converterURL.absoluteString, converterURL.lastPathComponent,
            compressorURL.path, compressorURL.absoluteString, compressorURL.lastPathComponent,
            watermarkURL.path, watermarkURL.absoluteString, watermarkURL.lastPathComponent,
            base64.outputFileName, watermark.watermarkText, encodedImage
        ]
        #expect(forbiddenValues.allSatisfy { !$0.isEmpty })
        for value in persisted.values {
            #expect(!(value is Data))
            #expect(!(value is NSImage))
            let description = String(describing: value)
            for forbidden in forbiddenValues {
                #expect(!description.contains(forbidden))
            }
        }

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let restoredBase64 = relaunched.model(for: Base64FileWorkflowSession.workspaceKey)
        let restoredConverter = relaunched.model(for: ImageConverterToolWorkspaceModel.key)
        let restoredCompressor = relaunched.model(for: ImageCompressorToolWorkspaceModel.key)
        let restoredWatermark = relaunched.model(for: ImageWatermarkToolWorkspaceModel.key)
        #expect(restoredBase64 !== base64)
        #expect(restoredBase64.outputMode == .base64)
        #expect(restoredBase64.direction == .encode)
        #expect(restoredBase64.reverseInput.isEmpty)
        #expect(restoredBase64.outputFileName == "download")
        #expect(restoredBase64.selectedFile == nil)
        #expect(restoredBase64.outputPreview == nil)
        #expect(restoredBase64.decodedPayload == nil)
        #expect(restoredBase64.previewImage == nil)
        #expect(restoredConverter !== converter)
        #expect(restoredConverter.targetFormat == .jpeg)
        #expect(restoredConverter.quality == 1.0)
        #expect(restoredConverter.transparencyFillMode == .custom)
        #expect(restoredConverter.customTransparencyFillHex == "#AABBCC")
        #expect(restoredConverter.transparencyFill == ImageRGBColor(red: 0xAA, green: 0xBB, blue: 0xCC))
        #expect(restoredConverter.session.items.isEmpty)
        #expect(restoredConverter.session.sourceImage == nil)
        #expect(restoredConverter.session.error == nil)
        #expect(restoredCompressor !== compressor)
        #expect(restoredCompressor.compressionPreference == .smallerFile)
        #expect(restoredCompressor.limitsDimensions)
        #expect(restoredCompressor.maxPixelLength == 1920)
        #expect(restoredCompressor.session.source == nil)
        #expect(restoredCompressor.session.output == nil)
        #expect(restoredCompressor.session.outputImage == nil)
        #expect(restoredCompressor.session.error == nil)
        #expect(restoredWatermark !== watermark)
        #expect(restoredWatermark.opacity == 0.1)
        #expect(restoredWatermark.sizeRatio == 0.80)
        #expect(restoredWatermark.position == .topLeft)
        #expect(restoredWatermark.textColor == .black)
        #expect(restoredWatermark.watermarkText == "Watermark")
        #expect(restoredWatermark.session.source == nil)
        #expect(restoredWatermark.session.output == nil)
        #expect(restoredWatermark.session.outputImage == nil)
        #expect(restoredWatermark.session.error == nil)
        let persistedAfterReload = defaults.persistentDomain(forName: suiteName) ?? [:]
        #expect((persistedAfterReload as NSDictionary).isEqual(to: expectedValues))
    }

    @MainActor
    @Test func mediaRangeDoublePreferencesPreserveClampAndSameValueGuardContracts() throws {
        let rules: [(
            key: String, defaultValue: Double, preservesBadRawOnSameValue: Bool,
            read: @MainActor (ToolWorkspaceRepository) -> Double,
            write: @MainActor (ToolWorkspaceRepository, Double) -> Void
        )] = [
            ("tools.imageConverter.quality.v1", 0.82, true,
             { $0.model(for: ImageConverterToolWorkspaceModel.key).quality },
             { $0.model(for: ImageConverterToolWorkspaceModel.key).quality = $1 }),
            ("tools.imageWatermark.opacity.v1", 0.5, false,
             { $0.model(for: ImageWatermarkToolWorkspaceModel.key).opacity },
             { $0.model(for: ImageWatermarkToolWorkspaceModel.key).opacity = $1 })
        ]
        let samples: [(raw: Double, normalized: Double)] = [
            (0.1, 0.1), (1.0, 1.0), (0.05, 0.1), (1.5, 1.0)
        ]
        for rule in rules {
            let suite = "MediaDoubleRange.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let sentinelKey = "media-range-audit.sentinel"
            let sentinel = "keep-double-range"
            defaults.set(sentinel, forKey: sentinelKey)
            #expect(rule.read(ToolWorkspaceRepository(defaults: defaults)) == rule.defaultValue)
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [sentinelKey: sentinel]))

            for sample in samples {
                var expected: [String: Any] = [rule.key: sample.raw, sentinelKey: sentinel]
                defaults.setPersistentDomain(expected, forName: suite)
                let loaded = ToolWorkspaceRepository(defaults: defaults)
                #expect(rule.read(loaded) == sample.normalized)
                #expect(defaults.object(forKey: rule.key) as? Double == sample.raw)
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
                let freshDefaults = try #require(UserDefaults(suiteName: suite))
                let reloaded = ToolWorkspaceRepository(defaults: freshDefaults)
                #expect(rule.read(reloaded) == sample.normalized)
                #expect(((freshDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))

                rule.write(loaded, rule.read(loaded))
                if !rule.preservesBadRawOnSameValue { expected[rule.key] = sample.normalized }
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
                let sameValueDefaults = try #require(UserDefaults(suiteName: suite))
                #expect(rule.read(ToolWorkspaceRepository(defaults: sameValueDefaults)) == sample.normalized)
                #expect(((sameValueDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
            }

            let writable = ToolWorkspaceRepository(defaults: defaults)
            for sample in samples {
                rule.write(writable, sample.raw)
                let expected: [String: Any] = [rule.key: sample.normalized, sentinelKey: sentinel]
                #expect(rule.read(writable) == sample.raw)
                #expect(defaults.object(forKey: rule.key) as? Double == sample.normalized)
                #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
                let freshDefaults = try #require(UserDefaults(suiteName: suite))
                #expect(rule.read(ToolWorkspaceRepository(defaults: freshDefaults)) == sample.normalized)
                #expect(((freshDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
                #expect(rule.read(writable) == sample.raw)
            }
        }
    }

    @MainActor
    @Test func mediaRangePixelPreferencePreservesDefaultFallbackAndLiveValue() throws {
        let suite = "MediaPixelRange.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rawKey = "tools.imageCompressor.maxPixelLength.v1"
        let sentinelKey = "media-range-audit.sentinel"
        let sentinel = "keep-pixel-range"
        defaults.set(sentinel, forKey: sentinelKey)
        let pristine = ToolWorkspaceRepository(defaults: defaults).model(for: ImageCompressorToolWorkspaceModel.key)
        #expect(pristine.maxPixelLength == 1920)
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [sentinelKey: sentinel]))
        let samples: [(raw: Int, normalized: Int)] = [
            (128, 128), (12000, 12000), (127, 1920), (12001, 1920), (0, 1920), (-1, 1920), (99999, 1920)
        ]
        for sample in samples {
            let expectedOnRead: [String: Any] = [rawKey: sample.raw, sentinelKey: sentinel]
            defaults.setPersistentDomain(expectedOnRead, forName: suite)
            let loaded = ToolWorkspaceRepository(defaults: defaults).model(for: ImageCompressorToolWorkspaceModel.key)
            #expect(loaded.maxPixelLength == sample.normalized)
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedOnRead))
            let freshDefaults = try #require(UserDefaults(suiteName: suite))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: ImageCompressorToolWorkspaceModel.key)
            #expect(reloaded !== loaded)
            #expect(reloaded.maxPixelLength == sample.normalized)
            #expect(((freshDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedOnRead))

            let currentValue = loaded.maxPixelLength
            loaded.maxPixelLength = currentValue
            let expectedAfterAssignment: [String: Any] = [rawKey: sample.normalized, sentinelKey: sentinel]
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expectedAfterAssignment))
        }

        let writable = ToolWorkspaceRepository(defaults: defaults).model(for: ImageCompressorToolWorkspaceModel.key)
        for sample in samples {
            writable.maxPixelLength = sample.raw
            let expected: [String: Any] = [rawKey: sample.normalized, sentinelKey: sentinel]
            #expect(writable.maxPixelLength == sample.raw)
            #expect(defaults.object(forKey: rawKey) as? Int == sample.normalized)
            #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
            let freshDefaults = try #require(UserDefaults(suiteName: suite))
            let reloaded = ToolWorkspaceRepository(defaults: freshDefaults).model(for: ImageCompressorToolWorkspaceModel.key)
            #expect(reloaded !== writable)
            #expect(reloaded.maxPixelLength == sample.normalized)
            #expect(((freshDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: expected))
            #expect(writable.maxPixelLength == sample.raw)
        }
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "ImageWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @MainActor
    private static func makePNGData() throws -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let data = bitmap.representation(using: .png, properties: [:]) else {
            throw ImageWorkflowFailure.unreadableImage
        }
        return data
    }

}

struct FileAndFaviconWorkspaceRetentionTests {
    @MainActor
    @Test func faviconAndFileDetectorSessionsSurviveNavigationButNotRelaunch() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)

        let favicon = repository.model(for: FaviconOutputSetSession.workspaceKey)
        favicon.rejectImageInput("favicon-session-error")
        let detector = repository.model(for: FileTypeDetectorSession.workspaceKey)
        detector.rejectMultipleFileDrop()

        #expect(repository.model(for: FaviconOutputSetSession.workspaceKey) === favicon)
        #expect(favicon.error == "favicon-session-error")
        #expect(repository.model(for: FileTypeDetectorSession.workspaceKey) === detector)
        #expect(detector.error == SingleFileDropResolver.multipleFilesDiagnostic)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
        let relaunchedFavicon = relaunched.model(for: FaviconOutputSetSession.workspaceKey)
        let relaunchedDetector = relaunched.model(for: FileTypeDetectorSession.workspaceKey)
        #expect(relaunchedFavicon.source == nil)
        #expect(relaunchedFavicon.icons.isEmpty)
        #expect(relaunchedFavicon.error == nil)
        #expect(relaunchedDetector.selectedFileURL == nil)
        #expect(relaunchedDetector.report == nil)
        #expect(relaunchedDetector.error == nil)
    }

    @MainActor
    @Test func faviconGenerationCompletesWhileOnlyRepositoryOwnsTheSession() async throws {
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        let key = ToolWorkspaceKey(
            toolID: ToolID(rawValue: "favicon-generator"),
            slot: "continuity-test"
        ) { _ in
            FaviconOutputSetSession(outputSpecs: [FaviconOutputSpec(size: 16)])
        }
        let session = repository.model(for: key)
        let url = URL(fileURLWithPath: "/tmp/retained-favicon.png")
        let imageData = try Self.makePNGData()
        let client = ImageWorkflowClient(reader: .constant(data: imageData))

        session.receiveImageURL(url, client: client, generator: { _, sizes in
            Thread.sleep(forTimeInterval: 0.15)
            return sizes.map {
                GeneratedIcon(size: $0, data: Data([UInt8($0)]), pixelWidth: $0, pixelHeight: $0, format: .png)
            }
        })

        let restoredWhileRunning = repository.model(for: key)
        #expect(restoredWhileRunning === session)
        try await waitUntil { !restoredWhileRunning.icons.isEmpty }
        #expect(restoredWhileRunning.icons.map(\.size) == [16])
        #expect(restoredWhileRunning.error == nil)
    }

    @MainActor
    @Test func fileInspectionCompletesWhileOnlyRepositoryOwnsTheSession() async throws {
        let repository = ToolWorkspaceRepository(defaults: Self.defaults())
        let key = ToolWorkspaceKey(
            toolID: ToolID(rawValue: "file-type-detector"),
            slot: "continuity-test"
        ) { _ in
            FileTypeDetectorSession(reader: SlowRetentionFileTypeReader())
        }
        let session = repository.model(for: key)
        session.inspect(URL(fileURLWithPath: "/tmp/retained.json"))

        let restoredWhileRunning = repository.model(for: key)
        #expect(restoredWhileRunning === session)
        try await waitUntil { restoredWhileRunning.report != nil }
        #expect(restoredWhileRunning.report?.fileName == "retained.json")
        #expect(restoredWhileRunning.error == nil)
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "FileAndFaviconWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @MainActor
    private static func makePNGData() throws -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let data = bitmap.representation(using: .png, properties: [:]) else {
            throw ImageWorkflowFailure.unreadableImage
        }
        return data
    }
}

private struct SlowRetentionFileTypeReader: FileTypeFileReading {
    func metadata(for url: URL) throws -> FileTypeFileMetadata {
        Thread.sleep(forTimeInterval: 0.15)
        return FileTypeFileMetadata(byteCount: 2)
    }

    func readLeadingSample(from url: URL, maxByteCount: Int) throws -> (data: Data, byteCount: Int64) {
        (Data("{}".utf8.prefix(maxByteCount)), 2)
    }
}

struct TimeWorkspaceRetentionTests {
    @MainActor
    @Test func chronometerUsesRetainedMonotonicStateAndRelaunchResets() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: ChronometerToolWorkspaceModel.key)

        workspace.chronometer.start(at: 10)
        let lap = ChronometerLap(interval: 2.5, split: 2.5)
        #expect(workspace.chronometer.recordLap(at: 12.5) == lap)

        let restored = repository.model(for: ChronometerToolWorkspaceModel.key)
        #expect(restored === workspace)
        #expect(restored.chronometer.isRunning)
        #expect(restored.chronometer.elapsed(at: 15) == 5)
        #expect(restored.chronometer.laps == [lap])

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: ChronometerToolWorkspaceModel.key)
        #expect(relaunched !== workspace)
        #expect(!relaunched.chronometer.isRunning)
        #expect(relaunched.chronometer.elapsed(at: 15) == 0)
        #expect(relaunched.chronometer.laps.isEmpty)
    }

    @MainActor
    @Test func dateCalculatorWorkSurvivesNavigationAndRelaunchResets() {
        let defaults = Self.defaults()
        let repository = ToolWorkspaceRepository(defaults: defaults)
        let workspace = repository.model(for: DateCalcToolWorkspaceModel.key)

        workspace.session.includeEndDate = true
        workspace.session.amount = 45
        workspace.session.op = .subtract
        workspace.session.markStartInvalidPaste()

        let restored = repository.model(for: DateCalcToolWorkspaceModel.key)
        #expect(restored === workspace)
        #expect(restored.session.includeEndDate)
        #expect(restored.session.amount == 45)
        #expect(restored.session.op == .subtract)
        #expect(restored.session.startInputError != nil)

        let relaunched = ToolWorkspaceRepository(defaults: defaults)
            .model(for: DateCalcToolWorkspaceModel.key)
        #expect(relaunched !== workspace)
        #expect(!relaunched.session.includeEndDate)
        #expect(relaunched.session.amount == 30)
        #expect(relaunched.session.op == .add)
        #expect(relaunched.session.startInputError == nil)
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "TimeWorkspaceRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
