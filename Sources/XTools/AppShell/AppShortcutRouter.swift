import AppKit

extension NSEvent {
    var isPlainEscape: Bool {
        keyCode == 53 && modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function]).isEmpty
    }
}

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
            if editor?.hasMarkedText() == true { return false }
            if viewModel.showsCommandPalette {
                viewModel.toggleCommandPalette()
                return true
            }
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
            viewModel.toggleCommandPalette()
        case "f":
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
