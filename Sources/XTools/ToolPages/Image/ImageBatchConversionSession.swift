import AppKit
import Combine
import XToolsCore
import Foundation
import UniformTypeIdentifiers

/// 列表中单张图片的转换状态。
enum ItemConversionState: Equatable {
    case idle
    case converting
    case done(BatchConversionOutput)
    case failed(String)
}

/// 完成的转换输出：指标摘要常驻内存，重载荷 data 落盘临时目录（spool）。
/// summaryText 与 requiresExplicitLargerSave 在转换完成时基于完整输出预计算
/// （assessment 不存储，避免其内嵌 ProcessedImage 钉住 data）；
/// 保存时从临时文件读取/拷贝，内存不随批量数量增长。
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

/// 批量转换的一行：URL + 元数据 + 小缩略图。
/// 导入完成后内存中不驻留原图 data；转换时再逐张经 reader 管线重读。
struct BatchConversionItem: Identifiable {
    let id: UUID
    let url: URL
    let filename: String
    let metadata: ImageMetadata
    var thumbnail: NSImage
    var thumbnailMaxPixelLength: Int = 1024
    var state: ItemConversionState = .idle
}

/// 页面拥有导入结果的展示动效：importPublisher 在会话内被调用，
/// publish() 由页面在共享 motion 事务内执行（对齐 ImageSelectionPublisher 的边界）。
typealias BatchConversionImportPublisher = (_ items: [BatchConversionItem], _ publish: () -> Void) -> Void

/// 保存用平台客户端的构造口：生产环境固定走 sheet 面板，测试注入假 writer/dialog。
typealias ImageSaveClientBuilder = @MainActor (
    _ filePanel: FileInputPanelClient,
    _ outputPanel: FileOutputPanelClient
) -> ImageWorkflowClient

/// 转换结果写入临时文件失败的专属标记：渲染/读取错误沿用共享诊断，
/// 仅落盘失败给出稳定专属诊断。
struct OutputSpoolWriteFailure: Error {}

@MainActor
final class ImageBatchConversionSession: ObservableObject {
    /// 显式异步串行化的后台工作器：无论是单张 `run` 还是多图并发 `runBatch`，
    /// 均通过 `activeTask` 串行链严格互斥，杜绝 actor reentrancy 导致导入与转换
    /// 或多轮多图导入并发交叠击穿内存峰值契约。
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

    /// 上限主要约束列表 UI 与保存循环时长；输出落盘后内存与批量数量解耦。
    static let defaultMaximumItemCount = 100

    /// 会话输出落盘子目录（惰性创建）；reset/deinit 删除整个子目录，
    /// App 退出遗留由系统 tmp 策略兜底。
    let spoolDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("xtools-image-converter", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    @Published private(set) var items: [BatchConversionItem] = []
    @Published private(set) var error: String?
    @Published private(set) var isImporting = false
    @Published private(set) var isProcessing = false
    @Published private(set) var isSaving = false
    @Published private(set) var outputsAreStale = false

    let maximumItemCount: Int

    private let panelRequests = PanelRequestBox()
    private var importTask: Task<Void, Never>?
    private var conversionTask: Task<Void, Never>?
    private var previewUpgradeTask: Task<Void, Never>?
    private let importGate = AsyncWorkGate()
    private let renderGate = AsyncWorkGate()
    private let worker = Worker()
    /// convertAll 重读磁盘时使用的最近一次导入管线（含 reader 与内容类型）。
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

    // MARK: - Presentation helpers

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

    // MARK: - Import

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
            // 仅当导入后总数可能为单张时才解码 1024px 舞台预览；多图批量队列缩略图
            // 仅展示 44×44pt，直接以 160px 解码可降 10x+ 解码与内存开销（删至单张时再按需升级）。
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

    // MARK: - Conversion

    /// 全量重转：新一轮使上一轮逐张取消（世代取消）；串行逐张读盘转换，
    /// 内存峰值 ≈ 单张。rendererProvider 在循环启动时取最新参数。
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

    /// 移除单张后续跑仍待转换的项：同一参数下已完成的输出依然有效，
    /// 不整批重置（与 convertAll 的参数变更全量重转相区分）。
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

    /// 当批量队列移除（或跳过失败项后）仅剩 1 张高分辨率原图时，异步将其缩略图从 160px
    /// 升级为 1024px，确保切回单图对比舞台时预览清晰不模糊。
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
        // 通过共享串行 Worker 排队执行，避免与 convertAll 同时读盘解码同一高分辨率原图。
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

    // MARK: - Save

    /// N=1 读临时文件走单文件保存面板；N>1 把落盘候选交给批量保存
    /// （选目录后逐张读取写入）。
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

    // MARK: - Private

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

    /// 后台执行渲染并原子落盘：输出 data 不随结果回主线程，
    /// 内存峰值保持单张。落盘失败按该张失败处理，不阻塞其余。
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

    /// 渲染/读取错误沿用共享诊断；落盘失败给出稳定专属诊断。
    static func itemFailureMessage(for error: Error) -> String {
        error is OutputSpoolWriteFailure
            ? "转换结果写入临时文件失败。"
            : ImageWorkflowFailure.diagnosticMessage(for: error, unknownFailure: .processingFailed(.conversion))
    }

    /// 跳过项汇总诊断：最多展开两条明细（文件名截断），其余计数。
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

    // MARK: - Spool cleanup

    /// 落盘清理不抛错：个别临时文件的残留由系统 tmp 策略兜底。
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
