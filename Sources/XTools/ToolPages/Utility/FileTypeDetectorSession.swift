import XToolsCore
import Foundation
import UniformTypeIdentifiers

struct FileTypeFileMetadata: Equatable, Sendable {
    let byteCount: Int64
}

protocol FileTypeFileReading: Sendable {
    func metadata(for url: URL) throws -> FileTypeFileMetadata
    func readLeadingSample(from url: URL, maxByteCount: Int) throws -> (data: Data, byteCount: Int64)
}

struct FoundationFileTypeFileReader: FileTypeFileReading {
    func metadata(for url: URL) throws -> FileTypeFileMetadata {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(
                forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey]
            )
        } catch {
            throw FileTypeDetector.InspectionIssue.metadataReadFailed
        }

        guard values.isRegularFile == true, values.isPackage != true else {
            throw FileTypeDetector.InspectionIssue.notRegularFile
        }
        guard let byteCount = values.fileSize else {
            throw FileTypeDetector.InspectionIssue.metadataReadFailed
        }
        return FileTypeFileMetadata(byteCount: Int64(byteCount))
    }

    func readLeadingSample(from url: URL, maxByteCount: Int) throws -> (data: Data, byteCount: Int64) {
        do {
            return try BoundedFileReader.withRegularFile(at: url) { handle, byteCount in
                (try handle.read(upToCount: maxByteCount) ?? Data(), byteCount)
            }
        } catch {
            throw FileTypeDetector.InspectionIssue.contentReadFailed
        }
    }
}

@MainActor
final class FileTypeDetectorSession: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "file-type-detector"

    static let workspaceKey = ToolWorkspaceKey<FileTypeDetectorSession>(toolID: toolID) { _ in
        FileTypeDetectorSession()
    }

    @ObservedState private(set) var selectedFileURL: URL?
    @ObservedState private(set) var fileName = ""
    @ObservedState private(set) var report: FileTypeReport?
    @ObservedState private(set) var error: String?
    @ObservedState private(set) var warning: String?
    @ObservedState private(set) var isInspecting = false

    var canReset: Bool {
        selectedFileURL != nil
            || !fileName.isEmpty
            || report != nil
            || error != nil
            || warning != nil
            || isInspecting
            || panelRequests.hasActiveRequest
    }

    private let reader: any FileTypeFileReading
    private let panelRequests = PanelRequestBox()
    private let workGate = AsyncWorkGate()

    init(reader: any FileTypeFileReading = FoundationFileTypeFileReader()) {
        self.reader = reader
    }

    @discardableResult
    func selectFile(filePanel: FileInputPanelClient) -> Task<Void, Never> {
        panelRequests.request(
            { try await filePanel.selectFile(FileInputPanelRequest(allowedContentTypes: [.data])) },
            onSuccess: { [weak self] url in
                guard let self else { return }
                self.inspect(url)
            },
            onError: { [weak self] message in
                self?.error = message
            }
        )
    }

    @discardableResult
    func inspect(_ url: URL) -> Task<Void, Never> {
        panelRequests.cancel()
        let generation = workGate.invalidate()

        selectedFileURL = url
        fileName = url.lastPathComponent
        report = nil
        error = nil
        warning = nil
        isInspecting = true

        let reader = self.reader

        enum InspectionOutcome: Sendable {
            case success(FileTypeReport, warning: String?)
            case failure(String)
            case cancelled
        }

        return workGate.runDetached {
            let accessedSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if accessedSecurityScope {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                try Task.checkCancellation()
                let metadata = try reader.metadata(for: url)
                try Task.checkCancellation()

                let sample: (data: Data, byteCount: Int64)?
                let prefixWarning: String?
                do {
                    sample = try reader.readLeadingSample(
                        from: url,
                        maxByteCount: FileTypeDetector.leadingByteReadLimit
                    )
                    prefixWarning = nil
                } catch {
                    sample = nil
                    prefixWarning = FileTypeDetector.diagnosticMessage(
                        for: error,
                        defaultIssue: .contentReadFailed
                    )
                }
                try Task.checkCancellation()
                let report = FileTypeDetector.inspect(
                    fileName: url.lastPathComponent,
                    byteCount: sample?.byteCount ?? metadata.byteCount,
                    leadingData: sample?.data
                )
                return InspectionOutcome.success(
                    report,
                    warning: prefixWarning ?? report.conflictDiagnostic
                )
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failure(
                    FileTypeDetector.diagnosticMessage(
                        for: error,
                        defaultIssue: .metadataReadFailed
                    )
                )
            }
        } publish: { [weak self] outcome in
            guard let self, self.workGate.isCurrent(generation) else { return }
            self.isInspecting = false
            switch outcome {
            case .success(let report, let warning):
                self.report = report
                self.fileName = report.fileName
                self.error = nil
                self.warning = warning
            case .failure(let message):
                self.report = nil
                self.error = message
                self.warning = nil
            case .cancelled:
                break
            }
        }
    }

    func reset() {
        panelRequests.cancel()
        cancelInspection()
        selectedFileURL = nil
        fileName = ""
        report = nil
        error = nil
        warning = nil
        isInspecting = false
    }

    func rejectMultipleFileDrop() {
        panelRequests.cancel()
        cancelInspection()
        selectedFileURL = nil
        fileName = ""
        report = nil
        error = SingleFileDropResolver.multipleFilesDiagnostic
        warning = nil
        isInspecting = false
    }

    private func cancelInspection() {
        workGate.invalidate()
        isInspecting = false
    }
}
