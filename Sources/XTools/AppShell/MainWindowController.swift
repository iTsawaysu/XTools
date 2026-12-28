import AppKit

private final class MinimumClampedWindow: NSWindow {
    override func setContentSize(_ size: NSSize) {
        let minSize = contentMinSize
        let clamped = NSSize(
            width: max(size.width, minSize.width),
            height: max(size.height, minSize.height)
        )
        super.setContentSize(clamped)
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private static let minimumContentSize = NSSize(width: 960, height: 640)
    let model: RootViewModel
    let navigation: ToolNavigationActions
    private let defaults: UserDefaults
    private let titlebar: WindowToolbarController
    var onClose: (() -> Void)?

    init(defaults: UserDefaults = .standard, autosave: Bool = true, pasteboard: NSPasteboard? = nil) {
        self.defaults = defaults
        let preferences = ToolPreferenceStore(defaults: defaults)
        let registry = ToolRegistry.default
        let model = RootViewModel(preferences: preferences)
        self.model = model
        let favorites = FavoritesStore(defaults: defaults, validToolIDs: Set(registry.categoryGroups().flatMap { $0.tools.map(\.id) }))
        navigation = ToolNavigationActions(
            registry: registry, viewModel: model, favorites: favorites,
            sidebarSections: SidebarSectionExpansionStore(defaults: defaults),
            launchHistory: ToolLaunchHistoryStore(defaults: defaults)
        )
        let toastCenter = ToolToastCenter()
        titlebar = WindowToolbarController(navigation: navigation, toastCenter: toastCenter)
        let window = MinimumClampedWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = "Tools"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = ToolPalette.workspaceBackground
        window.toolbarStyle = .unifiedCompact
        window.toolbar = titlebar.toolbar
        let container = NSViewController()
        let root = RootView(defaults: defaults, navigation: navigation, toastCenter: toastCenter, pasteboard: pasteboard)
        root.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        root.autoresizingMask = [.width, .height]
        container.view = root
        container.addChild(root.detail.stage)
        let toasts = ToolToastHost(center: toastCenter)
        toasts.frame = container.view.bounds
        toasts.autoresizingMask = [.width, .height]
        container.view.addSubview(toasts)
        window.contentViewController = container
        let minimum = Self.minimumContentSize
        window.contentMinSize = minimum
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.center()
        if autosave { window.setFrameAutosaveName("main") }
        window.layoutIfNeeded()
        window.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(showPreferences), name: .presentXToolsPreferences, object: window
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func showPreferences(_ notification: Notification) {
        guard let window, window.attachedSheet == nil else { return }
        if model.showsCommandPalette { model.toggleCommandPalette() }
        RootPreferencesSheet(defaults: defaults, model: model).present(in: window)
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .presentXToolsPreferences, object: window)
        onClose?()
    }
}
