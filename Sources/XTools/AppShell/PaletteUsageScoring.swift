import Foundation

/// Read-side usage scoring supplied by the shared tool-launch history.
@MainActor
protocol PaletteUsageScoring {
    /// Each launch contributes 0.5^(age / 7 days).
    func frecencyScore(for toolID: ToolID, now: Date) -> Double

    /// Distinct tools ordered by the timestamp of their last appended launch.
    func recentToolIDs(limit: Int, now: Date) -> [ToolID]
}

/// Fresh installs and tests retain the registry's ordering without usage data.
struct NoPaletteUsage: PaletteUsageScoring {
    func frecencyScore(for toolID: ToolID, now: Date) -> Double { 0 }
    func recentToolIDs(limit: Int, now: Date) -> [ToolID] { [] }
}
