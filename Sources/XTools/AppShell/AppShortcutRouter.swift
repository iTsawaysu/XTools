import AppKit

extension NSEvent {
    var isPlainEscape: Bool {
        keyCode == 53 && modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function]).isEmpty
    }
}

/// Global keyboard shortcuts that must work even while a text field owns the
/// field editor. `NSTextView` consumes some command-key combinations (⌘K is
/// "delete to end of paragraph" in the standard key bindings), so a menu key
/// equivalent alone can silently lose the shortcut while the user is typing.
/// A local monitor sees the event before AppKit dispatches it and keeps the
/// editor's own find bar reachable for ⌘F.
@MainActor
final class AppShortcutRouter {
    private weak var viewModel: RootViewModel?
    private weak var window: NSWindow?
    private var monitor: Any?
    private var navigation: ToolNavigationActions?

    func install(viewModel: RootViewModel, window: NSWindow, navigation: ToolNavigationActions? = nil) {
        self.navigation = navigation
        self.viewModel = viewModel
        self.window = window
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        window = nil
        navigation = nil
        viewModel = nil
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard let viewModel,
              let window,
              (event.window ?? NSApp.keyWindow) === window,
              window.attachedSheet == nil,
              NSApp.modalWindow == nil else { return false }
        let editor = window.firstResponder as? NSTextView
        if event.isPlainEscape {
            // 组合输入与编辑器自己的查找栏优先使用 Escape。
            if editor?.hasMarkedText() == true { return false }
            if viewModel.showsCommandPalette {
                viewModel.togglePaletteWithMotion()
                return true
            }
            // 键盘事件工具需要记录首次 Escape 并停止监听。
            guard !viewModel.searchText.isEmpty, !(window.firstResponder is KeyCaptureNSView) else { return false }
            if let editor, !AppKitSearchFieldCoordinator.isEditingSidebarSearch(editor) { return false }
            viewModel.searchText = ""
            return true
        }
        guard flags == .command else {
            guard viewModel.commandPalettePresentation.isWaitingForOpeningKeys else { return false }
            return viewModel.commandPalettePresentation.bufferOpeningKey(event)
        }
        guard let characters = event.charactersIgnoringModifiers?.lowercased() else { return false }

        switch characters {
        case "k":
            viewModel.togglePaletteWithMotion()
        case "f":
            // An editor with its native find bar keeps ⌘F for incremental
            // search; the Edit menu routes it there.
            if !viewModel.showsCommandPalette, editor?.usesFindBar == true {
                return false
            }
            viewModel.focusSearch()
        default:
            guard let navigation, characters.utf8.count == 1, let number = Int(characters),
                  editor?.hasMarkedText() != true else { return false }
            if number == 0 {
                navigation.openDashboard()
                return true
            }
            return navigation.selectCategory(at: number - 1)
        }
        return true
    }
}
