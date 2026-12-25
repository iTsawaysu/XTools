import AppKit

@MainActor
protocol DetailActionRouting: AnyObject, Sendable {
    func selectTool(_ toolID: ToolID)
    func selectCategory(_ categoryID: ToolCategoryID)
    func openCommandPalette()
}

final class ToolDetailHostView: ToolSurface {
    let stage: ToolPageStageController
    private let registry: ToolRegistry
    private let launchHistory: ToolLaunchHistoryStore?
    private let workspaceRepository: ToolWorkspaceRepository
    private let favorites: FavoritesStore
    private let routing: any DetailActionRouting
    private let smartPaste: SmartPasteMonitor
    private let entryHint: HubSegmentEntryHint
    private var banner: SmartPasteSuggestionView?
    private var selectedToolID: ToolID?
    private var isActive = false
    private var reduceMotion = false
    var onOpenClipboardSuggestion: (SmartPasteMonitor.Suggestion) -> Void = { _ in }
    var toastCenter: ToolToastCenter?
    var pasteboard: NSPasteboard?
    var fileInputPanelClient: FileInputPanelClient = .unavailable
    var fileOutputPanelClient: FileOutputPanelClient = .unavailable

    init(registry: ToolRegistry, launchHistory: ToolLaunchHistoryStore?,
         workspaceRepository: ToolWorkspaceRepository, favorites: FavoritesStore,
         routing: any DetailActionRouting, smartPaste: SmartPasteMonitor,
         entryHint: HubSegmentEntryHint = HubSegmentEntryHint()) {
        self.registry = registry
        self.launchHistory = launchHistory
        self.workspaceRepository = workspaceRepository
        self.favorites = favorites
        self.routing = routing
        self.smartPaste = smartPaste
        self.entryHint = entryHint
        stage = ToolPageStageController(repository: workspaceRepository)
        super.init(frame: .zero)
        fill = ToolPalette.workspaceBackground
        strokeWidth = 0
        addSubview(stage.view)
        smartPaste.onChange = { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        stage.view.frame = bounds
        if let banner, !banner.isHidden {
            let size = banner.intrinsicContentSize
            let width = min(size.width, max(0, bounds.width - 2 * ToolMetrics.Spacing.lg))
            banner.frame = NSRect(x: (bounds.width - width) / 2, y: ToolMetrics.Spacing.md, width: width, height: size.height)
        }
    }

    func suspend() {
        isActive = false
        banner?.setLive(false)
        banner?.isHidden = true
        stage.suspend()
    }

    func show(_ id: ToolID?, reduceMotion: Bool) {
        isActive = true
        selectedToolID = id
        self.reduceMotion = reduceMotion
        refresh()
    }

    private func refresh() {
        guard isActive else { return }
        let suggestion = smartPaste.suggestion
        let target = selectedToolID.flatMap { registry.tool(for: $0) }.map { ToolPageKey.tool($0.id) }
            ?? (launchHistory == nil ? .emptySelection : .dashboard)
        stage.show(target, reduceMotion: reduceMotion, make: makePage) { controller, generation in
            if let page = controller as? ToolPageController {
                page.toastCenter = toastCenter
                page.pasteboard = pasteboard
                page.fileInputPanelClient = fileInputPanelClient
                page.fileOutputPanelClient = fileOutputPanelClient
                page.reduceMotion = reduceMotion
                let changed = page.entryGeneration != generation
                page.setEntryGeneration(generation)
                if changed, generation > 0, let trace = page.traceContext { ToolPageEntryTrace.pageActivated(trace) }
            } else if let dashboard = controller.view as? DashboardContentView {
                dashboard.update(suggestion: suggestion, onOpen: onOpenClipboardSuggestion, onDismiss: smartPaste.dismiss,
                                 live: generation > 0, reduceMotion: reduceMotion)
            }
        }
        if selectedToolID != nil, let suggestion {
            let banner: SmartPasteSuggestionView
            if let existing = self.banner {
                banner = existing
            } else {
                let created = SmartPasteSuggestionView(floating: true)
                created.isHidden = true
                addSubview(created)
                self.banner = created
                banner = created
            }
            banner.update(suggestion, onOpen: { [weak self] in self?.onOpenClipboardSuggestion(suggestion) },
                          onDismiss: smartPaste.dismiss)
            if banner.isHidden && !reduceMotion {
                banner.alphaValue = 0
                banner.isHidden = false
                ToolMotion.AppKitPreset.toastEnter.animate { banner.animator().alphaValue = 1 }
            } else {
                banner.alphaValue = 1
                banner.isHidden = false
            }
            needsLayout = true
        } else if let banner {
            banner.setLive(false)
            if !banner.isHidden && !reduceMotion && window != nil {
                ToolMotion.AppKitPreset.toastExit.animate {
                    banner.animator().alphaValue = 0
                } completion: { [weak self] in
                    guard let self, self.selectedToolID == nil || self.smartPaste.suggestion == nil else { return }
                    self.banner?.isHidden = true
                }
            } else {
                banner.isHidden = true
            }
        }
    }

    private func makePage(_ key: ToolPageKey) -> NSViewController {
        switch key.payload {
        case .tool(let id):
            if let tool = registry.tool(for: id) {
                return tool.makePage(in: workspaceRepository, hint: entryHint)
            }
        case .dashboard:
            if let launchHistory {
                let dashboard = NSViewController()
                dashboard.view = DashboardContentView(store: launchHistory, registry: registry,
                                                      favorites: favorites, routing: routing)
                return dashboard
            }
        case .emptySelection: break
        }
        let empty = NSViewController()
        empty.view = EmptySelectionSurfaceView()
        return empty
    }
}

private final class EmptySelectionSurfaceView: ToolSurface {
    private let icon = LucideIconView(symbol: "wrench.and.screwdriver", size: 22, color: ToolPalette.textTertiary)
    private let title = NSTextField.toolLabel("选择一个工具", font: ToolFonts.bodyMedium())
    private let message = NSTextField.toolLabel("从侧边栏选择工具，或按 ⌘K 搜索。", font: ToolFonts.body, color: ToolPalette.textSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(icon)
        addSubview(title)
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let titleSize = title.toolFittingSize
        let messageSize = message.toolFittingSize
        let totalHeight = 22 + 8 + titleSize.height + 4 + messageSize.height
        let top = (bounds.height - totalHeight) / 2
        icon.frame = NSRect(x: bounds.midX - 11, y: top, width: 22, height: 22)
        title.frame = NSRect(x: bounds.midX - titleSize.width / 2, y: top + 30, width: titleSize.width, height: titleSize.height)
        message.frame = NSRect(x: bounds.midX - messageSize.width / 2, y: title.frame.maxY + 4, width: messageSize.width, height: messageSize.height)
    }
}
