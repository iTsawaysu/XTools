import Foundation

@MainActor
protocol PaletteUsageScoring {
    func frecencyScore(for toolID: ToolID, now: Date) -> Double

    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double]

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

struct NoPaletteUsage: PaletteUsageScoring {
    func frecencyScore(for toolID: ToolID, now: Date) -> Double { 0 }
    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double] { [:] }
    func recentToolIDs(limit: Int, now: Date) -> [ToolID] { [] }
}
