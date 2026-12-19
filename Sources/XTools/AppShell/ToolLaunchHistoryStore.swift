import AppKit
import Combine
import Foundation
import os

struct DashboardRecentTool: Equatable, Identifiable {
    let toolID: ToolID
    let lastOpenedAt: Date
    var id: ToolID { toolID }
}

private struct ToolLaunchHistoryEvent: Codable, Equatable, Sendable {
    let id: UUID
    let toolID: ToolID
    let timestamp: Date
    var retainedForDashboard: Bool
}

private struct LegacyDashboardLaunch: Codable, Equatable, Sendable {
    let id: UUID
    let toolID: ToolID
    let timestamp: Date
}

private struct LegacyDashboardHistory: Decodable {
    let version: Int
    let activity: [LegacyDashboardLaunch]
}

private struct LegacyPaletteLaunch: Codable, Equatable, Sendable {
    let toolID: String
    let epochSeconds: TimeInterval
}

private struct ToolLaunchLegacySeeds: Codable, Equatable, Sendable {
    var dashboard: [LegacyDashboardLaunch]
    var palette: [LegacyPaletteLaunch]

    var isEmpty: Bool { dashboard.isEmpty && palette.isEmpty }
}

private struct ToolLaunchHistorySnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let paletteEventLimit = 96

    var version: Int = currentVersion
    var events: [ToolLaunchHistoryEvent] = []
    var legacySeeds: ToolLaunchLegacySeeds?

    var hasFiniteDates: Bool {
        events.allSatisfy { $0.timestamp.timeIntervalSince1970.isFinite }
            && (legacySeeds?.dashboard.allSatisfy { $0.timestamp.timeIntervalSince1970.isFinite } ?? true)
            && (legacySeeds?.palette.allSatisfy { $0.epochSeconds.isFinite } ?? true)
    }

    mutating func trim(dashboardCutoff: Date) {
        for index in events.indices where events[index].timestamp < dashboardCutoff {
            events[index].retainedForDashboard = false
        }
        let paletteStart = max(0, events.count - Self.paletteEventLimit)
        events = events.enumerated().compactMap { index, event in
            event.retainedForDashboard || index >= paletteStart ? event : nil
        }
        guard var seeds = legacySeeds else { return }
        seeds.dashboard.removeAll { $0.timestamp < dashboardCutoff }
        seeds.palette = Array(seeds.palette.suffix(max(0, Self.paletteEventLimit - events.count)))
        legacySeeds = seeds.isEmpty ? nil : seeds
    }
}

private enum ToolLaunchHistoryLog {
    static let logger = Logger(subsystem: "com.sun.xtools", category: "ToolLaunchHistory")

    static func sessionOnly() {
        logger.error("History storage cannot be read safely; launches are kept for this session only.")
    }

    static func invalidTime() {
        logger.error("History ignored a non-finite or unsupported clock or event time.")
    }

    static func writeFailed() {
        logger.error("History persistence failed; the latest snapshot remains pending.")
    }
}

@MainActor
final class ToolLaunchHistoryStore: ObservableObject, PaletteUsageScoring {
    static let persistenceKey = "tools.launchHistory.v1"

    private static let legacyDashboardKey = "tools.dashboard.preferences.v1"
    private static let legacyPaletteKey = "tools.palette.recents.v1"

    @Published private var snapshot: ToolLaunchHistorySnapshot
    private let persistence: ToolLaunchHistoryPersistence?
    private let calendar: Calendar
    private let now: () -> Date
    private var terminationObserver: AnyCancellable?

    init(
        defaults: UserDefaults? = .standard,
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.calendar = calendar
        self.now = now
        let loaded = Self.load(defaults: defaults)
        var initial = loaded.snapshot
        let reference = now()
        let cutoff = Self.dashboardCutoff(reference: reference, calendar: calendar)
        if let cutoff {
            initial.trim(dashboardCutoff: cutoff)
        } else {
            ToolLaunchHistoryLog.invalidTime()
        }
        snapshot = initial
        let persistence = loaded.canPersist ? defaults.map {
            ToolLaunchHistoryPersistence(defaults: $0, key: Self.persistenceKey)
        } : nil
        self.persistence = persistence
        if cutoff != nil && (loaded.needsMigration || initial != loaded.snapshot) {
            persistence?.enqueue(initial)
        }
        terminationObserver = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { _ in persistence?.flush() }
    }

    deinit {
        persistence?.flush()
    }

    var recentTools: [DashboardRecentTool] {
        var latest: [ToolID: Date] = [:]
        for event in snapshot.legacySeeds?.dashboard ?? [] {
            latest[event.toolID] = max(latest[event.toolID] ?? event.timestamp, event.timestamp)
        }
        for event in snapshot.events where event.retainedForDashboard {
            latest[event.toolID] = max(latest[event.toolID] ?? event.timestamp, event.timestamp)
        }
        return latest.map { DashboardRecentTool(toolID: $0.key, lastOpenedAt: $0.value) }
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
    }

    func recentTools(knownToolIDs: Set<ToolID>) -> [DashboardRecentTool] {
        recentTools.filter { knownToolIDs.contains($0.toolID) }
    }

    func recordLaunch(toolID: ToolID, at date: Date? = nil) {
        let reference = now()
        let timestamp = date ?? reference
        guard timestamp.timeIntervalSince1970.isFinite,
              let cutoff = Self.dashboardCutoff(reference: reference, calendar: calendar) else {
            ToolLaunchHistoryLog.invalidTime()
            return
        }
        var updated = snapshot
        updated.events.append(ToolLaunchHistoryEvent(
            id: UUID(), toolID: toolID, timestamp: timestamp, retainedForDashboard: true
        ))
        updated.trim(dashboardCutoff: cutoff)
        snapshot = updated
        persistence?.enqueue(updated)
    }

    func frecencyScore(for toolID: ToolID, now: Date) -> Double {
        let nowSeconds = now.timeIntervalSince1970
        guard nowSeconds.isFinite else { return 0 }
        let halfLifeSeconds: Double = 7 * 24 * 3600
        return paletteWindow.reduce(0) { score, event in
            guard event.toolID == toolID.rawValue else { return score }
            let age = max(0, nowSeconds - event.epochSeconds)
            return score + pow(0.5, age / halfLifeSeconds)
        }
    }

    func frecencyScores(for toolIDs: [ToolID], now: Date) -> [ToolID: Double] {
        let nowSeconds = now.timeIntervalSince1970
        guard nowSeconds.isFinite, !toolIDs.isEmpty else { return [:] }
        let halfLifeSeconds: Double = 7 * 24 * 3600
        var scores: [ToolID: Double] = [:]
        scores.reserveCapacity(toolIDs.count)
        for event in paletteWindow {
            let age = max(0, nowSeconds - event.epochSeconds)
            scores[ToolID(rawValue: event.toolID), default: 0] += pow(0.5, age / halfLifeSeconds)
        }
        return scores
    }

    func recentToolIDs(limit: Int, now: Date) -> [ToolID] {
        guard limit > 0, now.timeIntervalSince1970.isFinite else { return [] }
        var latest: [String: LegacyPaletteLaunch] = [:]
        for event in paletteWindow {
            latest[event.toolID] = event
        }
        return latest.sorted { $0.value.epochSeconds > $1.value.epochSeconds }
            .prefix(limit).map { ToolID(rawValue: $0.key) }
    }

    func flush() {
        persistence?.flush()
    }

    /// Appended order controls the ring, including out-of-order timestamps.
    private var paletteWindow: [LegacyPaletteLaunch] {
        let limit = ToolLaunchHistorySnapshot.paletteEventLimit
        let shared = snapshot.events.suffix(limit).map {
            LegacyPaletteLaunch(toolID: $0.toolID.rawValue, epochSeconds: $0.timestamp.timeIntervalSince1970)
        }
        let seeds = snapshot.legacySeeds?.palette.suffix(limit - shared.count) ?? []
        return Array(seeds) + shared
    }

    private static func dashboardCutoff(reference: Date, calendar: Calendar) -> Date? {
        guard reference.timeIntervalSince1970.isFinite,
              let cutoff = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: reference)),
              cutoff.timeIntervalSince1970.isFinite else { return nil }
        return cutoff
    }

    private static func load(defaults: UserDefaults?) -> (
        snapshot: ToolLaunchHistorySnapshot, canPersist: Bool, needsMigration: Bool
    ) {
        guard let defaults else { return (ToolLaunchHistorySnapshot(), false, false) }
        if let raw = defaults.object(forKey: persistenceKey) {
            guard let data = raw as? Data,
                  let decoded = try? JSONDecoder().decode(ToolLaunchHistorySnapshot.self, from: data),
                  decoded.version == ToolLaunchHistorySnapshot.currentVersion, decoded.hasFiniteDates else {
                ToolLaunchHistoryLog.sessionOnly()
                return (ToolLaunchHistorySnapshot(), false, false)
            }
            return (decoded, true, false)
        }

        var seeds = ToolLaunchLegacySeeds(dashboard: [], palette: [])
        var canPersist = true
        let dashboardRaw = defaults.object(forKey: legacyDashboardKey)
        if let raw = dashboardRaw {
            if let data = raw as? Data,
               let decoded = try? JSONDecoder().decode(LegacyDashboardHistory.self, from: data),
               decoded.version == 1,
               decoded.activity.allSatisfy({ $0.timestamp.timeIntervalSince1970.isFinite }) {
                seeds.dashboard = decoded.activity
            } else {
                canPersist = false
            }
        }
        let paletteRaw = defaults.object(forKey: legacyPaletteKey)
        if let raw = paletteRaw {
            if let stored = raw as? String,
               let decoded = try? JSONDecoder().decode([LegacyPaletteLaunch].self, from: Data(stored.utf8)),
               decoded.allSatisfy({ $0.epochSeconds.isFinite }) {
                seeds.palette = decoded
            } else {
                canPersist = false
            }
        }
        if !canPersist { ToolLaunchHistoryLog.sessionOnly() }
        let snapshot = ToolLaunchHistorySnapshot(
            legacySeeds: seeds.isEmpty ? nil : seeds
        )
        return (snapshot, canPersist, dashboardRaw != nil || paletteRaw != nil)
    }
}

/// Encoding, writes and readback stay on one queue; only current + latest exist.
private final class ToolLaunchHistoryPersistence: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let queue = DispatchQueue(label: "XTools.ToolLaunchHistoryPersistence", qos: .utility)
    private let lock = NSLock()
    private var latest: ToolLaunchHistorySnapshot?
    private var isDraining = false

    init(defaults: UserDefaults, key: String) {
        self.defaults = defaults
        self.key = key
    }

    func enqueue(_ snapshot: ToolLaunchHistorySnapshot) {
        let shouldStart = lock.withLock {
            latest = snapshot
            guard !isDraining else { return false }
            isDraining = true
            return true
        }
        if shouldStart { queue.async { self.drain() } }
    }

    func flush() {
        // queue.sync may run its block on the caller. Always dispatch real work.
        let completion = DispatchGroup()
        completion.enter()
        queue.async {
            self.drain()
            completion.leave()
        }
        completion.wait()
    }

    private func drain() {
        while let snapshot = lock.withLock({ () -> ToolLaunchHistorySnapshot? in
            guard let snapshot = latest else {
                isDraining = false
                return nil
            }
            latest = nil
            return snapshot
        }) {
            do {
                let data = try JSONEncoder().encode(snapshot)
                defaults.set(data, forKey: key)
                guard defaults.object(forKey: key) as? Data == data else {
                    throw WriteFailure.readbackMismatch
                }
            } catch {
                lock.withLock {
                    if latest == nil { latest = snapshot }
                    isDraining = false
                }
                ToolLaunchHistoryLog.writeFailed()
                return
            }
        }
    }

    private enum WriteFailure: Error { case readbackMismatch }
}
