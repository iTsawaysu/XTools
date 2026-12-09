import AppKit
import SwiftUI

/// 过渡宿主传入导航快照和输入绑定。按钮、列表和焦点由同一侧栏持有。
struct SidebarNavigationList: NSViewRepresentable {
    let configuration: SidebarNavigationListConfiguration
    @Binding var searchText: String
    let focusToken: Int
    let themePreference: AppThemePreference
    let onDashboard: () -> Void
    let onPreferences: () -> Void
    let onSelectTheme: (AppThemePreference) -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> AppKitSearchFieldCoordinator {
        AppKitSearchFieldCoordinator(text: $searchText, processedFocusToken: 0, focusRetryDelays: [0.05])
    }

    func makeNSView(context: Context) -> SidebarContentView {
        let sidebar = SidebarContentView()
        let search = sidebar.search
        AppKitSearchFieldLifecycle.attach(
            search.field, configuration: SidebarSearchTextField.configuration,
            text: $searchText, focusToken: focusToken, coordinator: context.coordinator,
            onFocusChange: { [weak search] in search?.setFocused($0) }
        )
        AppKitSearchFieldCoordinator.registerSidebarSearch(field: search.field, coordinator: context.coordinator)
        return sidebar
    }

    func updateNSView(_ sidebar: SidebarContentView, context: Context) {
        let search = sidebar.search
        sidebar.onDashboard = onDashboard
        sidebar.onPreferences = onPreferences
        sidebar.onSelectTheme = onSelectTheme
        sidebar.update(configuration, theme: themePreference, enabled: isEnabled)
        search.clearSearch = { searchText = "" }
        search.updateClearButton(hasText: !searchText.isEmpty, reduceMotion: configuration.reduceMotion)
        AppKitSearchFieldLifecycle.update(
            search.field, configuration: SidebarSearchTextField.configuration,
            text: $searchText, focusToken: focusToken, coordinator: context.coordinator,
            onFocusChange: { [weak search] in search?.setFocused($0) }
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarContentView, context: Context) -> CGSize? {
        guard let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: SidebarView.idealWidth, height: height)
    }

    static func dismantleNSView(_ sidebar: SidebarContentView, coordinator: AppKitSearchFieldCoordinator) {
        coordinator.invalidateFocusRequests()
        AppKitSearchFieldCoordinator.unregisterSidebarSearch()
    }
}
