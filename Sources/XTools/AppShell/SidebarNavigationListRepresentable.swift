import AppKit

final class SidebarView: ToolSurface {
    static let idealWidth: CGFloat = 236
    private let sidebar = SidebarContentView()
    private let coordinator: AppKitSearchFieldCoordinator

    init(text: SearchTextBinding) {
        coordinator = AppKitSearchFieldCoordinator(text: text, processedFocusToken: 0, focusRetryDelays: [0.05])
        super.init(frame: .zero)
        fill = .clear
        strokeWidth = 0
        sidebar.frame = bounds
        sidebar.autoresizingMask = [.width, .height]
        addSubview(sidebar)
        let search = sidebar.search
        AppKitSearchFieldLifecycle.attach(
            search.field, configuration: SidebarSearchTextField.configuration,
            text: text, focusToken: 0, coordinator: coordinator,
            onFocusChange: { [weak search] in search?.setFocused($0) }
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            coordinator.invalidateFocusRequests()
            AppKitSearchFieldCoordinator.unregisterSidebarSearch(coordinator)
        } else {
            AppKitSearchFieldCoordinator.registerSidebarSearch(field: sidebar.search.field, coordinator: coordinator)
        }
    }

    func update(_ state: SidebarPresentation, enabled: Bool) {
        let search = sidebar.search
        let configuration = state.configuration
        sidebar.onDashboard = state.onOpenDashboard
        sidebar.onPreferences = state.onPreferences
        sidebar.onSelectTheme = state.onSelectTheme
        sidebar.update(configuration, theme: state.themePreference, enabled: enabled)
        setAccessibilityHidden(!enabled)
        search.clearSearch = { [text = state.searchText] in text.wrappedValue = "" }
        search.updateClearButton(hasText: !state.searchText.wrappedValue.isEmpty, reduceMotion: configuration.reduceMotion)
        AppKitSearchFieldLifecycle.update(
            search.field, configuration: SidebarSearchTextField.configuration,
            text: state.searchText, focusToken: state.searchFocusToken, coordinator: coordinator,
            onFocusChange: { [weak search] in search?.setFocused($0) }
        )
    }
}
