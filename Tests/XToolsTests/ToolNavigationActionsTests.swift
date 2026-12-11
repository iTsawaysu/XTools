@testable import XTools
import Foundation
import Testing

struct ToolNavigationActionsTests {
    @MainActor
    @Test func selectingToolExpandsOwningSectionAndCanDismissCommandPalette() {
        let fixture = Self.fixture()
        fixture.favorites.toggle(.jwt)
        fixture.sidebarSections.toggle(ToolNavigationSection.favorites.groupID)
        fixture.viewModel.openCommandPalette()

        let didSelect = fixture.actions.selectTool(.jwt, dismissCommandPalette: true)

        #expect(didSelect)
        #expect(fixture.viewModel.selectedToolID == .jwt)
        #expect(fixture.sidebarSections.isExpanded(ToolNavigationSection.favorites.groupID))
        #expect(!fixture.viewModel.showsCommandPalette)
    }

    @MainActor
    @Test func selectingCategoryToolExpandsItsCategorySection() {
        let fixture = Self.fixture()
        let development = ToolNavigationSection.category(.development)
        fixture.sidebarSections.toggle(development.groupID)

        let didSelect = fixture.actions.selectTool(.json)

        #expect(didSelect)
        #expect(fixture.viewModel.selectedToolID == .json)
        #expect(fixture.sidebarSections.isExpanded(development.groupID))
    }

    @MainActor
    @Test func favoriteToggleExpandsTheSectionThatNowOwnsTheSelectedTool() {
        let fixture = Self.fixture()
        fixture.viewModel.selectedToolID = .json
        let favorites = ToolNavigationSection.favorites
        let development = ToolNavigationSection.category(.development)
        fixture.sidebarSections.toggle(favorites.groupID)

        let becameFavorite = fixture.actions.toggleFavorite(.json)

        #expect(becameFavorite == true)
        #expect(fixture.favorites.isFavorite(.json))
        #expect(fixture.sidebarSections.isExpanded(favorites.groupID))

        let favoriteProjection = ToolNavigationProjection(
            registry: fixture.registry,
            favoriteIDs: fixture.favorites.favoriteIDs,
            selectedToolID: fixture.viewModel.selectedToolID,
            query: ""
        )
        #expect(favoriteProjection.selectedSection == .favorites)

        fixture.sidebarSections.toggle(development.groupID)
        let stoppedBeingFavorite = fixture.actions.toggleFavorite(.json)

        #expect(stoppedBeingFavorite == false)
        #expect(!fixture.favorites.isFavorite(.json))
        #expect(fixture.sidebarSections.isExpanded(development.groupID))

        let categoryProjection = ToolNavigationProjection(
            registry: fixture.registry,
            favoriteIDs: fixture.favorites.favoriteIDs,
            selectedToolID: fixture.viewModel.selectedToolID,
            query: ""
        )
        #expect(categoryProjection.selectedSection == .category(.development))
    }

    @MainActor
    @Test func selectCategoryOpensFirstToolOfNthCategory() {
        let fixture = Self.fixture()

        fixture.viewModel.openCommandPalette()
        let development = fixture.actions.selectCategory(at: 0)
        #expect(development)
        #expect(!fixture.viewModel.showsCommandPalette)
        #expect(fixture.viewModel.selectedToolID == .json)
        #expect(fixture.sidebarSections.isExpanded(ToolNavigationSection.category(.development).groupID))

        let web = fixture.actions.selectCategory(at: 1)
        #expect(web)
        #expect(fixture.viewModel.selectedToolID == .jwt)
        #expect(fixture.sidebarSections.isExpanded(ToolNavigationSection.category(.web).groupID))

        fixture.viewModel.openCommandPalette()
        #expect(!fixture.actions.selectCategory(at: 2))
        #expect(fixture.viewModel.showsCommandPalette)
        #expect(fixture.viewModel.selectedToolID == .jwt)
    }

    @MainActor
    @Test func moveFavoriteReordersWithinFavoritesAndExpandsTheSection() {
        let fixture = Self.fixture()
        fixture.favorites.toggle(.json)
        fixture.favorites.toggle(.regex)
        fixture.favorites.toggle(.jwt)
        let favorites = ToolNavigationSection.favorites
        fixture.sidebarSections.toggle(favorites.groupID)

        #expect(fixture.actions.moveFavorite(.json, by: 1))
        #expect(fixture.favorites.favoriteIDs == [.regex, .json, .jwt])
        #expect(fixture.sidebarSections.isExpanded(favorites.groupID))

        #expect(!fixture.actions.moveFavorite(.regex, by: -1))
        #expect(!fixture.actions.moveFavorite(.jwt, by: 1))
        #expect(fixture.favorites.favoriteIDs == [.regex, .json, .jwt])
    }

    @MainActor
    @Test func toolLaunchHistoryOnlyRecordsChangedSelection() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let history = ToolLaunchHistoryStore(defaults: nil, now: { now })
        let fixture = Self.fixture(launchHistory: history)

        #expect(fixture.actions.selectTool(.json))
        #expect(fixture.actions.selectTool(.json))
        #expect(fixture.actions.selectTool(.jwt))

        #expect(history.frecencyScore(for: .json, now: now) == 1)
        #expect(history.frecencyScore(for: .jwt, now: now) == 1)
        #expect(Set(history.recentToolIDs(limit: 5, now: now)) == Set([.json, .jwt]))
    }

    @MainActor
    @Test func unknownToolIDDoesNotMutateNavigationState() {
        let fixture = Self.fixture()
        fixture.viewModel.selectedToolID = .json
        fixture.viewModel.openCommandPalette()
        fixture.sidebarSections.toggle(ToolNavigationSection.category(.web).groupID)

        let didSelect = fixture.actions.selectTool(.missing, dismissCommandPalette: true)
        let favoriteResult = fixture.actions.toggleFavorite(.missing)

        #expect(!didSelect)
        #expect(favoriteResult == nil)
        #expect(fixture.viewModel.selectedToolID == .json)
        #expect(fixture.viewModel.showsCommandPalette)
        #expect(!fixture.sidebarSections.isExpanded(ToolNavigationSection.category(.web).groupID))
    }

    @MainActor
    @Test func startupResumeRecordsToolInBothRecentSurfaces() {
        let now = Date(timeIntervalSince1970: 1_000)
        let history = ToolLaunchHistoryStore(defaults: Self.defaults(), now: { now })
        let fixture = Self.fixture(launchHistory: history)
        fixture.viewModel.selectedToolID = .json
        fixture.viewModel.autoResumeLastTool = true

        fixture.actions.selectDefaultToolIfNeeded(.json)
        fixture.actions.selectDefaultToolIfNeeded(.json)

        #expect(fixture.viewModel.selectedToolID == .json)
        #expect(history.recentTools.map(\.toolID) == [.json])
        #expect(history.frecencyScore(for: .json, now: now) == 1)
    }

    @MainActor
    @Test func startupResumeUpdatesHistoryScoringInMemory() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let history = ToolLaunchHistoryStore(defaults: nil, now: { now })
        let fixture = Self.fixture(launchHistory: history)
        fixture.viewModel.selectedToolID = .json
        fixture.viewModel.autoResumeLastTool = true

        fixture.actions.selectDefaultToolIfNeeded(.json)
        fixture.actions.selectDefaultToolIfNeeded(.json)

        #expect(history.recentToolIDs(limit: 5, now: now) == [.json])
        #expect(history.frecencyScore(for: .json, now: now) == 1)
    }

    @MainActor
    @Test func reopeningFromDashboardUpdatesBothRecentSurfaces() {
        let start = Date()
        var now = start
        let history = ToolLaunchHistoryStore(defaults: nil, now: { now })
        let fixture = Self.fixture(launchHistory: history)

        #expect(fixture.actions.selectTool(.json))
        let reopened = start.addingTimeInterval(91 * 86_400)
        now = reopened
        #expect(fixture.actions.selectTool(.json))
        #expect(history.recentTools.first?.lastOpenedAt == start)
        fixture.actions.openDashboard()
        #expect(fixture.actions.selectTool(.json))
        #expect(history.recentTools.first?.lastOpenedAt == reopened)
        #expect(history.frecencyScore(for: .json, now: reopened) > 1)
    }

    @MainActor
    @Test func defaultSelectionUsesProjectedDefaultWithoutOverwritingExistingSelection() {
        let fixture = Self.fixture()
        fixture.viewModel.autoResumeLastTool = true
        fixture.favorites.toggle(.jwt)

        let projection = ToolNavigationProjection(
            registry: fixture.registry,
            favoriteIDs: fixture.favorites.favoriteIDs,
            selectedToolID: fixture.viewModel.selectedToolID,
            query: ""
        )

        fixture.actions.selectDefaultToolIfNeeded(projection.defaultToolID)
        #expect(fixture.viewModel.selectedToolID == .jwt)

        fixture.actions.selectDefaultToolIfNeeded(.json)
        #expect(fixture.viewModel.selectedToolID == .jwt)
    }

    @MainActor
    @Test func defaultSelectionKeepsDashboardWhenAutoResumeIsDisabled() {
        let fixture = Self.fixture()
        fixture.viewModel.selectedToolID = .json
        fixture.viewModel.autoResumeLastTool = false

        fixture.actions.selectDefaultToolIfNeeded(.json)

        #expect(fixture.viewModel.selectedToolID == nil)
    }

    @MainActor
    @Test func favoritesLoadWithoutDuplicatesOrUnknownIDs() {
        let defaults = Self.defaults()
        defaults.set(["jwt", "missing", "jwt", "json"], forKey: "tools.favorites.v1")

        let favorites = FavoritesStore(
            defaults: defaults,
            validToolIDs: [.jwt, .json]
        )

        #expect(favorites.favoriteIDs == [.jwt, .json])
        #expect(favorites.isFavorite(.jwt))
        #expect(!favorites.isFavorite(.missing))
    }

    @MainActor
    @Test func favoritesMoveClampsAtEdgesAndPersistsTheNewOrder() {
        let defaults = Self.defaults()
        let favorites = FavoritesStore(
            defaults: defaults,
            validToolIDs: [.json, .regex, .jwt]
        )
        favorites.toggle(.json)
        favorites.toggle(.regex)
        favorites.toggle(.jwt)

        #expect(favorites.move(.json, by: 1))
        #expect(favorites.favoriteIDs == [.regex, .json, .jwt])
        #expect(defaults.array(forKey: "tools.favorites.v1") as? [String] == ["regex", "json", "jwt"])

        #expect(!favorites.move(.regex, by: -1))
        #expect(!favorites.move(.jwt, by: 1))
        #expect(favorites.favoriteIDs == [.regex, .json, .jwt])
        #expect(favorites.move(.jwt, by: -2))
        #expect(FavoritesStore(defaults: defaults).favoriteIDs == [.jwt, .regex, .json])
    }

    @MainActor
    @Test func extremeFavoriteOffsetsLeavePersistedOrderUnchanged() {
        let defaults = Self.defaults()
        let stored = ["json", "jwt", "json", "missing"]
        defaults.set(stored, forKey: "tools.favorites.v1")
        let favorites = FavoritesStore(defaults: defaults, validToolIDs: [.json, .jwt])

        for offset in [Int.max, Int.min] {
            #expect(!favorites.move(.jwt, by: offset))
            #expect(favorites.favoriteIDs == [.json, .jwt])
            #expect(defaults.stringArray(forKey: "tools.favorites.v1") == stored)
        }
    }

    @MainActor
    @Test func favoritesToggleKeepsOrderAndSetMembershipInSync() {
        let favorites = FavoritesStore(
            defaults: Self.defaults(),
            validToolIDs: [.json, .jwt]
        )

        #expect(favorites.toggle(.json))
        #expect(favorites.toggle(.jwt))
        #expect(favorites.favoriteIDs == [.json, .jwt])
        #expect(favorites.isFavorite(.json))

        #expect(!favorites.toggle(.json))
        #expect(favorites.favoriteIDs == [.jwt])
        #expect(!favorites.isFavorite(.json))
        #expect(favorites.isFavorite(.jwt))
    }

    @MainActor
    private static func fixture(
        launchHistory: ToolLaunchHistoryStore? = nil
    ) -> Fixture {
        let registry = ToolRegistry(
            categories: [
                ToolCategory(id: .development, title: "Development", systemImage: "hammer"),
                ToolCategory(id: .web, title: "Web", systemImage: "globe")
            ],
            tools: [
                tool(.json, title: "JSON Formatter", categoryID: .development),
                tool(.regex, title: "Regex Tester", categoryID: .development),
                tool(.jwt, title: "Token Inspector", categoryID: .web)
            ]
        )
        let viewModel = RootViewModel()
        let favorites = FavoritesStore(defaults: defaults())
        let sidebarSections = SidebarSectionExpansionStore(defaults: defaults())
        return Fixture(
            registry: registry,
            viewModel: viewModel,
            favorites: favorites,
            sidebarSections: sidebarSections,
            actions: ToolNavigationActions(
                registry: registry,
                viewModel: viewModel,
                favorites: favorites,
                sidebarSections: sidebarSections,
                launchHistory: launchHistory
            )
        )
    }

    private static func tool(
        _ id: ToolID,
        title: String,
        categoryID: ToolCategoryID
    ) -> RegisteredTool {
        RegisteredTool(
            id: id,
            title: title,
            categoryID: categoryID,
            systemImage: "gear",
            keywords: []
        ) { _ in ToolPageController(nibName: nil, bundle: nil) }
    }

    private static func defaults() -> UserDefaults {
        let suiteName = "ToolNavigationActionsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @MainActor
    private struct Fixture {
        let registry: ToolRegistry
        let viewModel: RootViewModel
        let favorites: FavoritesStore
        let sidebarSections: SidebarSectionExpansionStore
        let actions: ToolNavigationActions
    }
}

private extension ToolID {
    static let json = ToolID(rawValue: "json")
    static let regex = ToolID(rawValue: "regex")
    static let jwt = ToolID(rawValue: "jwt")
    static let missing = ToolID(rawValue: "missing")
}
