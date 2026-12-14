import Combine
import Foundation
import Testing
@testable import XTools

@Suite(.serialized)
@MainActor
struct ToolLaunchHistoryMigrationTests {
    private static let key = "tools.launchHistory.v1"
    private static let dashboardKey = "tools.dashboard.preferences.v1"
    private static let paletteKey = "tools.palette.recents.v1"
    private static let base: TimeInterval = 1_700_000_000
    private static let legacyID = "00000000-0000-0000-0000-000000000001"

    @Test func emptyDomainRecordsOneIdentityAndOneClockSampleForBothProjections() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("keep", forKey: "history.sentinel")
        var clockSamples = 0
        let store = ToolLaunchHistoryStore(defaults: defaults, now: {
            clockSamples += 1
            return Date(timeIntervalSince1970: Self.base)
        })
        #expect(clockSamples == 1)
        #expect(store.recentTools.isEmpty)
        #expect(store.recentToolIDs(limit: 10, now: Date(timeIntervalSince1970: Self.base)).isEmpty)
        store.flush()
        #expect(defaults.object(forKey: Self.key) == nil)
        store.recordLaunch(toolID: "one")
        #expect(clockSamples == 2)
        #expect(store.recentTools.map(\.toolID.rawValue) == ["one"])
        #expect(store.recentTools.first?.lastOpenedAt == Date(timeIntervalSince1970: Self.base))
        #expect(store.recentTools(knownToolIDs: ["other"]).isEmpty)
        #expect(store.recentToolIDs(limit: 10, now: Date(timeIntervalSince1970: Self.base)).map(\.rawValue) == ["one"])
        #expect(store.frecencyScore(for: "one", now: Date(timeIntervalSince1970: Self.base)) == 1)
        store.flush()
        let data = try #require(defaults.object(forKey: Self.key) as? Data)
        let events = try Self.events(defaults)
        #expect(events.count == 1)
        let eventID = try #require(events.first?["id"] as? String)
        #expect(UUID(uuidString: eventID) != nil)
        #expect(events.first?["timestamp"] as? Double == 721_692_800)
        #expect(events.first?["retainedForDashboard"] as? Bool == true)
        #expect(events.first?["toolID"] as? String == "one")
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
            Self.key: data, "history.sentinel": "keep"
        ]))
        let freshDefaults = try #require(UserDefaults(suiteName: suite))
        let restored = ToolLaunchHistoryStore(defaults: freshDefaults, now: { Date(timeIntervalSince1970: Self.base) })
        #expect(restored.recentTools == store.recentTools)
        #expect(restored.frecencyScore(for: "one", now: Date(timeIntervalSince1970: Self.base)) == 1)
        restored.flush()
        #expect(try Self.events(freshDefaults).first?["id"] as? String == events.first?["id"] as? String)
    }

    @Test(arguments: [0.0, 0.001])
    func legacySourcesNeverGuessACommonIdentityOrDoubleCount(_ timeDifference: Double) throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = try Self.dashboard([("same", Self.base)])
        let palette = try Self.palette([("same", Self.base + timeDifference)])
        defaults.setPersistentDomain([
            Self.dashboardKey: dashboard, Self.paletteKey: palette, "history.sentinel": "keep"
        ], forName: suite)
        let now = Date(timeIntervalSince1970: Self.base + 1)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.first?.lastOpenedAt == Date(timeIntervalSince1970: Self.base))
        let oldScore = pow(0.5, (1 - timeDifference) / (7 * 86_400))
        #expect(abs(store.frecencyScore(for: "same", now: now) - oldScore) < 0.000_000_001)
        store.flush()
        #expect(try Self.events(defaults).isEmpty)
        var wire = try Self.wire(defaults)
        let seeds = try #require(wire["legacySeeds"] as? [String: Any])
        let dashboardSeeds = try #require(seeds["dashboard"] as? [[String: Any]])
        #expect(dashboardSeeds.first?["id"] as? String == Self.legacyID)
        #expect((seeds["palette"] as? [[String: Any]])?.count == 1)

        store.recordLaunch(toolID: "same", at: now)
        store.recordLaunch(toolID: "same", at: now)
        #expect(store.recentTools.first?.lastOpenedAt == now)
        #expect(abs(store.frecencyScore(for: "same", now: now) - (oldScore + 2)) < 0.000_000_001)
        store.flush()
        let events = try Self.events(defaults)
        #expect(events.count == 2)
        #expect(Set(events.compactMap { $0["id"] as? String }).count == 2)
        #expect(events.allSatisfy { $0["timestamp"] as? Double == 721_692_801 })
        #expect(defaults.object(forKey: Self.dashboardKey) as? Data == dashboard)
        #expect(defaults.object(forKey: Self.paletteKey) as? String == palette)
        let data = try #require(defaults.object(forKey: Self.key) as? Data)
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
            Self.dashboardKey: dashboard, Self.paletteKey: palette, Self.key: data, "history.sentinel": "keep"
        ]))
        let restoredDefaults: UserDefaults = try #require(UserDefaults(suiteName: suite))
        let restored = ToolLaunchHistoryStore(defaults: restoredDefaults, now: { now })
        #expect(abs(restored.frecencyScore(for: "same", now: now) - (oldScore + 2)) < 0.000_000_001)
        restored.flush()
        wire = try Self.wire(defaults)
        #expect((wire["events"] as? [[String: Any]])?.count == 2)
    }

    @Test(arguments: [true, false])
    func aSingleLegacySourceFeedsOnlyItsOriginalProjection(_ isDashboard: Bool) throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        if isDashboard {
            defaults.set(try Self.dashboard([("old", Self.base)]), forKey: Self.dashboardKey)
        } else {
            defaults.set(try Self.palette([("old", Self.base)]), forKey: Self.paletteKey)
        }
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.map(\.toolID.rawValue) == (isDashboard ? ["old"] : []))
        #expect(store.recentToolIDs(limit: 10, now: now).map(\.rawValue) == (isDashboard ? [] : ["old"]))
        #expect(store.frecencyScore(for: "old", now: now) == (isDashboard ? 0 : 1))
        store.recordLaunch(toolID: "new")
        #expect(store.recentTools.contains { $0.toolID.rawValue == "new" })
        #expect(store.frecencyScore(for: "new", now: now) == 1)
        store.flush()
        #expect(try Self.events(defaults).count == 1)
    }

    @Test func paletteUsesAppendOrderBeforeTakingTheLastValueForEachTool() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try Self.palette([
            ("a", Self.base + 300), ("b", Self.base + 100), ("a", Self.base)
        ]), forKey: Self.paletteKey)
        defaults.set(try Self.dashboard([
            ("a", Self.base + 300), ("b", Self.base + 100), ("a", Self.base)
        ]), forKey: Self.dashboardKey)
        let now = Date(timeIntervalSince1970: Self.base + 100)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.map(\.toolID.rawValue) == ["a", "b"])
        #expect(store.recentToolIDs(limit: 10, now: now).map(\.rawValue) == ["b", "a"])
        store.recordLaunch(toolID: "a", at: Date(timeIntervalSince1970: Self.base - 100))
        #expect(store.recentToolIDs(limit: 10, now: now).map(\.rawValue) == ["b", "a"])
        #expect(store.recentTools.first?.lastOpenedAt == Date(timeIntervalSince1970: Self.base + 300))
        #expect(store.frecencyScore(for: "a", now: now) > 2.99)
        store.flush()
        let restored = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(restored.recentToolIDs(limit: 10, now: now).map(\.rawValue) == ["b", "a"])
    }

    @Test func legacySeedsDisappearAtTheirOwnNinetyDayAndNinetySixLaunchBoundaries() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var reference = Date(timeIntervalSince1970: Self.base)
        let cutoff = try #require(calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: reference)))
        defaults.set(try Self.dashboard([("dashboard-only", cutoff.timeIntervalSince1970)]), forKey: Self.dashboardKey)
        defaults.set(try Self.palette([("palette-only", Self.base - 200 * 86_400)]), forKey: Self.paletteKey)
        let store = ToolLaunchHistoryStore(defaults: defaults, calendar: calendar, now: { reference })
        for index in 0..<95 { store.recordLaunch(toolID: ToolID(rawValue: "new-\(index)")) }
        #expect(store.frecencyScore(for: "palette-only", now: reference) > 0)
        #expect(store.recentToolIDs(limit: 200, now: reference).count == 96)
        store.recordLaunch(toolID: "new-95")
        #expect(store.frecencyScore(for: "palette-only", now: reference) == 0)
        #expect(store.recentTools.contains { $0.toolID.rawValue == "dashboard-only" })
        reference = try #require(calendar.date(byAdding: .day, value: 1, to: reference))
        store.recordLaunch(toolID: "next-day")
        #expect(!store.recentTools.contains { $0.toolID.rawValue == "dashboard-only" })
        store.flush()
        #expect(try Self.events(defaults).count == 97)
        #expect(try Self.wire(defaults)["legacySeeds"] == nil)
    }

    @Test func recordsOlderThanNinetyDaysStillSupplyTheLastNinetySixPaletteEvents() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        for index in 0..<106 {
            store.recordLaunch(toolID: ToolID(rawValue: "old-\(index)"), at: Date(
                timeIntervalSince1970: Self.base - Double(200 - index) * 86_400
            ))
        }
        #expect(store.recentTools.isEmpty)
        #expect(store.recentToolIDs(limit: 200, now: now).count == 96)
        #expect(store.recentToolIDs(limit: 1, now: now).first?.rawValue == "old-105")
        #expect(store.frecencyScore(for: "old-105", now: now) > 0)
        store.flush()
        let events = try Self.events(defaults)
        #expect(events.count == 96)
        #expect(events.first?["toolID"] as? String == "old-10")
        #expect(events.allSatisfy { $0["retainedForDashboard"] as? Bool == false })
    }

    @Test func dashboardMaintenanceHappensOnLoadAndAcceptedLaunchAndDoesNotReviveAfterClockRollback() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var reference = Date(timeIntervalSince1970: Self.base)
        do {
            let store = ToolLaunchHistoryStore(defaults: defaults, now: { reference })
            store.recordLaunch(toolID: "old")
            reference = reference.addingTimeInterval(91 * 86_400)
            #expect(store.recentTools.first?.toolID.rawValue == "old")
            #expect(store.frecencyScore(for: "old", now: reference) > 0)
            store.flush()
        }
        let restored = ToolLaunchHistoryStore(defaults: defaults, now: { reference })
        #expect(restored.recentTools.isEmpty)
        #expect(restored.recentToolIDs(limit: 1, now: reference).first?.rawValue == "old")
        reference = Date(timeIntervalSince1970: Self.base)
        restored.recordLaunch(toolID: "after-rollback")
        #expect(restored.recentTools.map(\.toolID.rawValue) == ["after-rollback"])
        restored.flush()
        let events = try Self.events(defaults)
        #expect(events.first?["retainedForDashboard"] as? Bool == false)
        let secondRestore = ToolLaunchHistoryStore(defaults: defaults, now: { reference })
        #expect(secondRestore.recentTools.map(\.toolID.rawValue) == ["after-rollback"])
    }

    @Test func dashboardUsesNaturalDaysAcrossDaylightSavingTime() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let formatter = ISO8601DateFormatter()
        let now = try #require(formatter.date(from: "2026-03-09T19:00:00Z"))
        let boundary = try #require(formatter.date(from: "2025-12-10T08:00:00Z"))
        let store = ToolLaunchHistoryStore(defaults: defaults, calendar: calendar, now: { now })
        store.recordLaunch(toolID: "outside", at: boundary.addingTimeInterval(-1))
        store.recordLaunch(toolID: "boundary", at: boundary)
        #expect(store.recentTools.map(\.toolID.rawValue) == ["boundary"])
        #expect(store.recentToolIDs(limit: 10, now: now).count == 2)
        store.flush()
        #expect(try Self.events(defaults).count == 2)
    }

    @Test(arguments: [0, 1, 2, 3, 4, 5])
    func unreadableLegacyValuesBlockPartialMigrationAndPreserveTheWholeDomain(_ invalidCase: Int) throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var raw: [String: Any] = [
            Self.dashboardKey: try Self.dashboard([("dashboard", Self.base)]),
            Self.paletteKey: try Self.palette([("palette", Self.base)]),
            "history.sentinel": "keep"
        ]
        switch invalidCase {
        case 0: raw[Self.dashboardKey] = "wrong-type"
        case 1: raw[Self.dashboardKey] = try Self.dashboard([("future", Self.base)], version: 2)
        case 2: raw[Self.dashboardKey] = Data("broken".utf8)
        case 3: raw[Self.paletteKey] = Data("[]".utf8)
        case 4: raw[Self.paletteKey] = "broken"
        default: raw[Self.paletteKey] = #"{"version":2,"events":[]}"#
        }
        defaults.setPersistentDomain(raw, forName: suite)
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.map(\.toolID.rawValue) == (invalidCase < 3 ? [] : ["dashboard"]))
        #expect(store.recentToolIDs(limit: 10, now: now).map(\.rawValue) == (invalidCase < 3 ? ["palette"] : []))
        store.recordLaunch(toolID: "live")
        #expect(store.recentTools.contains { $0.toolID.rawValue == "live" })
        #expect(store.frecencyScore(for: "live", now: now) == 1)
        store.flush()
        #expect(defaults.object(forKey: Self.key) == nil)
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: raw))
        let freshDefaults: UserDefaults = try #require(UserDefaults(suiteName: suite))
        let fresh = ToolLaunchHistoryStore(defaults: freshDefaults, now: { now })
        #expect(fresh.frecencyScore(for: "live", now: now) == 0)
        fresh.flush()
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: raw))
    }

    @Test(arguments: [0, 1, 2])
    func unreadableNewValuesAreNeverOverwrittenOrReimportedFromLegacy(_ invalidCase: Int) throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let invalid: Any
        switch invalidCase {
        case 0: invalid = "wrong-type"
        case 1: invalid = Data("broken".utf8)
        default: invalid = Data(#"{"version":2,"events":[]}"#.utf8)
        }
        let raw: [String: Any] = [
            Self.key: invalid,
            Self.dashboardKey: try Self.dashboard([("dashboard", Self.base)]),
            Self.paletteKey: try Self.palette([("palette", Self.base)]),
            "history.sentinel": "keep"
        ]
        defaults.setPersistentDomain(raw, forName: suite)
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.isEmpty)
        #expect(store.recentToolIDs(limit: 10, now: now).isEmpty)
        store.recordLaunch(toolID: "live")
        #expect(store.recentTools.map(\.toolID.rawValue) == ["live"])
        #expect(store.frecencyScore(for: "live", now: now) == 1)
        store.flush()
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: raw))
    }

    @Test func repairingLegacyStorageAllowsTheNextOwnerToMigrateExactlyOnce() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = try Self.dashboard([("dashboard", Self.base)])
        defaults.set(dashboard, forKey: Self.dashboardKey)
        defaults.set("broken", forKey: Self.paletteKey)
        let now = Date(timeIntervalSince1970: Self.base)
        do {
            let blocked = ToolLaunchHistoryStore(defaults: defaults, now: { now })
            blocked.recordLaunch(toolID: "session-only")
            blocked.flush()
            #expect(defaults.object(forKey: Self.key) == nil)
        }
        let palette = try Self.palette([("palette", Self.base)])
        defaults.set(palette, forKey: Self.paletteKey)
        do {
            let recovered = ToolLaunchHistoryStore(defaults: defaults, now: { now })
            #expect(recovered.recentTools.map(\.toolID.rawValue) == ["dashboard"])
            #expect(recovered.recentToolIDs(limit: 10, now: now).map(\.rawValue) == ["palette"])
            #expect(recovered.frecencyScore(for: "session-only", now: now) == 0)
            recovered.recordLaunch(toolID: "shared")
            recovered.flush()
        }
        let reopened = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(reopened.frecencyScore(for: "palette", now: now) == 1)
        #expect(reopened.frecencyScore(for: "shared", now: now) == 1)
        reopened.flush()
        #expect(try Self.events(defaults).count == 1)
        #expect(defaults.object(forKey: Self.dashboardKey) as? Data == dashboard)
        #expect(defaults.object(forKey: Self.paletteKey) as? String == palette)
    }

    @Test func aValidEmptyNewMarkerIgnoresEvenUnreadableLegacyValues() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let empty = Data(#"{"version":1,"events":[]}"#.utf8)
        defaults.setPersistentDomain([
            Self.key: empty, Self.dashboardKey: "unreadable", Self.paletteKey: 42
        ], forName: suite)
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(store.recentTools.isEmpty)
        store.flush()
        #expect(defaults.object(forKey: Self.key) as? Data == empty)
        store.recordLaunch(toolID: "live")
        store.flush()
        #expect(try Self.events(defaults).count == 1)
        #expect(defaults.object(forKey: Self.dashboardKey) as? String == "unreadable")
        #expect(defaults.object(forKey: Self.paletteKey) as? Int == 42)
        let restored = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(restored.frecencyScore(for: "live", now: now) == 1)
    }

    @Test func failedWriteKeepsTheSnapshotForFlushAndLaterEnqueueRetries() throws {
        let suite = "ToolLaunchHistoryWriteRetry.\(UUID().uuidString)"
        let defaults = try #require(LaunchHistoryWriteProbeDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.rejectsWrites = true
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        store.recordLaunch(toolID: "first")
        store.flush()
        #expect(defaults.object(forKey: Self.key) == nil)
        #expect(defaults.attemptCount > 0 && defaults.attemptCount <= 2)
        defaults.rejectsWrites = false
        store.flush()
        let initial = try Self.events(defaults)
        #expect(initial.count == 1)
        let firstID = try #require(initial.first?["id"] as? String)
        defaults.rejectsWrites = true
        store.recordLaunch(toolID: "second")
        store.flush()
        #expect(try Self.events(defaults).count == 1)
        defaults.rejectsWrites = false
        store.recordLaunch(toolID: "third")
        store.flush()
        let events = try Self.events(defaults)
        #expect(events.count == 3)
        #expect(events.first?["id"] as? String == firstID)
        #expect(events.compactMap { $0["toolID"] as? String } == ["first", "second", "third"])
        #expect(defaults.writeThreads.allSatisfy { !$0 })
        let restored = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(restored.frecencyScore(for: "first", now: now) == 1)
        #expect(restored.frecencyScore(for: "second", now: now) == 1)
        #expect(restored.frecencyScore(for: "third", now: now) == 1)
    }

    @Test func failedInFlightWriteKeepsTheLatestSnapshotAcrossAControlledBarrier() throws {
        let suite = "ToolLaunchHistoryBarrier.\(UUID().uuidString)"
        let defaults = try #require(LaunchHistoryBarrierDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        // Release before flushing even if any requirement below throws.
        defer {
            defaults.releaseFirstWrite()
            store.flush()
        }
        store.recordLaunch(toolID: "first", at: now)
        try #require(defaults.waitForFirstWrite() == .success,
                     "The first write never reached the controlled barrier.")
        let firstData = try #require(defaults.firstAttemptData)
        let firstWire = try #require(JSONSerialization.jsonObject(with: firstData) as? [String: Any])
        let firstEvents = try #require(firstWire["events"] as? [[String: Any]])
        try #require(firstEvents.count == 1)
        let firstID = try #require(firstEvents.first?["id"] as? String)

        store.recordLaunch(toolID: "second", at: now.addingTimeInterval(1))
        store.recordLaunch(toolID: "third", at: now.addingTimeInterval(2))
        #expect(defaults.attemptCount == 1)
        #expect(store.recentTools.map(\.toolID.rawValue) == ["third", "second", "first"])
        #expect(store.recentToolIDs(limit: 10, now: now).map(\.rawValue) == ["third", "second", "first"])
        defaults.releaseFirstWrite()
        store.flush()

        try #require(defaults.firstWriteTimedOut == false,
                     "The blocked setter timed out; the intended write/append interleaving was not exercised.")
        #expect(defaults.attemptCount == 2)
        let committed = try Self.events(defaults)
        #expect(committed.count == 3)
        #expect(committed.compactMap { $0["toolID"] as? String } == ["first", "second", "third"])
        #expect(committed.compactMap { $0["timestamp"] as? Double } == [721_692_800, 721_692_801, 721_692_802])
        #expect(committed.first?["id"] as? String == firstID)
        #expect(Set(committed.compactMap { $0["id"] as? String }).count == 3)
        let thirdID = try #require(committed.last?["id"] as? String)
        #expect(UUID(uuidString: thirdID) != nil)

        let restored = ToolLaunchHistoryStore(defaults: defaults, now: { now })
        #expect(restored.recentTools == store.recentTools)
        #expect(restored.recentToolIDs(limit: 10, now: now) == store.recentToolIDs(limit: 10, now: now))
        let toolIDs: [ToolID] = ["first", "second", "third"]
        for toolID in toolIDs {
            #expect(restored.frecencyScore(for: toolID, now: now) == store.frecencyScore(for: toolID, now: now))
        }
        // A subsequent persisted update proves restored identities are reused.
        restored.recordLaunch(toolID: "after-reload", at: now.addingTimeInterval(3))
        restored.flush()
        let afterReload = try Self.events(defaults)
        try #require(afterReload.count == 4)
        #expect(afterReload.first?["id"] as? String == firstID)
        #expect(afterReload[2]["id"] as? String == thirdID)
        #expect(defaults.attemptCount == 3)
        #expect(defaults.writeThreads.count == 3)
        #expect(defaults.writeThreads.allSatisfy { !$0 })
    }

    @Test func nonfiniteClocksAndEventsDoNotPublishOrPersistAndQueriesStayFinite() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("keep", forKey: "history.sentinel")
        var reference = Date(timeIntervalSince1970: Self.base)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { reference })
        var publications = 0
        let observer = store.objectWillChange.sink { publications += 1 }
        for time in [Double.nan, Double.infinity, -Double.infinity] {
            store.recordLaunch(toolID: "invalid-event", at: Date(timeIntervalSince1970: time))
            reference = Date(timeIntervalSince1970: time)
            store.recordLaunch(toolID: "invalid-clock")
            reference = Date(timeIntervalSince1970: Self.base)
        }
        store.flush()
        #expect(publications == 0)
        #expect(((defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(to: [
            "history.sentinel": "keep"
        ]))
        store.recordLaunch(toolID: "future", at: reference.addingTimeInterval(86_400))
        #expect(store.frecencyScore(for: "future", now: reference) == 1)
        for time in [Double.nan, Double.infinity, -Double.infinity] {
            #expect(store.frecencyScore(for: "future", now: Date(timeIntervalSince1970: time)) == 0)
            #expect(store.recentToolIDs(limit: 10, now: Date(timeIntervalSince1970: time)).isEmpty)
        }
        #expect(publications == 1)
        withExtendedLifetime(observer) {}
    }

    @Test func anInvalidInitialClockDoesNotCommitMigrationAndAValidLaterLaunchCanCommit() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = try Self.dashboard([("old", Self.base)])
        defaults.set(old, forKey: Self.dashboardKey)
        var reference = Date(timeIntervalSince1970: .nan)
        let store = ToolLaunchHistoryStore(defaults: defaults, now: { reference })
        store.flush()
        #expect(defaults.object(forKey: Self.key) == nil)
        #expect(defaults.object(forKey: Self.dashboardKey) as? Data == old)
        reference = Date(timeIntervalSince1970: Self.base)
        store.recordLaunch(toolID: "new")
        store.flush()
        #expect(try Self.events(defaults).count == 1)
        #expect(Set(store.recentTools.map(\.toolID.rawValue)) == ["old", "new"])
        #expect(defaults.object(forKey: Self.dashboardKey) as? Data == old)
    }

    private static func defaults() throws -> (UserDefaults, String) {
        let suite = "ToolLaunchHistoryMigrationTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    /// Legacy Dashboard dates use Foundation's 2001 reference epoch; ToolID encodes as a String.
    private static func dashboard(_ entries: [(String, TimeInterval)], version: Int = 1) throws -> Data {
        let activity = entries.enumerated().map { index, entry -> [String: Any] in
            [
                "id": index == 0 ? legacyID : String(format: "00000000-0000-0000-0000-%012d", index + 1),
                "toolID": entry.0,
                "timestamp": entry.1 - 978_307_200
            ]
        }
        return try JSONSerialization.data(withJSONObject: [
            "version": version, "activity": activity, "cards": ["legacy-layout-is-ignored"]
        ], options: [.sortedKeys])
    }

    /// Legacy Palette dates are Unix seconds in a JSON String.
    private static func palette(_ entries: [(String, TimeInterval)]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: entries.map {
            ["toolID": $0.0, "epochSeconds": $0.1] as [String: Any]
        }, options: [.sortedKeys])
        return try #require(String(data: data, encoding: .utf8))
    }

    private static func wire(_ defaults: UserDefaults) throws -> [String: Any] {
        let data = try #require(defaults.object(forKey: key) as? Data)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func events(_ defaults: UserDefaults) throws -> [[String: Any]] {
        let value = try wire(defaults)
        #expect(value["version"] as? Int == 1)
        return try #require(value["events"] as? [[String: Any]])
    }
}

private final class LaunchHistoryWriteProbeDefaults: UserDefaults {
    private let probeLock = NSLock()
    private var rejection = false
    private var attempts = 0
    private var threads: [Bool] = []

    var rejectsWrites: Bool {
        get { probeLock.withLock { rejection } }
        set { probeLock.withLock { rejection = newValue } }
    }
    var attemptCount: Int { probeLock.withLock { attempts } }
    var writeThreads: [Bool] { probeLock.withLock { threads } }

    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == "tools.launchHistory.v1" {
            let rejected = probeLock.withLock {
                attempts += 1
                threads.append(Thread.isMainThread)
                return rejection
            }
            if rejected { return }
        }
        super.set(value, forKey: defaultName)
    }
}

private final class LaunchHistoryBarrierDefaults: UserDefaults {
    private let probeLock = NSLock()
    private let started = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private var attempts = 0
    private var threads: [Bool] = []
    private var firstData: Data?
    private var timedOut: Bool?

    var attemptCount: Int { probeLock.withLock { attempts } }
    var writeThreads: [Bool] { probeLock.withLock { threads } }
    var firstAttemptData: Data? { probeLock.withLock { firstData } }
    var firstWriteTimedOut: Bool? { probeLock.withLock { timedOut } }

    func waitForFirstWrite() -> DispatchTimeoutResult {
        started.wait(timeout: .now() + .seconds(5))
    }

    func releaseFirstWrite() {
        release.signal()
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        guard defaultName == "tools.launchHistory.v1" else {
            super.set(value, forKey: defaultName)
            return
        }
        let isFirst = probeLock.withLock {
            attempts += 1
            threads.append(Thread.isMainThread)
            guard attempts == 1 else { return false }
            firstData = value as? Data
            return true
        }
        if isFirst {
            started.signal()
            // No probeLock is held while the writer is blocked.
            let result = release.wait(timeout: .now() + .seconds(5))
            probeLock.withLock { timedOut = result == .timedOut }
            return // Deliberately drop the first write to fail its readback.
        }
        super.set(value, forKey: defaultName)
    }
}
