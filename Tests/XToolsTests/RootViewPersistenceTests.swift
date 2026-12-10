@testable import XTools
import Foundation
import Testing

struct RootViewPersistenceTests {
    @MainActor
    @Test func rootModelRestoresSelectedToolAndSidebarVisibilityWhenPreferencesAreInjected() {
        let defaults = Self.defaults()
        let preferences = ToolPreferenceStore(defaults: defaults)
        let model = RootViewModel(preferences: preferences)

        #expect(model.selectedToolID == nil)
        #expect(model.sidebarVisibility == .visible)

        model.selectedToolID = .persistedTool
        model.sidebarVisibility = .hidden
        model.autoResumeLastTool = true

        let reloaded = RootViewModel(preferences: ToolPreferenceStore(defaults: defaults))
        #expect(reloaded.selectedToolID == .persistedTool)
        #expect(reloaded.sidebarVisibility == .hidden)
    }

    @MainActor
    @Test func disabledResumeKeepsTheInitialSelectionEmptyAndRetainsTheStoredTool() {
        let preferences = ToolPreferenceStore(defaults: Self.defaults())
        preferences.set("persisted-tool", for: AppShellPreferenceKeys.selectedToolID)
        preferences.set(false, for: AppShellPreferenceKeys.autoResumeLastTool)

        #expect(RootViewModel(preferences: preferences).selectedToolID == nil)
        #expect(RootViewModel.startupSelection(preferences: preferences).toolID == nil)
        #expect(preferences.value(for: AppShellPreferenceKeys.selectedToolID) == "persisted-tool")
    }

    @MainActor
    @Test func invalidPersistedSelectionFallsBackThroughNavigationAndPersistsTheValidDefault() {
        let defaults = Self.defaults()
        let preferences = ToolPreferenceStore(defaults: defaults)
        preferences.set(true, for: AppShellPreferenceKeys.autoResumeLastTool)
        preferences.set("removed-tool", for: AppShellPreferenceKeys.selectedToolID)
        let fixture = Self.fixture(preferences: preferences, defaults: defaults)

        #expect(fixture.viewModel.selectedToolID == ToolID(rawValue: "removed-tool"))

        fixture.actions.selectDefaultToolIfNeeded(.persistedTool)

        #expect(fixture.viewModel.selectedToolID == .persistedTool)
        #expect(ToolPreferenceStore(defaults: defaults).value(for: AppShellPreferenceKeys.selectedToolID) == "persisted-tool")
    }

    @MainActor
    @Test func validPersistedSelectionIsNotOverwrittenByTheProjectedDefault() {
        let defaults = Self.defaults()
        let preferences = ToolPreferenceStore(defaults: defaults)
        preferences.set(true, for: AppShellPreferenceKeys.autoResumeLastTool)
        preferences.set("secondary-tool", for: AppShellPreferenceKeys.selectedToolID)
        let fixture = Self.fixture(preferences: preferences, defaults: defaults)

        fixture.actions.selectDefaultToolIfNeeded(.persistedTool)

        #expect(fixture.viewModel.selectedToolID == .secondaryTool)
    }

    @MainActor
    @Test func invalidSidebarPreferenceFallsBackToVisible() {
        let defaults = Self.defaults()
        defaults.set("future-case", forKey: "tools.shell.sidebarVisibility.v1")

        let model = RootViewModel(preferences: ToolPreferenceStore(defaults: defaults))

        #expect(model.sidebarVisibility == .visible)
    }

    @MainActor
    @Test func sidebarLegacyRawValuesPersistThroughTogglesAndFreshDefaults() throws {
        let rawKey = "tools.shell.sidebarVisibility.v1"
        let sentinelKey = "RootViewPersistenceTests.sidebarSentinel"
        let examples: [(initialRaw: String, initialState: SidebarVisibility,
                        nextRaw: String, nextState: SidebarVisibility)] = [
            ("visible", .visible, "hidden", .hidden),
            ("hidden", .hidden, "visible", .visible)
        ]

        for example in examples {
            let suiteName = "RootViewPersistenceTests.sidebarRaw.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let initialDomain: [String: Any] = [
                rawKey: example.initialRaw,
                sentinelKey: "keep-sidebar-sentinel"
            ]
            defaults.setPersistentDomain(initialDomain, forName: suiteName)

            let model = RootViewModel(preferences: ToolPreferenceStore(defaults: defaults))
            #expect(model.sidebarVisibility == example.initialState)
            #expect(Self.sidebarDomain(defaults, suiteName: suiteName).isEqual(to: initialDomain))

            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let restored = RootViewModel(preferences: ToolPreferenceStore(defaults: freshDefaults))
            #expect(restored.sidebarVisibility == example.initialState)
            #expect(Self.sidebarDomain(freshDefaults, suiteName: suiteName).isEqual(to: initialDomain))

            restored.toggleSidebar(reduceMotion: true)
            let toggledDomain: [String: Any] = [
                rawKey: example.nextRaw,
                sentinelKey: "keep-sidebar-sentinel"
            ]
            #expect(restored.sidebarVisibility == example.nextState)
            #expect(freshDefaults.object(forKey: rawKey) as? String == example.nextRaw)
            #expect(Self.sidebarDomain(freshDefaults, suiteName: suiteName).isEqual(to: toggledDomain))

            let toggledDefaults = try #require(UserDefaults(suiteName: suiteName))
            let toggled = RootViewModel(preferences: ToolPreferenceStore(defaults: toggledDefaults))
            #expect(toggled.sidebarVisibility == example.nextState)
            #expect(Self.sidebarDomain(toggledDefaults, suiteName: suiteName).isEqual(to: toggledDomain))

            toggled.toggleSidebar(reduceMotion: true)
            #expect(toggled.sidebarVisibility == example.initialState)
            #expect(toggledDefaults.object(forKey: rawKey) as? String == example.initialRaw)
            #expect(Self.sidebarDomain(toggledDefaults, suiteName: suiteName).isEqual(to: initialDomain))

            let finalDefaults = try #require(UserDefaults(suiteName: suiteName))
            let finalModel = RootViewModel(preferences: ToolPreferenceStore(defaults: finalDefaults))
            #expect(finalModel.sidebarVisibility == example.initialState)
            #expect(Self.sidebarDomain(finalDefaults, suiteName: suiteName).isEqual(to: initialDomain))
        }
    }

    @MainActor
    @Test func sidebarFallbackReadsAndSameValueAssignmentsPreserveTheWholeDomain() throws {
        let rawKey = "tools.shell.sidebarVisibility.v1"
        let storedValues: [String?] = [nil, "", "future-case"]

        for storedValue in storedValues {
            let suiteName = "RootViewPersistenceTests.sidebarFallback.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            var expectedDomain: [String: Any] = [:]
            if let storedValue {
                expectedDomain[rawKey] = storedValue
                expectedDomain["RootViewPersistenceTests.sidebarSentinel"] = "keep-fallback-sentinel"
            }
            defaults.setPersistentDomain(expectedDomain, forName: suiteName)

            let model = RootViewModel(preferences: ToolPreferenceStore(defaults: defaults))
            #expect(model.sidebarVisibility == .visible)
            #expect(Self.sidebarDomain(defaults, suiteName: suiteName).isEqual(to: expectedDomain))
            model.sidebarVisibility = .visible
            #expect(Self.sidebarDomain(defaults, suiteName: suiteName).isEqual(to: expectedDomain))

            let freshDefaults = try #require(UserDefaults(suiteName: suiteName))
            let restored = RootViewModel(preferences: ToolPreferenceStore(defaults: freshDefaults))
            #expect(restored.sidebarVisibility == .visible)
            #expect(Self.sidebarDomain(freshDefaults, suiteName: suiteName).isEqual(to: expectedDomain))
            restored.sidebarVisibility = .visible
            #expect(Self.sidebarDomain(freshDefaults, suiteName: suiteName).isEqual(to: expectedDomain))
        }
    }

    private static func sidebarDomain(_ defaults: UserDefaults, suiteName: String) -> NSDictionary {
        NSDictionary(dictionary: defaults.persistentDomain(forName: suiteName) ?? [:])
    }

    @MainActor
    private static func fixture(
        preferences: ToolPreferenceStore,
        defaults: UserDefaults
    ) -> Fixture {
        let registry = ToolRegistry(
            categories: [
                ToolCategory(id: .persistenceCategory, title: "Persistence", systemImage: "externaldrive")
            ],
            tools: [
                tool(.persistedTool, title: "Persisted"),
                tool(.secondaryTool, title: "Secondary")
            ]
        )
        let viewModel = RootViewModel(preferences: preferences)
        let favorites = FavoritesStore(defaults: defaults)
        let sidebarSections = SidebarSectionExpansionStore(defaults: defaults)
        return Fixture(
            viewModel: viewModel,
            actions: ToolNavigationActions(
                registry: registry,
                viewModel: viewModel,
                favorites: favorites,
                sidebarSections: sidebarSections
            )
        )
    }

    private static func tool(_ id: ToolID, title: String) -> RegisteredTool {
        RegisteredTool(
            id: id,
            title: title,
            categoryID: .persistenceCategory,
            systemImage: "gear",
            keywords: []
        ) { _ in ToolPageController(nibName: nil, bundle: nil) }
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "RootViewPersistenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @MainActor
    private struct Fixture {
        let viewModel: RootViewModel
        let actions: ToolNavigationActions
    }
}

private extension ToolID {
    static let persistedTool = ToolID(rawValue: "persisted-tool")
    static let secondaryTool = ToolID(rawValue: "secondary-tool")
}

private extension ToolCategoryID {
    static let persistenceCategory = ToolCategoryID(rawValue: "persistence-category")
}
