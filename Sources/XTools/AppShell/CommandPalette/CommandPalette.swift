import AppKit

struct CommandPaletteCallbacks {
    let selectTool: (ToolID, String?) -> Void
    let runCommand: (CommandActionID) -> Void
    let requestFocus: () -> Void
    let dismiss: () -> Void
}

/// 首次打开时创建。后续会话只替换数据，复用编辑器、滚动容器和仍在列表内的行。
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
    private let scroll = NSScrollView()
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
        stroke = ToolPalette.strongBorder
        radius = ToolMetrics.CornerRadius.modal
        let shadow = NSShadow()
        shadow.shadowColor = ToolPalette.subtleShadow
        shadow.shadowBlurRadius = ToolTheme.Shadow.modal.radius
        shadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.modal.y)
        self.shadow = shadow
        setAccessibilityIdentifier("command-palette.panel")
        setAccessibilityRole(.group)
        setAccessibilityLabel("跳转工具")

        let icon = NSImageView(frame: NSRect(x: 14, y: 16, width: 16, height: 16))
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.medium, weight: .medium)
        icon.contentTintColor = ToolPalette.textSecondary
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
        let divider = ToolSurface(frame: NSRect(x: 0, y: 48, width: bounds.width, height: 0.5))
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        divider.setAccessibilityElement(false)
        addSubview(divider)

        scroll.frame = NSRect(x: 0, y: 48.5, width: bounds.width, height: Metrics.listHeight)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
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
        // 重开时字段已在窗口里。等新行和按键交接都就绪，再允许立即输入并回车。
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
        var y: CGFloat = 4
        for item in snapshot.rows {
            let view: NSView
            switch item {
            case .sectionTitle(let title):
                let label = views[item.id] as? NSTextField ?? NSTextField.toolLabel(
                    "", font: ToolFonts.groupHeader, color: ToolPalette.textTertiary
                )
                let count = snapshot.sectionCountsByTitle[title]
                if sectionLabelCache[item.id]?.title != title || sectionLabelCache[item.id]?.count != count {
                    let value = NSMutableAttributedString(string: title, attributes: [.font: ToolFonts.groupHeader])
                    if let count {
                        value.append(NSAttributedString(string: "  " + count.formatted(), attributes: [.font: ToolFonts.caption()]))
                    }
                    label.attributedStringValue = value
                    sectionLabelCache[item.id] = (title, count)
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
        updateSelection()
    }

    private func makeEmptyState() -> NSView {
        let group = ToolSurface()
        let label = NSTextField.toolLabel("没有匹配的工具或命令", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 190, width: Metrics.width, height: 16)
        group.addSubview(label)
        let button = NSButton(title: "清除搜索", target: self, action: #selector(clearSearch))
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .font: ToolFonts.caption(), .foregroundColor: ToolPalette.accentHover
        ])
        button.frame = NSRect(x: Metrics.width / 2 - 40, y: 214, width: 80, height: 20)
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
