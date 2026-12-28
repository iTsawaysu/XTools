import XToolsCore
import Foundation

@MainActor
final class IndexFormatExecutionSession: ObservableModel {
    let objectWillChange = ChangeSignal()
    @ObservedState private(set) var binding: FormatBinding
    @ObservedState private(set) var isRunning = false
    @ObservedState private(set) var isOutputFresh: Bool
    @ObservedState private(set) var diagnosticMarker: IndexTextAreaDiagnosticMarker?

    private let execution: SupersedingExecutionSession

    var hasResult: Bool {
        Self.hasResult(binding)
    }

    var hasStaleResult: Bool {
        hasResult && !isOutputFresh
    }

    var diagnostic: FormatDiagnostic? {
        binding.diagnostic
    }

    var hasClearableContent: Bool {
        !binding.output.isEmpty || binding.error != nil || binding.warning != nil
    }

    init(binding: FormatBinding = FormatBinding()) {
        self.binding = binding
        self.isOutputFresh = true
        self.execution = SupersedingExecutionSession(cancelInFlight: true)
    }

    func schedule<Snapshot: Sendable>(
        snapshot: Snapshot,
        sourceText: String? = nil,
        delay: Duration = .milliseconds(200),
        cooperativeCancellation: Bool = false,
        operation: @escaping @Sendable (Snapshot) -> FormatBinding
    ) {
        let requestOperation: @Sendable (
            _ shouldCancel: @escaping @Sendable () -> Bool
        ) throws -> (FormatBinding, IndexTextAreaDiagnosticMarker?) = { shouldCancel in
            if shouldCancel() {
                throw CancellationError()
            }
            let binding = cooperativeCancellation
                ? StructuredTextExecution.withCancellation(shouldCancel) { operation(snapshot) }
                : operation(snapshot)
            if shouldCancel() { throw CancellationError() }
            let marker = sourceText.flatMap { source in
                binding.diagnostic.flatMap { IndexTextAreaDiagnosticMarker(diagnostic: $0, sourceText: source) }
            }
            return (binding, marker)
        }

        isRunning = true
        isOutputFresh = false
        diagnosticMarker = nil
        execution.schedule(debounce: delay, operation: requestOperation) { [weak self] _, result in
            guard let self else { return }
            self.binding = result.0
            self.diagnosticMarker = result.1
            self.isRunning = false
            self.isOutputFresh = true
        }
    }

    func sourceDidChange() {
        diagnosticMarker = nil
        isRunning = false
        isOutputFresh = !hasResult
        execution.invalidate()
    }

    func invalidate(resetTo binding: FormatBinding = FormatBinding()) {
        diagnosticMarker = nil
        self.binding = binding
        isRunning = false
        isOutputFresh = true
        execution.invalidate()
    }

    private static func hasResult(_ binding: FormatBinding) -> Bool {
        !binding.output.isEmpty || binding.error != nil || binding.warning != nil || binding.diagnostic != nil
    }
}
