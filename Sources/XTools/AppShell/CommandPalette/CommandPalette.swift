import AppKit

struct CommandPaletteCallbacks {
    let selectTool: (ToolID, String?) -> Void
    let runCommand: (CommandActionID) -> Void
    let requestFocus: () -> Void
    let dismiss: () -> Void
}

final class CommandPaletteView: ToolSurface {
    private enum Metrics {
        static let width: CGFloat = 560
        static let listHeight: CGFloat = 420
        static let pageStepFallback = 8
    }

    let presentation: CommandPalettePresentationModel
    let contentLifecycle: CommandPaletteContentLifecycle
    let sessionModel: CommandPaletteSessionModel
    private(set) var callbacks: CommandPaletteCallbacks
    private var actions: [CommandActionEntry]
    private let field = CommandPaletteTextField()
    private let scroll = PaletteScrollView()
    private let document = ToolSurface()
    private let hints = CommandPaletteHintsBar()
    private var views: [String: NSView] = [:]
    private var sectionLabelCache: [String: (title: String, count: Int?)] = [:]
    private weak var selectedRow: CommandPaletteRow?
    private var keyboardDriven = false
    private var renderedSession: Int?
    private lazy var clear = ToolActionButton("清除搜索", symbol: "xmark.circle.fill", style: .icon) { [weak self] in
        self?.clearSearch()
    }

    var session: Int { sessionModel.session }
    var isLive: Bool { presentation.shows && presentation.session == session && renderedSession == session }

    init(
        presentation: CommandPalettePresentationModel, registry: ToolRegistry, actions: [CommandActionEntry],
        usage: any PaletteUsageScoring, callbacks: CommandPaletteCallbacks
    ) {
        self.presentation = presentation
        self.actions = actions
        self.callbacks = callbacks
        sessionModel = CommandPaletteSessionModel(
            registry: registry, actions: actions, session: presentation.session, usage: usage
        )
        contentLifecycle = CommandPaletteContentLifecycle(
            session: presentation.session, actions: actions, presentation: presentation
        )
        super.init(frame: NSRect(x: 0, y: 0, width: Metrics.width, height: 501))
        wantsLayer = true
        fill = ToolPalette.popoverBackground
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.modal
        let shadow = NSShadow()
        shadow.shadowColor = ToolPalette.subtleShadow
        shadow.shadowBlurRadius = ToolTheme.Shadow.modal.radius
        shadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.modal.y)
        self.shadow = shadow
        setAccessibilityIdentifier("command-palette.panel")
        setAccessibilityRole(.group)
        setAccessibilityLabel("跳转工具")

        let icon = LucideIconView(symbol: "magnifyingglass", size: ToolMetrics.IconSize.large, color: ToolPalette.textSecondary)
        icon.frame = NSRect(x: 14, y: 16, width: 16, height: 16)
        icon.setAccessibilityElement(false)
        addSubview(icon)
        contentLifecycle.attachSessionModel(sessionModel)
        presentation.installLifecycle(contentLifecycle)
        field.frame = NSRect(x: 39, y: 12, width: 483, height: 24)
        field.connect(to: self)
        addSubview(field)
        clear.frame = NSRect(x: 526.5, y: 12, width: 24, height: 24)
        clear.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.medium, weight: .regular)
        clear.contentTintColor = ToolPalette.textSecondary
        clear.setAccessibilityIdentifier("command-palette.search.clear")
        addSubview(clear)

        scroll.frame = NSRect(x: 0, y: 48, width: bounds.width, height: Metrics.listHeight)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.documentView = document
        scroll.installIndicator()
        addSubview(scroll)
        hints.frame = NSRect(x: 0, y: scroll.frame.maxY, width: bounds.width, height: 32.5)
        hints.setAccessibilityElement(true)
        hints.setAccessibilityRole(.staticText)
        addSubview(hints)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(actions: [CommandActionEntry], callbacks: CommandPaletteCallbacks) {
        self.callbacks = callbacks
        let actionsChanged = self.actions != actions
        self.actions = actions
        contentLifecycle.updateActions(actions)
        guard presentation.shows else { return }
        CommandPaletteTrace.count(.paletteBody, session: presentation.session)
        contentLifecycle.prepareSessionIfNeeded(session: presentation.session)
        if actionsChanged { sessionModel.replaceActions(actions) }
        let entering = renderedSession != session
        if entering || actionsChanged {
            renderedSession = session
            keyboardDriven = false
            reloadRows()
            if let request = contentLifecycle.sessionRevealRequest, request.session == session {
                contentLifecycle.revealRegistry.revealImmediately(request: request)
            }
        }
        field.refreshFocus()
        if entering { field.window?.makeFirstResponder(field) }
    }

    func tearDown() {
        renderedSession = nil
        presentation.removeLifecycle(contentLifecycle)
        contentLifecycle.tearDown()
        contentLifecycle.detachSearchField(field)
        for row in views.values.compactMap({ $0 as? CommandPaletteRow }) {
            row.reveal.unregister()
        }
    }

    func updateQuery(_ query: String) {
        guard isLive, sessionModel.setQuery(query) else { return }
        CommandPaletteTrace.count(.paletteBody, session: session)
        reloadRows()
        revealActive(for: .queryReset)
    }

    @objc private func clearSearch() {
        guard isLive else { return }
        AppKitSearchFieldLifecycle.replaceText(in: field, with: "")
        updateQuery("")
        callbacks.requestFocus()
    }

    private func reloadRows() {
        let snapshot = sessionModel.snapshot
        clear.isHidden = sessionModel.query.isEmpty
        var ordered: [NSView] = []
        var next: [String: NSView] = [:]
        let width = scroll.contentSize.width
        var y: CGFloat = 10
        for item in snapshot.rows {
            let view: NSView
            switch item {
            case .sectionTitle(let title):
                let label = views[item.id] as? NSTextField ?? NSTextField.toolLabel(
                    "", font: ToolFonts.groupHeader, color: ToolPalette.textTertiary
                )
                if sectionLabelCache[item.id]?.title != title {
                    label.stringValue = title
                    sectionLabelCache[item.id] = (title, nil)
                }
                label.frame = NSRect(x: 15, y: y + 11, width: width - 30, height: 16)
                y += 30
                view = label
            case .empty:
                let empty = views[item.id] ?? makeEmptyState()
                empty.frame = NSRect(x: 0, y: y, width: width, height: Metrics.listHeight)
                y += Metrics.listHeight + 2
                view = empty
            case .tool, .command:
                let row = views[item.id] as? CommandPaletteRow ?? CommandPaletteRow(item, palette: self)
                row.frame = NSRect(x: 9, y: y, width: width - 18, height: 38)
                row.configure(item, in: snapshot)
                y += 38
                view = row
            }
            ordered.append(view)
            next[item.id] = view
        }
        for (id, view) in views where next[id] == nil {
            sectionLabelCache.removeValue(forKey: id)
            if let row = view as? CommandPaletteRow {
                row.reveal.unregister()
                CommandPaletteTrace.count(.revealDismantle, session: session)
            }
        }
        views = next
        document.frame.size = NSSize(width: width, height: max(y + 4, Metrics.listHeight))
        if document.subviews != ordered { document.subviews = ordered }
        scroll.refreshIndicator()
        updateSelection()
    }

    private func makeEmptyState() -> NSView {
        let group = ToolSurface()
        let label = NSTextField.toolLabel("没有匹配的工具或命令", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 190, width: Metrics.width, height: 16)
        group.addSubview(label)
        let button = ToolActionButton("清除搜索", style: .quiet) { [weak self] in
            self?.clearSearch()
        }
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: (Metrics.width - size.width) / 2, y: 214, width: size.width, height: size.height)
        button.setAccessibilityIdentifier("command-palette.empty.clear")
        group.addSubview(button)
        return group
    }

    private func updateSelection() {
        let item = sessionModel.navigationState.activeRow(in: sessionModel.snapshot)
        let row = item.flatMap { views[$0.id] as? CommandPaletteRow }
        if selectedRow !== row { selectedRow?.select(false, keyboard: false) }
        row?.select(true, keyboard: keyboardDriven)
        selectedRow = row
        hints.returnLabel = item?.commandID != nil ? "执行" : "跳转"
    }

    func moveActive(by delta: Int) {
        guard isLive else { return }
        keyboardDriven = true
        let snapshot = sessionModel.snapshot
        let previous = sessionModel.navigationState.activeRowID(in: snapshot)
        let registry = contentLifecycle.revealRegistry
        let decision = sessionModel.navigationState.keyboardMoveDecision(
            by: delta, in: snapshot,
            visibleHandoffIndex: registry.visibleEdgeSelectableIndex(direction: delta),
            isCurrentActiveVisible: previous.map(registry.isVisible(itemID:)) ?? false,
            hasPendingKeyboardRevealForCurrentActive: previous.map(registry.hasLatestPendingKeyboardReveal(itemID:)) ?? false,
            allowsVisibleHandoff: registry.hasManualScrollAfterLatestKeyboardReveal()
        )
        switch decision {
        case .move(let index), .alignToVisibleSelectableIndex(let index):
            sessionModel.navigationState.setActiveSelectableIndex(index, in: snapshot)
        case .revealCurrent:
            revealActive(for: .keyboard(delta: delta))
        case .none:
            break
        }
        updateSelection()
        if sessionModel.navigationState.activeRowID(in: snapshot) != previous {
            revealActive(for: .keyboard(delta: delta))
        }
    }

    func moveActiveToBoundary(delta: Int, targetIndex: Int) {
        guard isLive else { return }
        let snapshot = sessionModel.snapshot
        guard let target = CommandPaletteSearch.activationIndex(
            highlight: targetIndex, count: snapshot.selectableCount
        ) else { return }
        keyboardDriven = true
        sessionModel.navigationState.setActiveSelectableIndex(target, in: snapshot)
        updateSelection()
        revealActive(for: .keyboard(delta: delta))
    }

    func moveActiveByPage(delta: Int) {
        guard isLive, let current = sessionModel.navigationState.activeSelectableIndex(in: sessionModel.snapshot) else {
            return
        }
        let step = max(1, contentLifecycle.revealRegistry.visibleSelectableCount() ?? Metrics.pageStepFallback)
        moveActiveToBoundary(delta: delta, targetIndex: current + delta * step)
    }

    func setActiveItem(_ item: CommandPaletteRowProjection) {
        guard isLive else { return }
        let snapshot = sessionModel.snapshot
        let changed = item.id != sessionModel.navigationState.activeRowID(in: snapshot)
        guard changed || keyboardDriven else { return }
        keyboardDriven = false
        if changed { sessionModel.navigationState.setActiveRow(item, in: snapshot) }
        updateSelection()
    }

    func activateActive() {
        guard isLive, let item = sessionModel.navigationState.activeRow(in: sessionModel.snapshot) else { return }
        activate(item)
    }

    func activate(_ item: CommandPaletteRowProjection) {
        guard isLive else { return }
        if let commandID = item.commandID {
            callbacks.runCommand(commandID)
        } else if let toolID = item.toolID {
            callbacks.selectTool(toolID, sessionModel.snapshot.deepLinkSegment(for: item))
        }
    }

    private func revealActive(for source: CommandPaletteActiveChangeSource) {
        guard let request = contentLifecycle.makeRevealRequest(
            source: source, snapshot: sessionModel.snapshot, session: session
        ) else { return }
        contentLifecycle.revealRegistry.revealImmediately(request: request)
    }
}

private final class PaletteScrollView: NSScrollView {
    private let indicator = SidebarScrollIndicatorView()

    func installIndicator() {
        indicator.frame = bounds
        indicator.autoresizingMask = [.width, .height]
        addSubview(indicator, positioned: .above, relativeTo: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(willStartScroll),
            name: NSScrollView.willStartLiveScrollNotification, object: self
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(didEndScroll),
            name: NSScrollView.didEndLiveScrollNotification, object: self
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func refreshIndicator() {
        indicator.refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            indicator.updateColors()
        }
    }

    override func layout() {
        super.layout()
        indicator.frame = bounds
        indicator.refresh()
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        indicator.refresh()
    }

    @objc private func willStartScroll() { indicator.noteLiveScrollStarted() }
    @objc private func didEndScroll() { indicator.noteLiveScrollEnded() }
}
