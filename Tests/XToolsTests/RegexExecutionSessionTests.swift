@testable import XTools
import Combine
import XToolsCore
import Foundation
import os
import Testing

@MainActor
struct RegexExecutionSessionTests {
    @Test func publishesOnlyWholeMatchingOutputAndPhaseTransitions() async throws {
        let session = RegexExecutionSession()
        let source = "a12"
        var states: [RegexExecutionSession.State] = []
        let subscription = session.$state.sink { states.append($0) }
        defer { subscription.cancel() }

        session.run(pattern: #"\d+"#, text: source, flags: "g")
        try await waitUntil { session.state.result != nil }
        let output = try #require(session.state.result)
        #expect(output.report.matches.map(\.value) == ["12"])
        #expect(output.sourceText == source)
        #expect(states == [.idle, .running, .succeeded(output)])

        session.invalidate()
        #expect(states.last == .idle)
        #expect(states.count == 4)
    }

    @Test func outputIdentityRetainsExactSourceAndPatternBytes() throws {
        let composed = "é"
        let decomposed = "e\u{301}"
        let report = try RegexMatcher.analyze(pattern: "absent", in: composed, flags: "g")
        let first = RegexExecutionSession.MatchOutput(report: report, sourceText: composed)
        let changedSource = RegexExecutionSession.MatchOutput(report: report, sourceText: decomposed)
        #expect(first != changedSource)
        #expect(RegexExecutionSession.State.succeeded(first) != .succeeded(changedSource))

        let firstPattern = try RegexMatcher.analyze(pattern: composed, in: "unmatched", flags: "g")
        let secondPattern = try RegexMatcher.analyze(pattern: decomposed, in: "unmatched", flags: "g")
        #expect(firstPattern == secondPattern)
        let firstOutput = RegexExecutionSession.MatchOutput(report: firstPattern, sourceText: "unmatched")
        let secondOutput = RegexExecutionSession.MatchOutput(report: secondPattern, sourceText: "unmatched")
        #expect(firstOutput != secondOutput)
    }

    @Test func cancellationFromCurrentOperationLeavesNoResultOrError() async throws {
        let session = RegexExecutionSession()
        session.run(pattern: "a", text: "a", flags: "g") { _, _, _ in
            throw CancellationError()
        }
        #expect(session.state == .running)
        try await waitUntil { session.state == .idle }
        #expect(session.state.result == nil)
        #expect(session.state.error == nil)
    }

    @Test func reapplyingIdenticalPresetKeepsItsResult() async throws {
        let workspace = RegexToolWorkspaceModel()
        let preset = try #require(RegexMatcher.presets.first)
        workspace.applyPreset(preset)
        workspace.execution.run(pattern: workspace.pattern, text: workspace.text, flags: workspace.flags)
        try await waitUntil { workspace.execution.state.result?.report != nil }
        let report = try #require(workspace.execution.state.result?.report)

        workspace.applyPreset(preset)
        #expect(workspace.execution.state.result?.report == report)

        workspace.text = "changed example"
        workspace.applyPreset(preset)
        #expect(workspace.text == preset.exampleText)
        #expect(workspace.execution.state.result?.report == nil)
    }

    @Test func newerRunCannotBeOverwrittenByOlderResult() async throws {
        let oldStarted = OSAllocatedUnfairLock(initialState: false)
        let oldCancelled = OSAllocatedUnfairLock(initialState: false)
        let operation: RegexMatchOperation = { pattern, text, flags in
            if pattern == "slow" {
                oldStarted.withLock { $0 = true }
                let deadline = Date().addingTimeInterval(3)
                while !Task.isCancelled && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                oldCancelled.withLock { $0 = Task.isCancelled }
                try Task.checkCancellation()
            }
            return try RegexMatcher.analyze(pattern: pattern, in: text, flags: flags)
        }
        let session = RegexExecutionSession()

        session.run(pattern: "slow", text: "slow", flags: "g", operation: operation)
        try await waitUntil { oldStarted.withLock { $0 } }
        session.run(pattern: "fast", text: "fast", flags: "g", operation: operation)

        try await waitUntil { session.state.result?.report.pattern == "fast" }
        try await waitUntil { oldCancelled.withLock { $0 } }
        #expect(session.state.result?.report.pattern == "fast")
        #expect(session.state.result?.sourceText == "fast")
        #expect(session.state.error == nil)
        #expect(session.state != .running)
    }

    @Test func errorClearsOutputAndValidRunRecovers() async throws {
        let session = RegexExecutionSession()

        session.run(pattern: "(", text: "abc", flags: "g")
        try await waitUntil { session.state.error != nil }
        #expect(session.state.result?.report == nil)
        #expect(session.state.result?.sourceText == nil)

        session.run(pattern: #"\d+"#, text: "a12", flags: "g")
        try await waitUntil { session.state.result?.report.matches.first?.value == "12" }
        #expect(session.state.result?.sourceText == "a12")
        #expect(session.state.error == nil)
        #expect(session.state != .running)
    }

    @Test func emptyPatternCancelsAndClearsExistingState() async throws {
        let session = RegexExecutionSession()
        session.run(pattern: "abc", text: "abc", flags: "g")
        try await waitUntil { session.state.result?.report != nil }

        session.run(pattern: "", text: "private text", flags: "g")

        #expect(session.state == .idle)
    }

    @Test func catastrophicPatternCompletesOffMainActorWithFactualError() async throws {
        let session = RegexExecutionSession()
        let text = String(repeating: "A", count: 50_000) + "C"

        session.run(pattern: #"(A+)+\1B"#, text: text, flags: "g")
        #expect(session.state == .running)
        try await waitUntil { session.state.error != nil }

        #expect(session.state.error == "正则表达式计算量过大。")
        #expect(session.state.result?.report == nil)
        #expect(session.state.result?.sourceText == nil)
        ToolDiagnosticContract.expectFactual(
            session.state.error ?? "",
            sensitiveInputs: [String(text.prefix(256))]
        )
    }
}
