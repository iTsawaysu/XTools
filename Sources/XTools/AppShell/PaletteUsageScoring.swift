import Foundation

/// Read-side usage scoring supplied by the shared tool-launch history.
@MainActor
protocol PaletteUsageScoring {
    /// Each launch contributes 0.5^(age / 7 days).
    func frecencyScore(for toolID: ToolID, now: Date) -> Double

    /// Batch variant so callers ranking a query scan launch history once instead of per-tool.
    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double]

    /// Distinct tools ordered by the timestamp of their last appended launch.
    func recentToolIDs(limit: Int, now: Date) -> [ToolID]
}

extension PaletteUsageScoring {
    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double] {
        var scores: [ToolID: Double] = [:]
        scores.reserveCapacity(toolIDs.count)
        for id in toolIDs where scores[id] == nil {
            scores[id] = frecencyScore(for: id, now: now)
        }
        return scores
    }
}

/// Fresh installs and tests retain the registry's ordering without usage data.
struct NoPaletteUsage: PaletteUsageScoring {
    func frecencyScore(for toolID: ToolID, now: Date) -> Double { 0 }
    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double] { [:] }
    func recentToolIDs(limit: Int, now: Date) -> [ToolID] { [] }
}
