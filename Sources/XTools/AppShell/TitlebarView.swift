import AppKit
import Combine

/// 主窗口独占工具栏与观察，命令面板的开关只更新触发按钮。
@MainActor
final class WindowToolbarController: NSObject, NSToolbarDelegate {
    private static let sidebar = NSToolbarItem.Identifier("window.sidebar-toggle")
    private static let favorite = NSToolbarItem.Identifier("window.favorite")
    private static let command = NSToolbarItem.Identifier("window.command-palette")
    let toolbar = NSToolbar(identifier: "XTools.main")
    private let navigation: ToolNavigationActions
    private let toastCenter: ToolToastCenter
    private let sidebar = TitlebarButton(symbol: "sidebar.left", size: ToolMetrics.IconSize.large)
    private let favorite = TitlebarButton(symbol: "star", size: ToolMetrics.IconSize.medium, isFavorite: true)
    private let command = CommandTriggerButton()
    private var subscriptions = Set<AnyCancellable>()

    init(navigation: ToolNavigationActions, toastCenter: ToolToastCenter) {
        self.navigation = navigation
        self.toastCenter = toastCenter
        super.init()
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.delegate = self
        let model = navigation.viewModel
        sidebar.identifier = NSUserInterfaceItemIdentifier(Self.sidebar.rawValue)
        sidebar.setAccessibilityIdentifier(Self.sidebar.rawValue)
        sidebar.setAccessibilityHelp(SidebarTogglePresentation.accessibilityHint)
        sidebar.target = self
        sidebar.action = #selector(toggleSidebar)
        favorite.target = self
        favorite.action = #selector(toggleFavorite)
        command.target = self
        command.action = #selector(toggleCommand)
        for button in [sidebar, favorite] {
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 28),
                button.heightAnchor.constraint(equalToConstant: 28)
            ])
        }
        command.translatesAutoresizingMaskIntoConstraints = false
        let commandSize = command.intrinsicContentSize
        NSLayoutConstraint.activate([
            command.widthAnchor.constraint(equalToConstant: commandSize.width),
            command.heightAnchor.constraint(equalToConstant: commandSize.height)
        ])
        model.$sidebarVisibility.sink { [weak self] visibility in
            let presentation = visibility == .visible ? SidebarTogglePresentation.hide : .show
            self?.sidebar.updateLabel(presentation.title)
            self?.toolbar.items.first { $0.itemIdentifier == Self.sidebar }?.label = presentation.title
            self?.sidebar.toolTip = presentation.help
        }.store(in: &subscriptions)
        model.$selectedToolID.combineLatest(navigation.favorites.$favoriteIDs).sink { [weak self] selected, favorites in
            self?.updateFavorite(selected, favorites: favorites)
        }.store(in: &subscriptions)
        model.commandPalettePresentation.visibility.sink { [weak command] shown in
            command?.alphaValue = shown ? 0.4 : 1
            command?.needsDisplay = true
        }.store(in: &subscriptions)
    }

    private func updateFavorite(_ selected: ToolID?, favorites: [ToolID]) {
        let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.favorite }
        guard let selected, navigation.registry.tool(for: selected) != nil else {
            if let index { toolbar.removeItem(at: index) }
            return
        }
        let active = favorites.contains(selected)
        favorite.setSymbol(active ? "star.fill" : "star")
        favorite.contentTintColor = active ? ToolPalette.accent : ToolPalette.textSecondary
        let title = active ? "取消收藏" : "加入收藏"
        favorite.toolTip = title
        favorite.updateLabel(title)
        if let index { toolbar.items[index].label = title }
        if index == nil, let position = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.command }) {
            toolbar.insertItem(withItemIdentifier: Self.favorite, at: position)
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var items: [NSToolbarItem.Identifier] = [Self.sidebar, .flexibleSpace]
        if let selected = navigation.viewModel.selectedToolID, navigation.registry.tool(for: selected) != nil {
            items.append(Self.favorite)
        }
        items.append(Self.command)
        return items
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebar, .flexibleSpace, Self.favorite, Self.command]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.sidebar: item.view = sidebar
        case Self.favorite: item.view = favorite
        case Self.command: item.view = command
        default: return nil
        }
        item.label = item.view?.accessibilityLabel() ?? ""
        item.isNavigational = id == Self.sidebar
        item.autovalidates = false
        if #available(macOS 26, *) { item.isBordered = false }
        return item
    }

    @objc private func toggleSidebar() {
        navigation.viewModel.toggleSidebar(reduceMotion: ToolMotion.systemReduceMotionEnabled)
    }

    @objc private func toggleFavorite() {
        guard let selected = navigation.viewModel.selectedToolID,
              let added = navigation.toggleFavorite(selected) else { return }
        toastCenter.show(added ? "已加入收藏" : "已取消收藏", tone: .success)
    }

    @objc private func toggleCommand() { navigation.viewModel.toggleCommandPalette() }
}
