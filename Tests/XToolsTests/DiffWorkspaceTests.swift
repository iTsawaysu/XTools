@testable import XTools
@testable import XToolsCore
import Foundation
import Testing

@MainActor
struct DiffWorkspaceTests {
    @Test(arguments: [true, false])
    func firstPasteOnEachSideRunsTogetherButTypingOnThatSideStillCoalesces(leftFirst: Bool) async throws {
        let probe = DiffWorkspaceOperationProbe()
        let workspace = DiffToolWorkspaceModel(debounce: .seconds(120)) { request, _ in
            probe.recordStart(request)
            return DiffExecutionBinding()
        }
        defer { workspace.clear() }
        if leftFirst { workspace.left = "a" } else { workspace.right = "b" }
        if leftFirst { workspace.right = "b" } else { workspace.left = "a" }
        try await waitUntil(timeout: .seconds(5)) { !workspace.execution.isRunning }
        #expect(probe.startedCount == 1)
        #expect(probe.lastRequest?.left == "a")
        #expect(probe.lastRequest?.right == "b")

        workspace.left = "aa"
        workspace.right = "bb"
        try await Task.sleep(for: .milliseconds(50))
        #expect(workspace.execution.isRunning)
        #expect(probe.startedCount == 1)
    }

    @Test func clearDuringRunSynchronouslyEmptiesEveryStateAndRejectsLateResult() async throws {
        let probe = DiffWorkspaceOperationProbe()
        let workspace = DiffToolWorkspaceModel(
            kind: .text,
            debounce: .zero,
            operation: { request, _ in
                probe.recordStart(request)
                while !Task.isCancelled {
                    Thread.sleep(forTimeInterval: 0.002)
                }
                probe.recordCancellation()
                throw CancellationError()
            }
        )
        workspace.left = "private-left"
        try await waitUntil { probe.startedCount == 1 }

        workspace.clear()

        #expect(workspace.left.isEmpty)
        #expect(workspace.right.isEmpty)
        #expect(workspace.execution.binding == DiffExecutionBinding())
        #expect(!workspace.execution.isRunning)
        #expect(!workspace.hasAnyContent)
        try await waitUntil { probe.cancellationCount == 1 }
        #expect(workspace.execution.binding == DiffExecutionBinding())
    }

    @Test func optionsTriggerReschedulingAndReflectInRequest() async throws {
        let probe = DiffWorkspaceOperationProbe()
        let workspace = DiffToolWorkspaceModel(
            kind: .text,
            debounce: .zero,
            operation: { request, _ in
                probe.recordStart(request)
                return DiffExecutionBinding()
            }
        )

        workspace.left = "abc"
        workspace.right = "ABC"
        try await waitUntil { probe.startedCount >= 1 }

        workspace.ignoreCase = true
        try await waitUntil {
            if case .text(let options) = probe.lastRequest?.kind {
                return options.ignoreCase && !options.ignoreWhitespace
            }
            return false
        }

        workspace.ignoreWhitespace = true
        try await waitUntil {
            if case .text(let options) = probe.lastRequest?.kind {
                return options.ignoreCase && options.ignoreWhitespace
            }
            return false
        }

        workspace.clear()
        #expect(workspace.left.isEmpty)
        #expect(workspace.right.isEmpty)
        #expect(workspace.ignoreCase == true)
        #expect(workspace.ignoreWhitespace == true)
    }

    @Test func foldUnchangedIsPureProjectionAndDoesNotScheduleOperation() async throws {
        let probe = DiffWorkspaceOperationProbe()
        let workspace = DiffToolWorkspaceModel(
            kind: .json(labels: JSONDiffValidation.SideLabels(left: "L", right: "R")),
            debounce: .zero,
            operation: { request, _ in
                probe.recordStart(request)
                return DiffExecutionBinding()
            }
        )

        workspace.left = "{}"
        workspace.right = "{}"
        try await waitUntil { !workspace.execution.isRunning && probe.startedCount >= 1 }
        let callCount = probe.startedCount

        workspace.foldUnchanged = true
        try await Task.sleep(for: .milliseconds(100))

        #expect(probe.startedCount == callCount)
        if case .json(_, let options) = probe.lastRequest?.kind {
            #expect(options.foldUnchanged == false)
        } else {
            Issue.record("Expected JSON request")
        }
    }
}

private final class DiffWorkspaceOperationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storedStartedCount = 0
    private var storedCancellationCount = 0
    private var storedLastRequest: DiffExecutionRequest?

    var startedCount: Int {
        lock.withLock { storedStartedCount }
    }

    var cancellationCount: Int {
        lock.withLock { storedCancellationCount }
    }

    var lastRequest: DiffExecutionRequest? {
        lock.withLock { storedLastRequest }
    }

    func recordStart(_ request: DiffExecutionRequest) {
        lock.withLock {
            storedStartedCount += 1
            storedLastRequest = request
        }
    }

    func recordCancellation() {
        lock.withLock { storedCancellationCount += 1 }
    }
}
