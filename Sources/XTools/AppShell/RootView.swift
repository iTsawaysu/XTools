import AppKit
import Combine

final class RootView: ToolSurface {
    private let viewModel: RootViewModel
    private let toastCenter: ToolToastCenter
    private let fileInputPanelCoordinator = FileInputPanelCoordinator()
    private let fileOutputPanelCoordinator = FileOutputPanelCoordinator()
    private let favorites: FavoritesStore
    private let launchHistory: ToolLaunchHistoryStore
    private let smartPaste = SmartPasteMonitor()
    private let hubSegmentEntryHint = HubSegmentEntryHint()
    private let systemAppearanceSource: SystemAppearanceSource
    private let sidebarProjectionCache = SidebarProjectionCache()
    private let defaults: UserDefaults
    private let toolPasteboard: NSPasteboard?
    private let registry = ToolRegistry.default
    private let navigationActions: ToolNavigationActions
    private let sidebarBackdrop: ToolSurface = {
        let v = ToolSurface()
        v.fill = ToolPalette.sidebarBackground
        v.strokeWidth = 0
        v.setAccessibilityElement(false)
        return v
    }()
    private let sidebarDivider = ToolSurface()
    private let sidebar: SidebarView
    private let search: SearchTextBinding
    private let palette = CommandPaletteOverlayView()
    private let owner: WindowAppearanceOwnerView
    let detail: ToolDetailHostView
    private var subscriptions = Set<AnyCancellable>()
    private var pendingUpdate = false
    private var mounted = false
    private var windowClose: AnyCancellable?
    private var lastTool: ToolID?
    private var sidebarVisible: Bool?
    private var lastReduceMotion: Bool?
    private let motionOverride: Bool?
    private var reduceMotion: Bool { motionOverride ?? ToolMotion.systemReduceMotionEnabled }
    private var themePreference: AppThemePreference {
        AppThemePreference(preferenceValue: defaults.string(forKey: AppThemePreference.defaultsKey) ?? "")
    }

    init(
        viewModel: RootViewModel? = nil,
        defaults: UserDefaults = .standard,
        workspaceRepository: ToolWorkspaceRepository? = nil,
        systemAppearanceSource: SystemAppearanceSource? = nil,
        navigation: ToolNavigationActions? = nil,
        toastCenter: ToolToastCenter? = nil,
        pasteboard: NSPasteboard? = nil,
        reduceMotion: Bool? = nil
    ) {
        motionOverride = reduceMotion
        self.defaults = defaults
        self.toolPasteboard = pasteboard
        let preferences = ToolPreferenceStore(defaults: defaults)
        let model = navigation?.viewModel ?? viewModel ?? RootViewModel(preferences: preferences)
        self.viewModel = model
        self.toastCenter = toastCenter ?? ToolToastCenter()
        let validToolIDs = Set(registry.categoryGroups().flatMap { $0.tools.map(\.id) })
        favorites = navigation?.favorites ?? FavoritesStore(defaults: defaults, validToolIDs: validToolIDs)
        launchHistory = navigation?.launchHistory ?? ToolLaunchHistoryStore(defaults: defaults)
        self.systemAppearanceSource = systemAppearanceSource ?? SystemAppearanceSource()
        navigationActions = navigation ?? ToolNavigationActions(
            registry: registry, viewModel: model, favorites: favorites,
            sidebarSections: navigation?.sidebarSections ?? SidebarSectionExpansionStore(defaults: defaults),
            launchHistory: launchHistory
        )
        owner = WindowAppearanceOwnerView(preference: AppThemePreference(
            preferenceValue: defaults.string(forKey: AppThemePreference.defaultsKey) ?? ""
        ))
        search = SearchTextBinding(get: { model.searchText }, set: { model.searchText = $0 })
        sidebar = SidebarView(text: search)
        detail = ToolDetailHostView(
            registry: registry, launchHistory: launchHistory,
            workspaceRepository: workspaceRepository ?? ToolWorkspaceRepository(preferences: preferences),
            favorites: favorites, routing: DetailActionRoutingBox(navigationActions),
            smartPaste: smartPaste, entryHint: hubSegmentEntryHint
        )
        super.init(frame: .zero)
        fill = ToolPalette.workspaceBackground
        strokeWidth = 0
        wantsLayer = true
        detail.toastCenter = self.toastCenter
        detail.pasteboard = pasteboard
        detail.fileInputPanelClient = fileInputPanelCoordinator.client
        detail.fileOutputPanelClient = fileOutputPanelCoordinator.client
        detail.onOpenClipboardSuggestion = { [weak self] in self?.openClipboardSuggestion($0) }
        sidebarDivider.fill = ToolPalette.border
        sidebarDivider.strokeWidth = 0
        sidebarDivider.setAccessibilityElement(false)
        addSubview(owner)
        addSubview(WindowChromeConfigurator(navigation: navigationActions))
        addSubview(FilePanelWindowView(coordinator: fileInputPanelCoordinator))
        addSubview(FilePanelWindowView(coordinator: fileOutputPanelCoordinator))
        addSubview(sidebarBackdrop)
        addSubview(sidebarDivider)
        addSubview(sidebar)
        addSubview(detail)
        addSubview(palette)
        observeChanges()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func observeChanges() {
        for changes in [viewModel.objectWillChange, favorites.objectWillChange,
                        navigationActions.sidebarSections.objectWillChange, systemAppearanceSource.objectWillChange] {
            changes.sink { [weak self] in self?.scheduleUpdate() }.store(in: &subscriptions)
        }
        viewModel.commandPalettePresentation.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in self?.updatePalette() }
        }.store(in: &subscriptions)
        let notifications = NotificationCenter.default
        notifications.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshPasteboard() }.store(in: &subscriptions)
        notifications.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.mounted, let window = self.window else { return }
                let next = self.themePreference
                if self.owner.preference == next {
                    next.apply(to: window)
                } else {
                    self.scheduleUpdate()
                }
            }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in self?.scheduleUpdate() }.store(in: &subscriptions)
    }

    private func scheduleUpdate() {
        guard !pendingUpdate else { return }
        pendingUpdate = true
        Task { @MainActor [weak self] in
            self?.pendingUpdate = false
            self?.updateShell()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { suspend() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func suspend() {
        guard mounted else { return }
        mounted = false
        windowClose = nil
        lastTool = nil
        lastReduceMotion = nil
        viewModel.closeCommandPalette()
        palette.detach()
        detail.suspend()
        if let window {
            fileInputPanelCoordinator.detach(from: window)
            fileOutputPanelCoordinator.detach(from: window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        mounted = true
        windowClose = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.suspend() }
        navigationActions.selectDefaultToolIfNeeded(sidebarProjection.defaultToolID)
        updateShell()
        refreshPasteboard()
        ToolPageEntryBenchmark.runIfRequested(registry: registry, navigationActions: navigationActions)
    }

    private func refreshPasteboard(force: Bool = false) {
        guard mounted, window != nil else { return }
        smartPaste.refresh(registry: registry, pasteboard: toolPasteboard ?? .general, force: force)
    }

    private func updateShell() {
        guard mounted, window != nil else { return }
        CommandPaletteTrace.count(.rootBody)
        let theme = themePreference
        let reduced = reduceMotion
        if owner.preference != theme {
            if !reduced {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = ToolMotion.Duration.themeCrossfade
                layer?.add(fade, forKey: "theme")
            }
            owner.preference = theme
        }
        let visible = viewModel.sidebarVisibility == .visible
        let actions = navigationActions
        let model = viewModel
        sidebar.update(SidebarPresentation(
            projection: sidebarProjection, selectedToolID: model.selectedToolID,
            favoriteOrder: favorites.favoriteIDs, searchText: search, searchFocusToken: model.searchFocusToken,
            onSelectTool: { _ = actions.selectTool($0) }, onOpenDashboard: actions.openDashboard,
            onToggleFavorite: { _ = actions.toggleFavorite($0) },
            onMoveFavorite: { _ = actions.moveFavorite($0, by: $1) },
            isSectionExpanded: actions.isSectionExpanded, onToggleSection: { actions.toggleSection($0) },
            onToggleSectionExclusive: { actions.toggleSection($0, exclusive: true) },
            onPreferences: { [weak self] in self?.showPreferences() },
            themePreference: theme, onSelectTheme: { [weak self] in self?.setTheme($0) },
            reduceMotion: reduced, colorScheme: theme.colorScheme ?? systemAppearanceSource.colorScheme
        ), enabled: visible)
        if sidebarVisible != visible {
            let animate = sidebarVisible != nil && !reduced && !model.reduceSidebarMotion
            sidebarVisible = visible
            layoutColumns(animated: animate)
            needsDisplay = true
        }
        let changed = lastTool != model.selectedToolID
        if changed || lastReduceMotion != reduced {
            lastTool = model.selectedToolID
            lastReduceMotion = reduced
            smartPaste.noteSelectedTool(lastTool)
            detail.show(lastTool, reduceMotion: reduced)
            if changed && lastTool == nil { refreshPasteboard(force: true) }
        }
        updatePalette()
    }

    var showsCommandPalette: Bool { viewModel.showsCommandPalette }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if showsCommandPalette { return palette.performKeyEquivalent(with: event) }
        return super.performKeyEquivalent(with: event)
    }

    override func layout() {
        super.layout()
        layoutColumns(animated: false)
    }

    private func layoutColumns(animated: Bool) {
        let visible = sidebarVisible ?? true
        let width = SidebarView.idealWidth
        let leading = visible ? width : 0
        let content = window.map { bounds.intersection(convert($0.contentLayoutRect, from: nil)) } ?? bounds
        let area = content.isNull ? bounds : content
        let side = NSRect(x: leading - width, y: area.minY, width: width, height: area.height)
        let backdropFrame = NSRect(x: leading - width, y: 0, width: width, height: bounds.height)
        let dividerFrame = NSRect(x: leading - 0.5, y: 0, width: 0.5, height: bounds.height)
        let page = NSRect(x: leading, y: area.minY, width: max(0, area.width - leading), height: area.height)
        // Cover full window including transparent titlebar so scrim has zero top cutoff seam
        palette.frame = bounds
        if let motion = ToolMotion.animation(ToolMotion.AppKitPreset.shellResize, reduceMotion: !animated) {
            sidebar.isHidden = false
            sidebarBackdrop.isHidden = false
            sidebarDivider.isHidden = false
            motion.animate {
                sidebarBackdrop.animator().frame = backdropFrame
                sidebarDivider.animator().frame = dividerFrame
                sidebar.animator().frame = side
                detail.animator().frame = page
            } completion: { [weak self] in
                if self?.sidebarVisible == false {
                    self?.sidebar.isHidden = true
                    self?.sidebarBackdrop.isHidden = true
                    self?.sidebarDivider.isHidden = true
                }
            }
        } else {
            sidebarBackdrop.frame = backdropFrame
            sidebarDivider.frame = dividerFrame
            sidebar.frame = side
            detail.frame = page
            sidebar.isHidden = !visible
            sidebarBackdrop.isHidden = !visible
            sidebarDivider.isHidden = !visible
        }
    }

    private func updatePalette() {
        guard mounted, window != nil else { return }
        palette.update(
            presentation: viewModel.commandPalettePresentation, registry: registry, actions: commandBaseActions,
            usage: launchHistory, reduceMotion: reduceMotion,
            callbacks: .init(selectTool: { [weak self] in self?.launchFromPalette($0, segment: $1) },
                             runCommand: { [weak self] in self?.runPaletteCommand($0) },
                             requestFocus: viewModel.focusCommandPalette, dismiss: navigationActions.closeCommandPalette)
        )
    }

    private func openClipboardSuggestion(_ suggestion: SmartPasteMonitor.Suggestion) {
        hubSegmentEntryHint.request = suggestion.hubSegment.map {
            HubSegmentEntryHint.Request(toolID: suggestion.toolID, segment: $0)
        }
        _ = navigationActions.selectTool(suggestion.toolID)
    }

    private var sidebarProjection: ToolNavigationProjection {
        CommandPaletteTrace.count(.sidebarProjection)
        return sidebarProjectionCache.projection(
            registry: registry,
            favoriteIDs: favorites.favoriteIDs,
            selectedToolID: viewModel.selectedToolID,
            query: viewModel.searchText
        )
    }

    private func launchFromPalette(_ toolID: ToolID, segment: String?) {
        if let segment {
            hubSegmentEntryHint.request = HubSegmentEntryHint.Request(
                toolID: toolID,
                segment: segment
            )
        }
        _ = navigationActions.selectTool(toolID)
        navigationActions.closeCommandPalette()
    }

    private var commandBaseActions: [CommandActionEntry] {
        [
            CommandActionEntry(
                id: .toggleAppearance,
                title: "切换主题",
                subtitle: themePreference.title,
                systemImage: themePreference.icon,
                keywords: ["外观", "深色", "浅色", "跟随系统", "theme"]
            ),
            CommandActionEntry(
                id: .toggleSidebar,
                title: viewModel.sidebarTogglePresentation.title,
                subtitle: "侧边栏",
                systemImage: "sidebar.left",
                keywords: ["侧栏", "sidebar"]
            ),
            CommandActionEntry(
                id: .openPreferences,
                title: "打开设置",
                subtitle: "外观与启动行为",
                systemImage: "gearshape",
                keywords: ["偏好", "设置", "preferences"]
            ),
            CommandActionEntry(
                id: .copyGeneratedUUID,
                title: "生成并复制 UUID",
                subtitle: "随机唯一标识符",
                systemImage: "barcode",
                keywords: ["uuid", "复制", "生成"]
            ),
        ]
    }

    private func runPaletteCommand(_ action: CommandActionID) {
        navigationActions.closeCommandPalette()
        switch action {
        case .toggleAppearance:
            toggleTheme()
        case .toggleSidebar:
            toggleSidebar()
        case .openPreferences:
            showPreferences()
        case .copyGeneratedUUID:
            if IndexPasteboard.copyString(UUID().uuidString.lowercased(), to: toolPasteboard) {
                toastCenter.show(ToolFeedbackCopy.copied, tone: .success)
            } else {
                toastCenter.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            }
        }
    }

    private func showPreferences() {
        NotificationCenter.default.post(name: .openXToolsPreferences, object: nil)
    }

    private func toggleTheme() {
        setTheme(themePreference.next)
    }

    private func setTheme(_ next: AppThemePreference) {
        guard next != themePreference else { return }
        defaults.set(next.preferenceValue, forKey: AppThemePreference.defaultsKey)
        scheduleUpdate()
        toastCenter.show(next.toastMessage, tone: .success)
    }

    private func toggleSidebar() {
        viewModel.toggleSidebar(reduceMotion: reduceMotion)
    }
}

@MainActor
private final class SidebarProjectionCache {
    private var query: String?
    private var favoriteIDs: [ToolID]?
    private var selectedToolID: ToolID?
    private var projection: ToolNavigationProjection?

    func projection(
        registry: ToolRegistry,
        favoriteIDs: [ToolID],
        selectedToolID: ToolID?,
        query: String
    ) -> ToolNavigationProjection {
        if let projection,
           self.query == query,
           self.favoriteIDs == favoriteIDs,
           self.selectedToolID == selectedToolID {
            return projection
        }

        let rebuilt = ToolNavigationProjection(
            registry: registry,
            favoriteIDs: favoriteIDs,
            selectedToolID: selectedToolID,
            query: query
        )
        self.query = query
        self.favoriteIDs = favoriteIDs
        self.selectedToolID = selectedToolID
        self.projection = rebuilt
        return rebuilt
    }
}

@MainActor
private final class DetailActionRoutingBox: DetailActionRouting {
    private let actions: ToolNavigationActions
    init(_ actions: ToolNavigationActions) { self.actions = actions }
    func selectTool(_ toolID: ToolID) { _ = actions.selectTool(toolID) }
    func selectCategory(_ categoryID: ToolCategoryID) { _ = actions.selectCategory(categoryID) }
    func openCommandPalette() { actions.openCommandPalette() }
}
