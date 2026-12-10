import SwiftUI
import UniformTypeIdentifiers
import XToolsCore

enum IndexTextConversionOutputPresentation: Hashable, Sendable {
    case standard
    case nativeReadOnlyText
    case markdownPreview
}

enum IndexTextConversionSaveResult: Equatable, Sendable {
    case saved
    case cancelled
    case failed
}

enum IndexTextConversionSaveContentType {
    static func contentType(for fileName: String) -> UTType? {
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension
        guard !fileExtension.isEmpty else {
            return nil
        }
        return UTType(filenameExtension: fileExtension)
    }
}

@MainActor
protocol IndexTextConversionTextSaving {
    func saveText(_ text: String, fileName: String, outputPanel: FileOutputPanelClient) async -> IndexTextConversionSaveResult
}

/// Sheet-based saver: selection suspends instead of running a synchronous
/// modal event loop.
@MainActor
struct AppKitIndexTextConversionTextSaver: IndexTextConversionTextSaving {
    func saveText(
        _ text: String,
        fileName: String,
        outputPanel: FileOutputPanelClient
    ) async -> IndexTextConversionSaveResult {
        guard !text.isEmpty else { return .failed }

        let fileExtension = URL(fileURLWithPath: fileName).pathExtension
        let timestampedBase = OutputFileNaming.timestampedBase(source: fileName, fallback: "output")
        let defaultFilename = fileExtension.isEmpty
            ? timestampedBase
            : "\(timestampedBase).\(fileExtension)"
        let request = FileOutputPanelRequest(
            defaultFilename: defaultFilename,
            allowedContentTypes: [
                IndexTextConversionSaveContentType.contentType(for: fileName) ?? .plainText
            ],
            prompt: "存储"
        )
        let url: URL
        do {
            guard let selectedURL = try await outputPanel.selectFile(request) else { return .cancelled }
            url = selectedURL
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }

        guard !Task.isCancelled else { return .cancelled }
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            return .saved
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }
}

/// In-pane processing state for workbench outputs (debounced conversion,
/// URL fetches): replaces the pane content without covering text.
struct IndexTextConversionProcessingSurface: View {
    let text: String

    var body: some View {
        IndexProgressLabel(message: text, layout: .centered)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(ToolTheme.editorBackground, in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                .strokeBorder(ToolTheme.border, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}
