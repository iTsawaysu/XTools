import AppKit
import SwiftUI

struct SidebarView: View {
    static let idealWidth: CGFloat = 220

    let projection: ToolNavigationProjection
    let selectedToolID: ToolID?
    let favoriteOrder: [ToolID]
    @Binding var searchText: String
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var isSearchActive: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SidebarNavigationList(
            configuration: configuration,
            searchText: $searchText,
            focusToken: searchFocusToken,
            themePreference: themePreference,
            onDashboard: onOpenDashboard,
            onPreferences: onPreferences,
            onSelectTheme: onSelectTheme
        )
        .frame(width: Self.idealWidth, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .toolSurface(.sidebar, fallback: ToolTheme.sidebarBackground, in: Rectangle())
    }

    private var configuration: SidebarNavigationListConfiguration {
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
