import Combine
import XToolsCore
import Foundation

typealias HTMLToMarkdownURLOperation = @Sendable (
    _ urlText: String,
    _ extractArticleOnly: Bool,
    _ progress: @escaping HTMLToMarkdownURLPipeline.ProgressHandler
) async throws -> HTMLToMarkdownURLResult

typealias HTMLToMarkdownManualOperation = @Sendable (
    _ html: String
) throws -> HTMLToMarkdownConversionResult

// SwiftSoup 在同步解析期间可能来不及响应取消。一个会话内只允许一次解析，
// 排队时已过期的输入在进入解析器前退出。
private actor ManualHTMLParser {
    func convert(_ html: String, with operation: HTMLToMarkdownManualOperation) throws -> HTMLToMarkdownConversionResult {
        try Task.checkCancellation()
        return try operation(html)
    }
}

@MainActor
final class HTMLToMarkdownSession: ObservableObject {
    @Published var urlText = "" {
        didSet {
            guard urlText != oldValue else { return }
            revokeRemoteImageAuthorization()
            if error != nil {
                error = nil
            }
            if phase == .failed && inputHTML.isEmpty && markdown.isEmpty {
                phase = .idle
            }
        }
    }
    @Published private(set) var extractArticleOnly = true
    @Published private(set) var inputHTML = ""
    @Published private(set) var markdown = ""
    @Published private(set) var error: String?
    @Published private(set) var warning: String? {
        didSet { if warning == nil { diagnostic = nil } }
    }
    @Published private(set) var diagnostic: FormatDiagnostic?
    @Published private(set) var phase: HTMLToMarkdownSessionPhase = .idle
    @Published private(set) var formatAttempt = 0
    @Published private(set) var previewAuthorizationGeneration = 0

    private let urlOperation: HTMLToMarkdownURLOperation
    private let manualOperation: HTMLToMarkdownManualOperation
    private let parser = ManualHTMLParser()
    private let manualDebounce: Duration?
    private var edits = InputDebounce(IndexDebouncer.keystrokeDebounce)
    private let workGate = AsyncWorkGate()

    init(
        extractor: any HTMLReadableArticleExtracting = WebKitHTMLReadableArticleExtractor(),
        urlOperation: HTMLToMarkdownURLOperation? = nil,
        manualOperation: @escaping HTMLToMarkdownManualOperation = HTMLToMarkdownSession.defaultManualOperation,
        manualDebounce: Duration? = nil
    ) {
        if let urlOperation {
            self.urlOperation = urlOperation
        } else {
            let pipeline = HTMLToMarkdownURLPipeline(extractor: extractor)
            self.urlOperation = { urlText, extractArticleOnly, progress in
                try await pipeline.convert(urlText: urlText, extractArticleOnly: extractArticleOnly, progress: progress)
            }
        }
        self.manualOperation = manualOperation
        self.manualDebounce = manualDebounce
    }

    var isURLProcessing: Bool {
        HTMLToMarkdownSessionProjection.isURLProcessing(phase)
    }

    var processingText: String? {
        HTMLToMarkdownSessionProjection.processingText(phase)
    }

    var canClear: Bool {
        !urlText.isEmpty
            || !inputHTML.isEmpty
            || !markdown.isEmpty
            || error != nil
            || warning != nil
            || phase != .idle
    }

    func setExtractArticleOnly(_ enabled: Bool) {
        guard !isURLProcessing, extractArticleOnly != enabled else { return }
        extractArticleOnly = enabled
        revokeRemoteImageAuthorization()
        if !urlText.isEmpty {
            fetchURL()
        }
    }

    func fetchURL() {
        revokeRemoteImageAuthorization()
        let requestURLText = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestURLText.isEmpty else {
            _ = workGate.invalidate()
            markdown = ""
            error = HTMLToMarkdownDiagnostics.urlFetchErrorMessage(for: .emptyURL)
            warning = nil
            phase = .failed
            formatAttempt += 1
            return
        }

        do {
            _ = try HTMLToMarkdownURLFetchService.normalizedURL(from: requestURLText)
        } catch let fetchError as HTMLToMarkdownURLFetchError {
            _ = workGate.invalidate()
            markdown = ""
            self.error = HTMLToMarkdownDiagnostics.urlFetchErrorMessage(for: fetchError)
            warning = nil
            phase = .failed
            formatAttempt += 1
            return
        } catch {
            _ = workGate.invalidate()
            markdown = ""
            self.error = HTMLToMarkdownDiagnostics.urlFetchErrorMessage(for: .invalidURL)
            warning = nil
            phase = .failed
            formatAttempt += 1
            return
        }

        let currentGeneration = workGate.invalidate()
        markdown = ""
        error = nil
        warning = nil
        phase = .fetching
        let urlOperation = self.urlOperation

        let extractArticleOnly = self.extractArticleOnly

        workGate.schedule(debounce: .zero) { [weak self] in
            guard let self, self.workGate.isCurrent(currentGeneration) else { return }
            do {
                let result = try await urlOperation(
                    requestURLText,
                    extractArticleOnly,
                    { [weak self] stage in
                        await self?.receive(stage, generation: currentGeneration)
                    }
                )
                guard self.workGate.isCurrent(currentGeneration) else { return }

                self.inputHTML = result.cleanedHTML
                self.markdown = result.markdown
                
                if self.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.finishFailure("提取结果为空。页面可能由客户端 JS 动态渲染，或无有效文本内容。", generation: currentGeneration)
                    return
                }
                
                self.error = nil
                self.warning = HTMLToMarkdownDiagnostics.conversionWarningMessage(
                    for: result.warnings
                )
                self.diagnostic = HTMLToMarkdownDiagnostics.conversionWarningDiagnostic(for: result.warnings)
                self.phase = .ready
            } catch is CancellationError {
                // A new action, clear, or session deallocation owns the replacement state.
            } catch let conversionError as HTMLToMarkdownConversionError {
                self.finishFailure(
                    conversionError.localizedDescription,
                    generation: currentGeneration
                )
            } catch let fetchError as HTMLToMarkdownURLFetchError {
                self.finishFailure(
                    HTMLToMarkdownDiagnostics.urlFetchErrorMessage(for: fetchError),
                    generation: currentGeneration
                )
            } catch let extractionError as HTMLReadableArticleExtractionError {
                self.finishFailure(
                    extractionError.localizedDescription,
                    generation: currentGeneration
                )
            } catch {
                self.finishFailure(
                    HTMLToMarkdownDiagnostics.urlFetchErrorMessage(for: .requestFailed),
                    generation: currentGeneration
                )
            }
        }
    }

    func userEditedHTML(_ html: String) {
        revokeRemoteImageAuthorization()
        let currentGeneration = workGate.invalidate()
        inputHTML = html
        markdown = ""
        error = nil
        warning = nil

        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .idle
            return
        }

        phase = .waitingForManualConversion
        let manualOperation = self.manualOperation
        // 超过现有大文档提示阈值时，首次粘贴也留出合并编辑和清空的时间。
        let isLarge = HTMLToMarkdownInputBudget.manual.completedResultThreshold.map { trimmed.utf8.count > $0 } ?? false
        let delay = manualDebounce ?? (isLarge ? IndexDebouncer.keystrokeDebounce : edits.delay())

        workGate.schedule(debounce: delay) { [weak self, parser] in
            guard self?.workGate.isCurrent(currentGeneration) == true else { return }
            self?.phase = .converting(.manual)
            do {
                let result = try await parser.convert(trimmed, with: manualOperation)
                guard let self, self.workGate.isCurrent(currentGeneration) else { return }
                self.markdown = result.markdown
                self.error = nil
                self.warning = HTMLToMarkdownDiagnostics.conversionWarningMessage(
                    for: result.warnings
                )
                self.diagnostic = HTMLToMarkdownDiagnostics.conversionWarningDiagnostic(for: result.warnings)
                self.phase = .ready
            } catch is CancellationError {
                // Superseded generation or explicit cancel — do not publish markdown.
            } catch let conversionError as HTMLToMarkdownConversionError {
                self?.finishFailure(
                    conversionError.localizedDescription,
                    generation: currentGeneration
                )
            } catch {
                DiagnosticFallbackLog.record(error, context: "HTMLToMarkdownSession.convert")
                self?.finishFailure(
                    "HTML 转换失败，输入内容无法解析。",
                    generation: currentGeneration
                )
            }
        }
    }

    func clear() {
        revokeRemoteImageAuthorization()
        _ = workGate.invalidate()
        urlText = ""
        inputHTML = ""
        markdown = ""
        error = nil
        warning = nil
        phase = .idle
    }

    /// 停止进行中的 URL 抓取：失效当前世代让在途任务按 CancellationError
    /// 静默结束（不落错误诊断），页面状态立即回到抓取前的就绪态。
    func cancelURLFetch() {
        guard isURLProcessing else { return }
        _ = workGate.invalidate()
        phase = markdown.isEmpty && inputHTML.isEmpty ? .idle : .ready
    }

    private func receive(
        _ stage: HTMLToMarkdownURLPipelineStage,
        generation currentGeneration: Int
    ) {
        guard workGate.isCurrent(currentGeneration) else { return }
        switch stage {
        case .fetching:
            phase = .fetching
        case .extracting:
            phase = .extracting
        case .converting:
            phase = .converting(.url)
        }
    }

    private func finishFailure(_ message: String, generation currentGeneration: Int) {
        guard workGate.isCurrent(currentGeneration) else { return }
        markdown = ""
        error = message
        warning = nil
        phase = .failed
        formatAttempt += 1
    }

    private func revokeRemoteImageAuthorization() {
        previewAuthorizationGeneration &+= 1
    }

    nonisolated private static func defaultManualOperation(
        _ html: String
    ) throws -> HTMLToMarkdownConversionResult {
        try HTMLToMarkdownConverter.convert(
            html,
            options: .manual,
            shouldCancel: { Task.isCancelled }
        )
    }
}
