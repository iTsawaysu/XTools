import XToolsCore
import Foundation

typealias TextStatisticsAnalysisOperation = @Sendable (
    _ input: String,
    _ shouldCancel: @escaping @Sendable () -> Bool
) throws -> TextStatistics.Stats

@MainActor
final class TextStatisticsWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "text-statistics"

    static let key = ToolWorkspaceKey<TextStatisticsWorkspaceModel>(toolID: toolID) { _ in
        TextStatisticsWorkspaceModel()
    }

    @ObservedState var text = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(text, oldValue) else { return }
            scheduleAnalysis()
        }
    }

    @ObservedState private(set) var stats = TextStatistics.Stats.zero
    @ObservedState private(set) var isAnalyzing = false

    private let execution = SupersedingExecutionSession(cancelInFlight: true)
    private let analysisOperation: TextStatisticsAnalysisOperation
    private var debounce: InputDebounce

    convenience init() {
        self.init(
            analysisOperation: TextStatisticsWorkspaceModel.defaultAnalysis,
            debounce: .milliseconds(120)
        )
    }

    init(
        analysisOperation: @escaping TextStatisticsAnalysisOperation,
        debounce: Duration
    ) {
        self.analysisOperation = analysisOperation
        self.debounce = InputDebounce(debounce)
    }

    private func scheduleAnalysis() {
        let input = text
        guard !input.isEmpty else {
            execution.invalidate()
            stats = .zero
            isAnalyzing = false
            return
        }

        isAnalyzing = true
        let analysisOperation = analysisOperation
        execution.schedule(debounce: debounce.delay(), operation: { shouldCancel in
            try analysisOperation(input, shouldCancel)
        }) { [weak self] _, completedStats in
            guard let self, !self.text.isEmpty else { return }
            self.stats = completedStats
            self.isAnalyzing = false
        }
    }

    nonisolated private static func defaultAnalysis(
        _ input: String,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> TextStatistics.Stats {
        try TextStatistics.analyze(input, shouldCancel: shouldCancel)
    }
}
