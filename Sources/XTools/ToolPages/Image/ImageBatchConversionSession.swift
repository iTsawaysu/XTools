import AppKit
import XToolsCore
import Foundation
import UniformTypeIdentifiers

enum ItemConversionState: Equatable {
    case idle
    case converting
    case done(BatchConversionOutput)
    case failed(String)
}

struct BatchConversionOutput: Equatable {
    let format: ImageFileFormat
    let pixelWidth: Int
    let pixelHeight: Int
    let originalByteCount: Int
    let quality: Double?
    let byteCount: Int
    let requiresExplicitLargerSave: Bool
    let summaryText: String
    let tempURL: URL
}

struct BatchConversionItem: Identifiable {
    let id: UUID
    let url: URL
    let filename: String
    let metadata: ImageMetadata
    var thumbnail: NSImage
    var thumbnailMaxPixelLength: Int = 1024
    var state: ItemConversionState = .idle
}

typealias BatchConversionImportPublisher = (_ items: [BatchConversionItem], _ publish: () -> Void) -> Void

typealias ImageSaveClientBuilder = @MainActor (
    _ filePanel: FileInputPanelClient,
    _ outputPanel: FileOutputPanelClient
) -> ImageWorkflowClient

struct OutputSpoolWriteFailure: Error {}

@MainActor
final class ImageBatchConversionSession: ObservableModel {
    let objectWillChange = ChangeSignal()
    private actor Worker {
        private var activeTask: Task<Void, Never>?

        private func enqueueSerialized<Output: Sendable>(
            _ body: @escaping @Sendable () async throws -> Output
        ) async throws -> Output {
            try Task.checkCancellation()
            let previous = activeTask
            let task = Task<Result<Output, Error>, Never> {
                await previous?.value
                do {
                    try Task.checkCancellation()
                    return .success(try await body())
                } catch {
                    return .failure(error)
                }
            }
            let completion = Task<Void, Never> { _ = await task.value }
            activeTask = completion
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            return try result.get()
        }

        func run<Output: Sendable>(_ operation: @escaping @Sendable () throws -> Output) async throws -> Output {
            try await enqueueSerialized {
                try Task.checkCancellation()
                return try operation()
            }
        }

        func runBatch<Input: Sendable, Output: Sendable>(
            _ inputs: [Input],
            maxConcurrency: Int,
            _ operation: @escaping @Sendable (Input) throws -> Output
        ) async throws -> [Result<Output, Error>] {
            try await enqueueSerialized {
                try Task.checkCancellation()
                guard inputs.count > 1, maxConcurrency > 1 else {
                    var results: [Result<Output, Error>] = []
                    results.reserveCapacity(inputs.count)
                    for input in inputs {
                        try Task.checkCancellation()
                        do {
                            results.append(.success(try operation(input)))
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            results.append(.failure(error))
                        }
                    }
                    return results
                }

                let limit = min(maxConcurrency, inputs.count)
                return try await withThrowingTaskGroup(of: (Int, Result<Output, Error>).self) { group in
                    var results = Array<Result<Output, Error>?>(repeating: nil, count: inputs.count)
                    var nextIndex = 0

                    func enqueueNext() {
                        guard nextIndex < inputs.count else { return }
                        let idx = nextIndex
                        let value = inputs[idx]
                        nextIndex += 1
                        group.addTask {
                            try Task.checkCancellation()
                            do {
                                return (idx, .success(try operation(value)))
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                return (idx, .failure(error))
                            }
                        }
                    }

                    for _ in 0..<limit { enqueueNext() }
                    while let (idx, outcome) = try await group.next() {
                        results[idx] = outcome
                        enqueueNext()
                    }
                    return results.compactMap { $0 }
                }
            }
        }
    }

    static let defaultMaximumItemCount = 100

    let spoolDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("xtools-image-converter", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    @ObservedState private(set) var items: [BatchConversionItem] = []
    @ObservedState private(set) var error: String?
    @ObservedState private(set) var isImporting = false
    @ObservedState private(set) var isProcessing = false
    @ObservedState private(set) var isSaving = false
    @ObservedState private(set) var outputsAreStale = false

    let maximumItemCount: Int

    private let panelRequests = PanelRequestBox()
    private var importTask: Task<Void, Never>?
    private var conversionTask: Task<Void, Never>?
    private var previewUpgradeTask: Task<Void, Never>?
    private let importGate = AsyncWorkGate()
    private let renderGate = AsyncWorkGate()
    private let worker = Worker()
    private var workflowClient = ImageWorkflowClient()
    private var allowedInputContentTypes: [UTType] = ImageWorkflowClient.standardImageContentTypes
    private let spoolWriter: ImageWorkflowFileWriter
    private let saveClientBuilder: ImageSaveClientBuilder

    init(
        maximumItemCount: Int = ImageBatchConversionSession.defaultMaximumItemCount,
        spoolWriter: ImageWorkflowFileWriter = ImageWorkflowFileWriter(),
        saveClientBuilder: @escaping ImageSaveClientBuilder = { filePanel, outputPanel in
            ImageWorkflowClient.sheet(filePanel: filePanel, outputPanel: outputPanel)
        }
    ) {
        self.maximumItemCount = maximumItemCount
        self.spoolWriter = spoolWriter
        self.saveClientBuilder = saveClientBuilder
    }

    deinit {
        importTask?.cancel()
        conversionTask?.cancel()
        previewUpgradeTask?.cancel()
        try? FileManager.default.removeItem(at: spoolDirectory)
    }

    var sourceImage: NSImage? {
        items.first?.thumbnail
    }

    var singleItem: BatchConversionItem? {
        items.count == 1 ? items[0] : nil
    }

    var completedCount: Int {
        items.count { item in
            if case .done = item.state { return true }
            return false
        }
    }

    var failedCount: Int {
        items.count { item in
            if case .failed = item.state { return true }
            return false
        }
    }

    var canSave: Bool {
        !outputsAreStale && !isImporting && !isProcessing && !isSaving && completedCount > 0
    }

    func selectImages(
        filePanel: FileInputPanelClient,
        allowedContentTypes: [UTType],
        client: ImageWorkflowClient = ImageWorkflowClient(),
        importPublisher: @escaping BatchConversionImportPublisher = { _, publish in publish() },
        onImport: @escaping () -> Void = {}
    ) {
        panelRequests.request(
            {
                let urls = try await filePanel.selectFiles(
                    FileInputPanelRequest(
                        allowedContentTypes: allowedContentTypes,
                        allowsMultipleSelection: true
                    )
                )
                return (urls?.isEmpty == false) ? urls : nil
            },
            onSuccess: { [weak self] urls in
                self?.receiveImageURLs(
                    urls,
                    allowedContentTypes: allowedContentTypes,
                    client: client,
                    importPublisher: importPublisher,
                    onImport: onImport
                )
            },
            onError: { [weak self] message in
                self?.error = message
            }
        )
    }

    func receiveImageURLs(
        _ urls: [URL],
        allowedContentTypes: [UTType],
        client: ImageWorkflowClient = ImageWorkflowClient(),
        importPublisher: @escaping BatchConversionImportPublisher = { _, publish in publish() },
        onImport: @escaping () -> Void = {}
    ) {
        guard !urls.isEmpty else { return }
        panelRequests.cancel()
        cancelImport()
        previewUpgradeTask?.cancel()
        previewUpgradeTask = nil
        error = nil
        isImporting = true
        let generation = importGate.token

        importTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            let acceptedCount = max(0, self.maximumItemCount - self.items.count)
            let acceptedURLs = Array(urls.prefix(acceptedCount))
            let overflowURLs = Array(urls.dropFirst(acceptedCount))
            let willBeSingleItem = self.items.isEmpty && acceptedURLs.count == 1
            let previewLimit = willBeSingleItem ? 1024 : 160
            let maxConcurrency = min(6, max(1, ProcessInfo.processInfo.activeProcessorCount))

            var imported: [BatchConversionItem] = []
            var skipped: [(name: String, reason: String)] = []

            if !acceptedURLs.isEmpty {
                do {
                    let outcomes = try await self.worker.runBatch(
                        acceptedURLs,
                        maxConcurrency: maxConcurrency
                    ) { url in
                        try client.prepareDirectImportOverview(
                            from: url,
                            allowedContentTypes: allowedContentTypes,
                            maxPreviewPixelLength: previewLimit
                        )
                    }
                    try Task.checkCancellation()
                    guard self.importGate.isCurrent(generation) else { return }

                    for (url, outcome) in zip(acceptedURLs, outcomes) {
                        switch outcome {
                        case .success(let overview):
                            let cgImage = overview.previewImage
                            let thumbnail = NSImage(
                                cgImage: cgImage,
                                size: NSSize(width: cgImage.width, height: cgImage.height)
                            )
                            imported.append(
                                BatchConversionItem(
                                    id: UUID(),
                                    url: url,
                                    filename: url.lastPathComponent,
                                    metadata: overview.metadata,
                                    thumbnail: thumbnail,
                                    thumbnailMaxPixelLength: previewLimit
                                )
                            )
                        case .failure(let error):
                            skipped.append((
                                name: url.lastPathComponent,
                                reason: ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .readFailed)
                            ))
                        }
                    }
                } catch is CancellationError {
                    if self.importGate.isCurrent(generation) { self.cancelImport() }
                    return
                } catch {
                    guard self.importGate.isCurrent(generation) else { return }
                    for url in acceptedURLs {
                        skipped.append((
                            name: url.lastPathComponent,
                            reason: ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .readFailed)
                        ))
                    }
                }
            }

            for url in overflowURLs {
                skipped.append((name: url.lastPathComponent, reason: "超出 \(self.maximumItemCount) 张上限"))
            }

            guard self.importGate.isCurrent(generation) else { return }
            self.isImporting = false
            self.importTask = nil
            if !imported.isEmpty {
                self.cancelConversion()
                self.workflowClient = client
                self.allowedInputContentTypes = allowedContentTypes
                importPublisher(imported) {
                    self.items.append(contentsOf: imported)
                }
                self.upgradeSingleItemPreviewIfNeeded()
            }
            self.error = Self.importSkipSummary(skipped)
            if !imported.isEmpty {
                onImport()
            }
        }
    }

    func convertAll(rendererProvider: @escaping @MainActor () -> ImageBackgroundOutputRenderer) {
        guard !items.isEmpty else { return }
        error = nil
        for index in items.indices {
            if case let .done(output) = items[index].state {
                Self.removeSpooledFile(at: output.tempURL)
            }
            items[index].state = .idle
        }
        isProcessing = true
        outputsAreStale = false
        cancelConversionTask()
        let generation = renderGate.invalidate()
        let client = workflowClient
        let allowedContentTypes = allowedInputContentTypes

        conversionTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            await self?.convertRemaining(
                fromIndex: 0,
                generation: generation,
                client: client,
                allowedContentTypes: allowedContentTypes,
                rendererProvider: rendererProvider
            )
        }
    }

    func convertPendingItems(rendererProvider: @escaping @MainActor () -> ImageBackgroundOutputRenderer) {
        guard !items.isEmpty, !isImporting else { return }
        if outputsAreStale {
            convertAll(rendererProvider: rendererProvider)
            return
        }
        guard items.contains(where: { $0.state == .idle }) else { return }
        error = nil
        isProcessing = true
        cancelConversionTask()
        let generation = renderGate.invalidate()
        let client = workflowClient
        let allowedContentTypes = allowedInputContentTypes

        conversionTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            await self?.convertRemaining(
                fromIndex: 0,
                generation: generation,
                client: client,
                allowedContentTypes: allowedContentTypes,
                rendererProvider: rendererProvider,
                skipsSettledItems: true
            )
        }
    }

    func invalidateOutputsForSettingsChange() {
        guard !items.isEmpty, !outputsAreStale else { return }
        outputsAreStale = true
        cancelConversion()
    }

    func clearOutputs() {
        cancelConversion()
        for index in items.indices {
            if case let .done(output) = items[index].state {
                Self.removeSpooledFile(at: output.tempURL)
            }
            items[index].state = .idle
        }
    }

    func removeItem(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        cancelActiveWork()
        if case let .done(output) = item.state {
            Self.removeSpooledFile(at: output.tempURL)
        }
        items.removeAll { $0.id == id }
        upgradeSingleItemPreviewIfNeeded()
    }

    private func upgradeSingleItemPreviewIfNeeded() {
        previewUpgradeTask?.cancel()
        previewUpgradeTask = nil
        guard items.count == 1 else { return }
        let item = items[0]
        guard item.thumbnailMaxPixelLength < 1024,
              max(item.metadata.pixelWidth, item.metadata.pixelHeight) > item.thumbnailMaxPixelLength else {
            return
        }
        let targetID = item.id
        let url = item.url
        let client = workflowClient
        let allowedTypes = allowedInputContentTypes
        let worker = self.worker
        previewUpgradeTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let overview = try? await worker.run({
                try client.prepareDirectImportOverview(
                    from: url,
                    allowedContentTypes: allowedTypes,
                    maxPreviewPixelLength: 1024
                )
            }) else { return }
            guard let self, !Task.isCancelled,
                  self.items.count == 1,
                  self.items[0].id == targetID else { return }
            let cgImage = overview.previewImage
            self.items[0].thumbnail = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
            self.items[0].thumbnailMaxPixelLength = 1024
        }
    }

    func reset() {
        panelRequests.cancel()
        cancelActiveWork()
        removeSpoolDirectory()
        items = []
        error = nil
        outputsAreStale = false
    }

    @discardableResult
    func saveAll(
        defaultBasename: String,
        filePanel: FileInputPanelClient,
        outputPanel: FileOutputPanelClient
    ) async -> ImageSaveOutcome {
        guard !isImporting, !isProcessing, !isSaving else { return .cancelled }
        guard !outputsAreStale else { return .blocked }
        let completed = items.compactMap { item -> BatchConversionSaveCandidate? in
            guard case let .done(output) = item.state else { return nil }
            return BatchConversionSaveCandidate(
                basename: OutputFileNaming.timestampedBase(source: item.filename, fallback: "converted"),
                tempURL: output.tempURL,
                format: output.format
            )
        }
        guard !completed.isEmpty else { return .blocked }
        isSaving = true
        defer { isSaving = false }
        let client = saveClientBuilder(filePanel, outputPanel)

        if completed.count == 1 {
            let candidate = completed[0]
            do {
                guard try await client.saveConvertedImage(
                    at: candidate.tempURL,
                    format: candidate.format,
                    defaultBasename: defaultBasename
                ) else { return .cancelled }
                error = nil
                return .saved
            } catch {
                self.error = nil
                return .failed(ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .saveFailed))
            }
        }

        do {
            guard try await client.saveConvertedImages(completed) else { return .cancelled }
            error = nil
            return .saved
        } catch let failure as ImageWorkflowFailure {
            self.error = nil
            if case let .partialSaveFailed(savedCount, totalCount) = failure {
                return .partiallySaved(savedCount: savedCount, totalCount: totalCount)
            }
            return .failed(ImageWorkflowFailure.diagnosticMessage(for: failure, unknownFailure: .saveFailed))
        } catch {
            self.error = nil
            return .failed(ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .saveFailed))
        }
    }

    private func convertRemaining(
        fromIndex start: Int,
        generation: Int,
        client: ImageWorkflowClient,
        allowedContentTypes: [UTType],
        rendererProvider: @escaping @MainActor () -> ImageBackgroundOutputRenderer,
        skipsSettledItems: Bool = false
    ) async {
        guard renderGate.isCurrent(generation) else { return }
        let render = rendererProvider()
        for index in start..<max(start, items.count) {
            guard renderGate.isCurrent(generation), index < items.count else { return }
            if skipsSettledItems {
                switch items[index].state {
                case .done, .failed:
                    continue
                case .idle, .converting:
                    break
                }
            }
            let itemID = items[index].id
            let url = items[index].url
            items[index].state = .converting
            do {
                let output = try await worker.run { [spoolDirectory, spoolWriter] in
                    let input = try client.prepareProcessingInput(from: url, allowedContentTypes: allowedContentTypes)
                    return try Self.renderAndSpool(
                        render, input, itemID: itemID, spoolDirectory: spoolDirectory, writer: spoolWriter
                    )
                }
                guard !Task.isCancelled, renderGate.isCurrent(generation),
                      index < items.count, items[index].id == itemID else {
                    Self.removeSpooledFile(at: output.tempURL)
                    return
                }
                items[index].state = .done(output)
            } catch is CancellationError {
                return
            } catch {
                guard renderGate.isCurrent(generation), index < items.count, items[index].id == itemID else { return }
                items[index].state = .failed(Self.itemFailureMessage(for: error))
            }
        }
        guard renderGate.isCurrent(generation) else { return }
        isProcessing = false
        conversionTask = nil
    }

    nonisolated private static func renderAndSpool(
        _ render: @escaping ImageBackgroundOutputRenderer,
        _ input: ImageProcessingInput,
        itemID: UUID,
        spoolDirectory: URL,
        writer: ImageWorkflowFileWriter
    ) throws -> BatchConversionOutput {
        let output = try render(input)
        try Task.checkCancellation()
        let tempURL = spoolDirectory.appendingPathComponent(
            "\(itemID.uuidString)-\(UUID().uuidString).\(output.format.fileExtension)"
        )
        do {
            try FileManager.default.createDirectory(at: spoolDirectory, withIntermediateDirectories: true)
            try writer.write(output.data, to: tempURL)
        } catch {
            throw OutputSpoolWriteFailure()
        }
        let assessment = ImageOutputPolicy.assess(output, for: .conversion)
        return BatchConversionOutput(
            format: output.format,
            pixelWidth: output.pixelWidth,
            pixelHeight: output.pixelHeight,
            originalByteCount: output.originalByteCount,
            quality: output.quality,
            byteCount: output.byteCount,
            requiresExplicitLargerSave: assessment.requiresExplicitLargerSave,
            summaryText: ImageOutputPresentation.processingOutputSummary(assessment),
            tempURL: tempURL
        )
    }

    static func itemFailureMessage(for error: Error) -> String {
        error is OutputSpoolWriteFailure
            ? "转换结果写入临时文件失败。"
            : ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .processingFailed(.conversion))
    }

    static func importSkipSummary(_ skipped: [(name: String, reason: String)]) -> String? {
        guard !skipped.isEmpty else { return nil }
        let details = skipped.map { "\(Self.abbreviatedName($0.name))（\(Self.compactReason($0.reason))）" }
        let shown = details.prefix(2).joined(separator: "、")
        let suffix = skipped.count > 2 ? "等" : ""
        return "已跳过 \(skipped.count) 张：\(shown)\(suffix)。"
    }

    private static func abbreviatedName(_ name: String) -> String {
        guard name.count > 16 else { return name }
        return "\(name.prefix(8))…\(name.suffix(7))"
    }

    private static func compactReason(_ reason: String) -> String {
        reason.hasSuffix("。") ? String(reason.dropLast()) : reason
    }

    private func cancelConversion() {
        cancelConversionTask()
        renderGate.invalidate()
        isProcessing = false
        for index in items.indices {
            if case .converting = items[index].state {
                items[index].state = .idle
            }
        }
    }

    private static func removeSpooledFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func removeSpoolDirectory() {
        try? FileManager.default.removeItem(at: spoolDirectory)
    }

    private func cancelConversionTask() {
        conversionTask?.cancel()
        conversionTask = nil
    }

    private func cancelActiveWork() {
        cancelImport()
        cancelConversion()
        previewUpgradeTask?.cancel()
        previewUpgradeTask = nil
    }

    private func cancelImport() {
        importTask?.cancel()
        importTask = nil
        importGate.invalidate()
        isImporting = false
    }

}
