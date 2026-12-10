import AppKit

@MainActor
struct SidebarPresentation {
    let projection: ToolNavigationProjection
    let selectedToolID: ToolID?
    let favoriteOrder: [ToolID]
    let searchText: SearchTextBinding
    let searchFocusToken: Int
    let onSelectTool: (ToolID) -> Void
    let onOpenDashboard: () -> Void
    let onToggleFavorite: (ToolID) -> Void
    let onMoveFavorite: (ToolID, Int) -> Void
    let isSectionExpanded: (ToolNavigationSection) -> Bool
    let onToggleSection: (ToolNavigationSection) -> Void
    var onToggleSectionExclusive: ((ToolNavigationSection) -> Void)? = nil
    let onPreferences: () -> Void
    let themePreference: AppThemePreference
    let onSelectTheme: (AppThemePreference) -> Void

    var reduceMotion = false
    var colorScheme: ToolColorScheme = .light

    private var isSearchActive: Bool {
        !searchText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var configuration: SidebarNavigationListConfiguration {
        SidebarNavigationListConfiguration(
            entries: sidebarEntries,
            selectedToolID: selectedToolID,
            selectedSection: projection.selectedSection,
            favoriteOrder: favoriteOrder,
            isSearchActive: isSearchActive,
            reduceMotion: reduceMotion,
            colorScheme: colorScheme == .dark ? .dark : .light,
            onSelectTool: onSelectTool,
            onToggleFavorite: onToggleFavorite,
            onToggleSection: { section in
                guard !isSearchActive else { return }
                onToggleSection(section)
            },
            onToggleSectionExclusive: { section in
                guard !isSearchActive else { return }
                onToggleSectionExclusive?(section)
            },
            onMoveFavorite: onMoveFavorite
        )
    }

    private var sidebarEntries: [SidebarNavigationEntry] {
        SidebarNavigationEntryProjection.entries(
            groups: projection.sidebarGroups,
            isSearchActive: isSearchActive,
            isSectionExpanded: { isSectionExpanded($0) }
        )
    }
}
