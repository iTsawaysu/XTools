import AppKit
import Combine
import XToolsCore
import Darwin
import Foundation
import UniformTypeIdentifiers

@MainActor
struct ImageWorkflowClient {
    static var standardImageContentTypes: [UTType] {
        contentTypes(for: ImageFileFormat.supportedInputFormats)
    }

    static var faviconInputContentTypes: [UTType] {
        contentTypes(for: ImageFileFormat.supportedInputFormats.filter { $0 != .tiff })
    }

    private let dialog: ImageWorkflowDialog
    private let reader: ImageWorkflowFileReader
    private let writer: ImageWorkflowFileWriter

    init(
        dialog: ImageWorkflowDialog = ImageWorkflowDialog(),
        reader: ImageWorkflowFileReader = ImageWorkflowFileReader(),
        writer: ImageWorkflowFileWriter = ImageWorkflowFileWriter()
    ) {
        self.dialog = dialog
        self.reader = reader
        self.writer = writer
    }

    static func sheet(filePanel: FileInputPanelClient, outputPanel: FileOutputPanelClient) -> ImageWorkflowClient {
        ImageWorkflowClient(dialog: .sheet(filePanel: filePanel, outputPanel: outputPanel))
    }

    func prepareSelectionInBackground(
        from url: URL,
        allowedContentTypes: [UTType]
    ) async throws -> ImageInputSelection {
        let work = Task.detached(priority: .userInitiated) {
            try prepareSelectionData(from: url, allowedContentTypes: allowedContentTypes)
        }

        let prepared = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        return try makeSelection(from: url, prepared: prepared)
    }

    private func makeSelection(from url: URL, prepared: PreparedImageInputSelection) throws -> ImageInputSelection {
        guard let image = NSImage(data: prepared.previewData) else {
            throw ImageWorkflowFailure.unreadableImage
        }

        return ImageInputSelection(
            data: prepared.data,
            previewData: prepared.previewData,
            image: image,
            url: url,
            metadata: prepared.metadata
        )
    }

    /// 批量与单张转换共用导入变体：保持 1024px 预览清晰度（配合快速无过滤 PNG），
    /// 返回边界处即丢弃原图 data，只留元数据与预览字节。
    nonisolated func prepareImportOverview(
        from url: URL,
        allowedContentTypes: [UTType]
    ) throws -> ImageImportOverview {
        let selection = try prepareSelectionData(from: url, allowedContentTypes: allowedContentTypes)
        return ImageImportOverview(metadata: selection.metadata, previewData: selection.previewData)
    }

    /// 直出 `CGImage` 的单遍导入入口：免去二次 `CGImageSource` 构造以及 PNG 编解码往返。
    nonisolated func prepareDirectImportOverview(
        from url: URL,
        allowedContentTypes: [UTType],
        maxPreviewPixelLength: Int = 1024
    ) throws -> ImageDirectImportOverview {
        try Task.checkCancellation()
        do {
            let accessedSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if accessedSecurityScope { url.stopAccessingSecurityScopedResource() }
            }
            guard try reader.isRegularFile(at: url) else {
                throw ImageWorkflowFailure.notRegularFile
            }
            if let byteCount = try reader.byteCount(for: url) {
                try ImageProcessingBudget.validateInputByteCount(byteCount)
            }
            let data = try reader.readData(from: url)
            try ImageProcessingBudget.validateInputByteCount(data.count)
            let filenameExtension = url.pathExtension
            let inspected = try ImageProcessor.inspectAndPreviewCGImage(
                data: data,
                filenameExtension: filenameExtension,
                maxPreviewPixelLength: maxPreviewPixelLength
            )
            guard let format = inspected.metadata.format,
                  let actualContentType = UTType(format.utTypeIdentifier),
                  allowedContentTypes.contains(where: { actualContentType.conforms(to: $0) }) else {
                throw ImageWorkflowFailure.unsupportedInputType
            }
            try Task.checkCancellation()
            return ImageDirectImportOverview(
                metadata: inspected.metadata,
                previewImage: inspected.previewImage
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as ImageWorkflowFailure {
            throw failure
        } catch let processorError as ImageProcessorError {
            throw processorError
        } catch {
            throw ImageWorkflowFailure.readFailed
        }
    }

    nonisolated private func prepareSelectionData(
        from url: URL,
        allowedContentTypes: [UTType]
    ) throws -> PreparedImageInputSelection {
        let input = try prepareProcessingInput(from: url, allowedContentTypes: allowedContentTypes)
        let previewData = try ImageProcessor.previewImageData(data: input.data)
        try Task.checkCancellation()
        return PreparedImageInputSelection(data: input.data, metadata: input.metadata, previewData: previewData)
    }

    nonisolated func prepareProcessingInput(
        from url: URL,
        allowedContentTypes: [UTType]
    ) throws -> ImageProcessingInput {
        try Task.checkCancellation()
        do {
            let accessedSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if accessedSecurityScope { url.stopAccessingSecurityScopedResource() }
            }
            guard try reader.isRegularFile(at: url) else {
                throw ImageWorkflowFailure.notRegularFile
            }
            if let byteCount = try reader.byteCount(for: url) {
                try ImageProcessingBudget.validateInputByteCount(byteCount)
            }
            let data = try reader.readData(from: url)
            try ImageProcessingBudget.validateInputByteCount(data.count)
            let filenameExtension = url.pathExtension
            let metadata = try ImageProcessor.inspect(data: data, filenameExtension: filenameExtension)
            guard let format = metadata.format,
                  let actualContentType = UTType(format.utTypeIdentifier),
                  allowedContentTypes.contains(where: { actualContentType.conforms(to: $0) }) else {
                throw ImageWorkflowFailure.unsupportedInputType
            }
            try Task.checkCancellation()
            return ImageProcessingInput(
                data: data, filenameExtension: filenameExtension.isEmpty ? nil : filenameExtension,
                metadata: metadata
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as ImageWorkflowFailure {
            throw failure
        } catch let processorError as ImageProcessorError {
            throw processorError
        } catch {
            throw ImageWorkflowFailure.readFailed
        }
    }

    func saveProcessedImage(
        _ output: ProcessedImage,
        assessment: ImageOutputAssessment,
        defaultBasename: String
    ) async throws -> Bool {
        guard assessment.canSave else {
            throw ImageWorkflowFailure.blockedCompressionSave
        }
        return try await save(
            data: { output.data },
            defaultFilename: "\(defaultBasename).\(output.format.fileExtension)",
            allowedContentTypes: [Self.utType(for: output.format)]
        )
    }

    func saveArtifact(_ artifact: FaviconArtifact) async throws -> Bool {
        try await save(
            data: { artifact.data },
            defaultFilename: artifact.filename,
            allowedContentTypes: [Self.contentType(for: artifact)]
        )
    }

    func saveArtifacts(_ artifacts: [FaviconArtifact]) async throws -> Bool {
        try await saveAll(
            artifacts,
            prompt: "选择 Favicon 部署包保存目录",
            fixedFilenames: artifacts.map(\.filename)
        ) { artifact in
            (artifact.data, artifact.filename)
        }
    }

    /// 单张转换结果保存：conversion 没有"不得大于原图"的闸（canSave 恒真），
    /// 直接走保存面板与写入，不做 assessment 拦截。
    func saveConvertedImage(
        data: Data,
        format: ImageFileFormat,
        defaultBasename: String
    ) async throws -> Bool {
        try await save(
            data: { data },
            defaultFilename: "\(defaultBasename).\(format.fileExtension)",
            allowedContentTypes: [Self.utType(for: format)]
        )
    }

    func saveConvertedImage(
        at tempURL: URL,
        format: ImageFileFormat,
        defaultBasename: String
    ) async throws -> Bool {
        // Capture the accepted single-file result before showing the panel,
        // preserving save even if the workspace is reset while it is open.
        guard !Task.isCancelled else { return false }
        let snapshot = ConvertedImageSaveSnapshot(.init(
            basename: defaultBasename, tempURL: tempURL, format: format
        ))
        guard snapshot.isOpen else { throw ImageWorkflowFailure.saveFailed }
        defer { snapshot.close() }
        guard !Task.isCancelled,
              let url = try await dialog.selectSaveURL(
                defaultFilename: "\(defaultBasename).\(format.fileExtension)",
                allowedContentTypes: [Self.utType(for: format)]
              ), !Task.isCancelled else {
            return false
        }
        let writer = self.writer
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            if let fd = snapshot.fileDescriptor,
               try writer.cloneFromFileDescriptor(fd, to: url, replacingExisting: true) {
                return
            }
            let bytes = try snapshot.readData()
            try Task.checkCancellation()
            try writer.write(bytes, to: url)
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            throw ImageWorkflowFailure.normalizedSaveFailure(error)
        }
    }

    /// 批量保存转换结果：先固定临时文件，再选目录逐张克隆或写入
    /// `原名(去扩展).目标扩展`，目录内同名冲突自动追加 " 2"、" 3"…（含本批
    /// 已写入的文件），不覆盖；读取与写入失败均按该张失败计，沿用
    /// partialSaveFailed 语义。同卷默认文件系统优先走 APFS `fclonefileat` 零拷贝克隆。
    func saveConvertedImages(_ candidates: [BatchConversionSaveCandidate]) async throws -> Bool {
        guard !Task.isCancelled else { return false }
        // Pin session-owned local spool inodes before the first suspension:
        // reset/re-conversion may unlink paths as soon as MainActor yields.
        // Only descriptor opens happen here; image bytes stay on the worker.
        let snapshots = candidates.map(ConvertedImageSaveSnapshot.init)

        let result: Result<Bool, Error>
        do {
            result = .success(try await saveConvertedSnapshots(snapshots))
        } catch {
            result = .failure(error)
        }
        // Await cleanup even on panel cancellation or partial failure. Reads,
        // writes and closes never overlap, and no output bytes remain resident.
        await Task.detached { snapshots.forEach { $0.close() } }.value
        return try result.get()
    }

    private func saveConvertedSnapshots(_ snapshots: [ConvertedImageSaveSnapshot]) async throws -> Bool {
        guard !Task.isCancelled,
              let directory = try await dialog.selectDirectory(
                prompt: "保存",
                message: "已转换的 \(snapshots.count) 张图片将保存到所选文件夹"
              ),
              !Task.isCancelled else {
            return false
        }

        let writer = self.writer
        let work = Task.detached(priority: .userInitiated) {
            var savedCount = 0
            var reservedFilenames: Set<String> = []
            do {
                for snapshot in snapshots {
                    try Task.checkCancellation()
                    let stem = snapshot.candidate.basename.isEmpty ? "converted" : snapshot.candidate.basename
                    let filename = "\(stem).\(snapshot.candidate.format.fileExtension)"
                    try Self.writeUniqueConvertedSnapshot(
                        snapshot,
                        filename: filename,
                        in: directory,
                        reservedFilenames: &reservedFilenames,
                        writer: writer
                    )
                    savedCount += 1
                }
            } catch {
                if savedCount > 0 {
                    throw ImageWorkflowFailure.partialSaveFailed(savedCount: savedCount, totalCount: snapshots.count)
                }
                if error is CancellationError { throw error }
                throw ImageWorkflowFailure.normalizedSaveFailure(error)
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            return true
        } catch is CancellationError {
            return false
        }
    }

    nonisolated private static func writeUniqueConvertedSnapshot(
        _ snapshot: ConvertedImageSaveSnapshot,
        filename: String,
        in directory: URL,
        reservedFilenames: inout Set<String>,
        writer: ImageWorkflowFileWriter
    ) throws {
        if writer.usesDefaultFileSystem, let fd = snapshot.fileDescriptor {
            let name = filename as NSString
            var index = 1
            while true {
                try Task.checkCancellation()
                let candidate = index == 1 ? filename : "\(name.deletingPathExtension) \(index).\(name.pathExtension)"
                index += 1
                let url = directory.appendingPathComponent(candidate)
                guard !reservedFilenames.contains(candidate),
                      !FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    if try writer.cloneFromFileDescriptor(fd, to: url, replacingExisting: false) {
                        reservedFilenames.insert(candidate)
                        return
                    }
                    break
                } catch let error as NSError where isDestinationCollision(error) {
                    continue
                }
            }
        }
        let data = try snapshot.readData()
        try Task.checkCancellation()
        try writeUniqueConvertedImage(
            data,
            filename: filename,
            in: directory,
            reservedFilenames: &reservedFilenames,
            writer: writer
        )
    }

    /// 查重含目录内既有文件与本批已占用的名字（写入可能经缓冲 seam，
    /// 不能假设上一张已落盘），冲突时追加 " 2"、" 3"…，不覆盖。
    nonisolated private static func writeUniqueConvertedImage(
        _ data: Data,
        filename: String,
        in directory: URL,
        reservedFilenames: inout Set<String>,
        writer: ImageWorkflowFileWriter
    ) throws {
        let name = filename as NSString
        var index = 1
        while true {
            try Task.checkCancellation()
            let candidate = index == 1 ? filename : "\(name.deletingPathExtension) \(index).\(name.pathExtension)"
            index += 1
            let url = directory.appendingPathComponent(candidate)
            guard !reservedFilenames.contains(candidate),
                  !FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try writer.write(data, to: url, replacingExisting: false)
                reservedFilenames.insert(candidate)
                return
            } catch let error as NSError where isDestinationCollision(error) {
                continue
            }
        }
    }

    nonisolated private static func isDestinationCollision(_ error: NSError) -> Bool {
        (error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST))
            || (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError)
    }

    private static func utType(for format: ImageFileFormat) -> UTType {
        UTType(format.utTypeIdentifier) ?? .data
    }

    private static func contentType(for artifact: FaviconArtifact) -> UTType {
        UTType(mimeType: artifact.mediaType)
            ?? UTType(filenameExtension: (artifact.filename as NSString).pathExtension)
            ?? .data
    }

    private static func contentTypes(for formats: [ImageFileFormat]) -> [UTType] {
        formats.compactMap { UTType($0.utTypeIdentifier) }
    }

    /// 单文件保存的共享骨架：保存面板取消返回 false（静默取消），写入失败
    /// 统一抛 saveFailed。
    private func save(
        data: @escaping @Sendable () throws -> Data,
        defaultFilename: String,
        allowedContentTypes: [UTType]
    ) async throws -> Bool {
        guard !Task.isCancelled,
              let url = try await dialog.selectSaveURL(
                defaultFilename: defaultFilename,
                allowedContentTypes: allowedContentTypes
              ), !Task.isCancelled else {
            return false
        }

        let writer = self.writer
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let bytes = try data()
            try Task.checkCancellation()
            try writer.write(bytes, to: url)
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            throw ImageWorkflowFailure.normalizedSaveFailure(error)
        }
    }

    /// One serial background operation owns reads, collision names and writes;
    /// partial failure reports the files actually written before it stopped.
    private func saveAll<Item: Sendable>(
        _ items: [Item],
        prompt: String,
        message: String? = nil,
        fixedFilenames: [String]? = nil,
        item: @escaping @Sendable (Item) throws -> (data: Data, filename: String)
    ) async throws -> Bool {
        guard !Task.isCancelled,
              let directory = try await dialog.selectDirectory(prompt: prompt, message: message),
              !Task.isCancelled else {
            return false
        }

        let writer = self.writer
        let work = Task.detached(priority: .userInitiated) {
            var savedCount = 0
            var reservedFilenames: Set<String> = []
            do {
                if let fixedFilenames {
                    for filename in fixedFilenames {
                        try Task.checkCancellation()
                        if FileManager.default.fileExists(atPath: directory.appendingPathComponent(filename).path) {
                            throw ImageWorkflowFailure.destinationExists(filename)
                        }
                    }
                }
                for element in items {
                    try Task.checkCancellation()
                    let (data, filename) = try item(element)
                    try Task.checkCancellation()
                    if fixedFilenames == nil {
                        try Self.writeUniqueConvertedImage(
                            data,
                            filename: filename,
                            in: directory,
                            reservedFilenames: &reservedFilenames,
                            writer: writer
                        )
                    } else {
                        do {
                            try writer.write(
                                data, to: directory.appendingPathComponent(filename), replacingExisting: false
                            )
                        } catch let error as NSError where Self.isDestinationCollision(error) {
                            throw ImageWorkflowFailure.destinationExists(filename)
                        }
                    }
                    savedCount += 1
                }
            } catch {
                if savedCount > 0 {
                    throw ImageWorkflowFailure.partialSaveFailed(savedCount: savedCount, totalCount: items.count)
                }
                if error is CancellationError { throw error }
                throw ImageWorkflowFailure.normalizedSaveFailure(error)
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            return true
        } catch is CancellationError {
            return false
        }
    }
}

/// A read-only descriptor pins the accepted inode across atomic re-conversion
/// and reset. At most one descriptor per candidate is held; bytes are read one
/// image at a time. MainActor opens descriptors before suspension; ownership
/// then moves to the serial worker and awaited cleanup, never concurrently.
private final class ConvertedImageSaveSnapshot: @unchecked Sendable {
    let candidate: BatchConversionSaveCandidate
    private var handle: FileHandle?
    var isOpen: Bool { handle != nil }
    var fileDescriptor: Int32? { handle?.fileDescriptor }

    init(_ candidate: BatchConversionSaveCandidate) {
        self.candidate = candidate
        // Keep a failed open in its original position: preceding valid images
        // still save, then the existing partial-success contract reports it.
        handle = try? FileHandle(forReadingFrom: candidate.tempURL)
    }

    func readData() throws -> Data {
        guard let handle else { throw ImageWorkflowFailure.saveFailed }
        return try handle.readToEnd() ?? Data()
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    deinit {
        try? handle?.close()
    }
}
