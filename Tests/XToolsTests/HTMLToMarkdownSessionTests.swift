import XToolsCore
import Foundation
import Testing
@testable import XTools

@MainActor
struct HTMLToMarkdownSessionTests {
    @Test func clearingALargePasteBeforeDebounceSkipsParsing() async throws {
        let started = HTMLSessionAtomicCounter()
        let session = HTMLToMarkdownSession(manualOperation: { _ in
            started.increment()
            return HTMLToMarkdownConversionResult(markdown: "late")
        })
        let threshold = try #require(HTMLToMarkdownInputBudget.manual.completedResultThreshold)
        session.userEditedHTML(String(repeating: "x", count: threshold + 1))
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.phase == .waitingForManualConversion)
        session.clear()
        try await Task.sleep(for: IndexDebouncer.keystrokeDebounce)
        #expect(started.value == 0)
        #expect(session.phase == .idle)
        #expect(session.markdown.isEmpty)
    }

    @Test func manualParsingDoesNotOverlapWhenThePreviousParserCannotStopImmediately() async throws {
        let started = HTMLSessionAtomicCounter()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let session = HTMLToMarkdownSession(manualOperation: { html in
            started.increment()
            if html == "first" {
                // 模拟尚未到达下一次取消检查的同步解析。
                guard release.wait(timeout: .now() + 10) == .success else { throw TestTimeoutError() }
            }
            return HTMLToMarkdownConversionResult(markdown: html)
        }, manualDebounce: .zero)
        session.userEditedHTML("first")
        try await waitUntil { started.value == 1 }
        session.userEditedHTML("second")
        try await waitUntil { session.phase != .waitingForManualConversion }
        try await Task.sleep(for: .milliseconds(50))
        #expect(started.value == 1)
        #expect(session.markdown.isEmpty)
        session.userEditedHTML("latest")
        release.signal()
        try await waitUntil { session.phase == .ready }
        #expect(session.markdown == "latest")
        #expect(started.value == 2)
    }

    @Test func articleOptionStaysWithTheInFlightURLUntilItFinishes() async throws {
        let session = HTMLToMarkdownSession(urlOperation: { _, articleOnly, _ in
            let mode = articleOnly ? "article" : "full"
            return Self.urlResult(title: mode, marker: mode)
        })
        session.urlText = "https://example.com"
        session.fetchURL()
        session.setExtractArticleOnly(false)
        #expect(session.extractArticleOnly)
        try await waitUntil { session.markdown == "article" && session.phase == .ready }

        session.setExtractArticleOnly(false)
        #expect(!session.extractArticleOnly)
        try await waitUntil { session.markdown == "full" && session.phase == .ready }
    }

    @Test func conversionDetailsFollowTheCurrentResultAndClearWithInput() async throws {
        let session = HTMLToMarkdownSession(
            manualOperation: { _ in
                HTMLToMarkdownConversionResult(markdown: "visible", warnings: [
                    .completedInputExceedsThreshold(512_000), .unsupportedElement("canvas")
                ])
            },
            manualDebounce: .milliseconds(10)
        )
        session.userEditedHTML("<canvas>visible</canvas>")
        try await waitUntil { session.phase == .ready }
        #expect(session.diagnostic?.details.count == 2)
        #expect(session.diagnostic?.message == session.warning)
        session.userEditedHTML("<p>new</p>")
        #expect(session.diagnostic == nil)
        session.clear()
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.diagnostic == nil)
    }

    @Test func urlRunPublishesStagesAndCleanedResult() async throws {
        let recorder = HTMLSessionStageRecorder()
        let result = Self.urlResult(title: "Article", marker: "ready")
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, progress in
                for stage in [
                    HTMLToMarkdownURLPipelineStage.fetching,
                    .extracting,
                    .converting
                ] {
                    await progress(stage)
                    await recorder.append(stage)
                }
                return result
            },
            manualOperation: { _ in
                HTMLToMarkdownConversionResult(markdown: "manual")
            },
            manualDebounce: .milliseconds(10)
        )
        session.urlText = "https://example.com/article"

        session.fetchURL()
        try await waitUntil { session.phase == .ready }

        #expect(session.inputHTML == result.cleanedHTML)
        #expect(session.markdown == result.markdown)
        #expect(session.error == nil)
        #expect(session.warning == nil)
        #expect(await recorder.values == [.fetching, .extracting, .converting])
    }

    @Test func newerURLRunCannotBeOverwrittenByOlderResult() async throws {
        let session = HTMLToMarkdownSession(
            urlOperation: { urlText, _, progress in
                await progress(.fetching)
                if urlText.contains("slow") {
                    try await Task.sleep(for: .milliseconds(400))
                    return Self.urlResult(title: "Slow", marker: "slow")
                }
                try await Task.sleep(for: .milliseconds(50))
                return Self.urlResult(title: "Fast", marker: "fast")
            },
            manualOperation: { _ in HTMLToMarkdownConversionResult(markdown: "manual") },
            manualDebounce: .milliseconds(10)
        )

        session.urlText = "https://example.com/slow"
        session.fetchURL()
        session.urlText = "https://example.com/fast"
        session.fetchURL()

        try await waitUntil { session.markdown == "fast" }
        try await Task.sleep(for: .milliseconds(500))

        #expect(session.markdown == "fast")
        #expect(session.inputHTML.contains("fast"))
        #expect(session.phase == .ready)
    }

    @Test func manualConversionRunsOffMainThreadAfterDebounce() async throws {
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, _ in Self.urlResult(title: "URL", marker: "url") },
            manualOperation: { html in
                HTMLToMarkdownConversionResult(
                    markdown: Thread.isMainThread ? "main" : "background:\(html)"
                )
            },
            manualDebounce: .milliseconds(10)
        )

        session.userEditedHTML("<p>Hello</p>")
        try await waitUntil { session.phase == .ready }

        #expect(session.markdown == "background:<p>Hello</p>")
    }

    @Test func clearCancelsWorkWithoutPublishingFailure() async throws {
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, progress in
                await progress(.fetching)
                try await Task.sleep(for: .milliseconds(350))
                throw HTMLReadableArticleExtractionError.readabilityMalformedResult
            },
            manualOperation: { _ in HTMLToMarkdownConversionResult(markdown: "manual") },
            manualDebounce: .milliseconds(10)
        )
        session.urlText = "https://example.com"

        session.fetchURL()
        session.clear()
        try await Task.sleep(for: .milliseconds(450))

        #expect(session.phase == .idle)
        #expect(session.inputHTML.isEmpty)
        #expect(session.markdown.isEmpty)
        #expect(session.error == nil)
        #expect(session.warning == nil)
    }

    @Test func publishingFetchedHTMLDoesNotTriggerManualConversion() async throws {
        let counter = HTMLSessionAtomicCounter()
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, progress in
                await progress(.fetching)
                return Self.urlResult(title: "URL", marker: "url")
            },
            manualOperation: { _ in
                counter.increment()
                return HTMLToMarkdownConversionResult(markdown: "manual")
            },
            manualDebounce: .milliseconds(10)
        )
        session.urlText = "https://example.com"

        session.fetchURL()
        try await waitUntil { session.phase == .ready }
        try await Task.sleep(for: .milliseconds(80))

        #expect(counter.value == 0)
        #expect(session.markdown == "url")
    }

    @Test func typedFailuresMapToStableDiagnosticsAndCanRecover() async throws {
        let attempts = HTMLSessionAtomicCounter()
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, _ in
                if attempts.incrementAndRead() == 1 {
                    throw HTMLToMarkdownURLFetchError.unsupportedContentType
                }
                return Self.urlResult(title: "Recovered", marker: "recovered")
            },
            manualOperation: { _ in HTMLToMarkdownConversionResult(markdown: "manual") },
            manualDebounce: .milliseconds(10)
        )
        session.urlText = "https://example.com"

        session.fetchURL()
        try await waitUntil { session.phase == .failed }
        #expect(session.error == "URL 返回的不是 HTML 页面。")
        #expect(session.markdown.isEmpty)

        session.fetchURL()
        try await waitUntil { session.phase == .ready }
        #expect(session.markdown == "recovered")
        #expect(session.error == nil)
    }

    @Test func invalidURLIsInterceptedSynchronouslyWithoutEnteringFetchingPhase() async {
        let opCounter = HTMLSessionAtomicCounter()
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, _ in
                opCounter.increment()
                return Self.urlResult(title: "ShouldNotRun", marker: "should_not_run")
            }
        )
        session.urlText = "123"

        session.fetchURL()

        #expect(session.phase == .failed)
        #expect(session.isURLProcessing == false)
        #expect(session.error == "URL 格式无效；仅支持 http 或 https 地址。")
        #expect(session.formatAttempt == 1)
        #expect(session.markdown.isEmpty)
        #expect(opCounter.value == 0)
    }

    @Test func editingURLTextClearsPreviousValidationError() {
        let session = HTMLToMarkdownSession()
        session.urlText = "123"
        session.fetchURL()

        #expect(session.error != nil)
        #expect(session.phase == .failed)

        session.urlText = "1234"
        #expect(session.error == nil)
        #expect(session.phase == .idle)
    }

    @Test func privateNetworkURLIsInterceptedWithDedicatedDiagnostic() {
        let session = HTMLToMarkdownSession()
        session.urlText = "http://localhost:3000"
        session.fetchURL()

        #expect(session.phase == .failed)
        #expect(session.isURLProcessing == false)
        #expect(session.error == "不允许访问本地或私有网络地址。")
        #expect(session.formatAttempt == 1)
    }

    @Test func rapidManualEditsDoNotPublishCancelledConversion() async throws {
        let started = HTMLSessionAtomicCounter()
        let finished = HTMLSessionAtomicCounter()
        let cancelled = HTMLSessionAtomicCounter()
        let firstOperationGate = HTMLSessionManualOperationGate()
        defer { firstOperationGate.release() }
        let session = HTMLToMarkdownSession(
            urlOperation: { _, _, _ in Self.urlResult(title: "URL", marker: "url") },
            manualOperation: { html in
                started.increment()
                if html == "<p>first</p>" {
                    do {
                        try firstOperationGate.waitForRelease()
                    } catch is CancellationError {
                        cancelled.increment()
                        throw CancellationError()
                    }
                }
                try Task.checkCancellation()
                finished.increment()
                return HTMLToMarkdownConversionResult(markdown: "done:\(html)")
            },
            manualDebounce: .milliseconds(30)
        )

        session.userEditedHTML("<p>first</p>")
        try await waitUntil { started.value == 1 }
        session.userEditedHTML("<p>second</p>")
        firstOperationGate.release()
        try await waitUntil { cancelled.value == 1 }
        try await waitUntil { session.markdown == "done:<p>second</p>" }

        #expect(session.markdown == "done:<p>second</p>")
        #expect(session.phase == .ready)
        #expect(finished.value == 1)
    }

    @Test func manualLargeInputKeepsCompletedOutputAndUsesFactualWarning() async throws {
        let session = HTMLToMarkdownSession(manualDebounce: .milliseconds(1))
        let html = "<p>" + String(repeating: "x", count: 512_001) + "</p>"

        session.userEditedHTML(html)
        try await waitUntil { session.phase == .ready }

        #expect(!session.markdown.isEmpty)
        #expect(session.error == nil)
        #expect(session.warning == "输入超过 500 KB，本次已完成转换。")
    }

    @Test func manualInputAbovePreParseLimitClearsOutputWithStableError() async throws {
        let session = HTMLToMarkdownSession(manualDebounce: .milliseconds(1))
        let html = "<p>" + String(repeating: "x", count: HTMLToMarkdownInputBudget.manual.preParseByteLimit + 1) + "</p>"

        session.userEditedHTML(html)
        try await waitUntil { session.phase == .failed }

        #expect(session.markdown.isEmpty)
        #expect(session.warning == nil)
        #expect(session.error == "输入超过 5 MB，未开始转换。")
    }

    @Test func unexpectedManualFailurePublishesStableRedactedDiagnostic() async throws {
        let sensitiveDetail = "/Users/private/secret.html parser exploded"
        let session = HTMLToMarkdownSession(
            manualOperation: { _ in
                throw HTMLSessionUnexpectedManualError.failed(sensitiveDetail)
            },
            manualDebounce: .milliseconds(1)
        )

        session.userEditedHTML("<p>input</p>")
        try await waitUntil { session.phase == .failed }

        #expect(session.markdown.isEmpty)
        #expect(session.warning == nil)
        #expect(session.error == "HTML 转换失败，输入内容无法解析。")
        #expect(session.error?.contains(sensitiveDetail) == false)
        ToolDiagnosticContract.expectFactual(session.error ?? "", sensitiveInputs: [sensitiveDetail])
        #expect(session.formatAttempt == 1)
    }

    @Test func everyHTMLInputActionRevokesPreviewAuthorizationEvenForTheSameResult() async throws {
        let session = HTMLToMarkdownSession(
            manualOperation: { _ in HTMLToMarkdownConversionResult(markdown: "same") },
            manualDebounce: .milliseconds(1)
        )
        let initialGeneration = session.previewAuthorizationGeneration

        session.userEditedHTML("<p>first</p>")
        try await waitUntil { session.markdown == "same" }
        let firstGeneration = session.previewAuthorizationGeneration

        session.userEditedHTML("<p>second</p>")
        try await waitUntil { session.phase == .ready && session.inputHTML.contains("second") }

        #expect(firstGeneration > initialGeneration)
        #expect(session.previewAuthorizationGeneration > firstGeneration)
        #expect(session.markdown == "same")
    }

    nonisolated private static func urlResult(title: String, marker: String) -> HTMLToMarkdownURLResult {
        HTMLToMarkdownURLResult(
            finalURL: URL(string: "https://example.com/\(marker)")!,
            title: title,
            cleanedHTML: "<div id=\"readability-page-1\"><h2>\(title)</h2><p>\(marker)</p></div>",
            markdown: marker,
            warnings: []
        )
    }
}

private actor HTMLSessionStageRecorder {
    private(set) var values: [HTMLToMarkdownURLPipelineStage] = []

    func append(_ stage: HTMLToMarkdownURLPipelineStage) {
        values.append(stage)
    }
}

private typealias HTMLSessionAtomicCounter = TestLockedCounter

private final class HTMLSessionManualOperationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func release() {
        lock.withLock { released = true }
    }

    func waitForRelease() throws {
        while !lock.withLock({ released }) {
            try Task.checkCancellation()
            Thread.sleep(forTimeInterval: 0.001)
        }
        try Task.checkCancellation()
    }
}

private enum HTMLSessionUnexpectedManualError: Error, Sendable {
    case failed(String)
}
