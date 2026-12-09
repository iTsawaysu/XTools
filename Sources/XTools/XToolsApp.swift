import AppKit
import XToolsCore

extension Notification.Name {
    static let openXToolsPreferences = Notification.Name("XTools.openXToolsPreferences")
    static let presentXToolsPreferences = Notification.Name("XTools.presentXToolsPreferences")
}

/// 关闭窗口后从菜单打开设置时，AppDelegate 会先创建主窗口；若 RootView
/// 尚未安装，通知会丢失。RootView 首次出现时消费这个标记并打开设置。
@MainActor
enum PendingPreferencesPresentation {
    static var isPending = false
}

@MainActor
enum AppKitUndoCommandRouter {
    enum Action {
        case undo
        case redo

        var managerSelector: Selector {
            switch self {
            case .undo:
                return #selector(UndoManager.undo)
            case .redo:
                return #selector(UndoManager.redo)
            }
        }

        var responderSelector: Selector {
            switch self {
            case .undo:
                return Selector(("undo:"))
            case .redo:
                return Selector(("redo:"))
            }
        }
    }

    @discardableResult
    static func perform(
        _ action: Action,
        in window: NSWindow? = nil,
        application: NSApplication = .shared
    ) -> Bool {
        let activeWindow = window ?? application.keyWindow ?? application.mainWindow
        if let manager = activeTextEditor(in: activeWindow)?.undoManager {
            return application.sendAction(action.managerSelector, to: manager, from: nil)
        }

        return application.sendAction(action.responderSelector, to: nil, from: nil)
    }

    private static func activeTextEditor(in window: NSWindow?) -> NSTextView? {
        if let textView = window?.firstResponder as? NSTextView {
            return textView
        }
        if let textField = window?.firstResponder as? NSTextField {
            return textField.currentEditor() as? NSTextView
        }
        return nil
    }
}

@MainActor
final class XToolsAppDelegate: NSObject, NSApplicationDelegate {
    private let menu = ApplicationMenu()
    private(set) var mainController: MainWindowController?
    /// Tests can intercept window creation without presenting a production session.
    var openWindowFallback: (() -> Void)?
    var makeMainController: () -> MainWindowController = { MainWindowController() }
    var windowProvider: (() -> [NSWindow])?

    private func requestMainWindow() {
        if let openWindowFallback {
            openWindowFallback()
            return
        }
        if let mainController {
            mainController.showWindow(nil)
            return
        }
        let controller = makeMainController()
        mainController = controller
        menu.mainController = controller
        controller.onClose = { [weak self] in
            self?.menu.mainController = nil
            self?.mainController = nil
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let application = notification.object as? NSApplication { menu.install(in: application) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenPreferences),
            name: .openXToolsPreferences,
            object: nil
        )
        if let application = notification.object as? NSApplication {
            requestMainWindow()
            application.activate()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || mainController == nil {
            if !showMainWindow() {
                requestMainWindow()
            }
            sender.activate()
        }
        return true
    }

    @objc private func handleOpenPreferences(_ notification: Notification) {
        presentPreferences()
    }

    /// 设置菜单在窗口关闭后仍然可用：先恢复主窗口，再让 RootView 呈现 sheet。
    private func presentPreferences() {
        if showMainWindow() {
            PendingPreferencesPresentation.isPending = false
            NotificationCenter.default.post(name: .presentXToolsPreferences, object: nil)
            return
        }

        PendingPreferencesPresentation.isPending = true
        requestMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showMainWindow() -> Bool {
        // 关于、帮助等窗口不承载工作区，不能代替已关闭的主窗口。
        let candidate = mainController?.window ?? windowProvider?().first { !($0 is NSPanel) && $0.title == "Tools" }
        guard let window = candidate else { return false }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}

@main
@MainActor
enum XToolsApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = XToolsAppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        // Provide a snappy 400ms tooltip delay (default 1.5s is too slow).
        // This avoids instant-hover misfire while feeling much faster.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 400])

        // One-shot domain migration must run before RootView / stores read
        // UserDefaults.standard under the new bundle id.
        LegacyPreferencesMigrator.migrateFromLegacyDomainIfNeeded()

        // Pinyin search needs the ICU Han→Latin engine; constructing it costs
        // ~45ms once per process, so warm it off the main thread instead of
        // paying inside the first palette/sidebar query.
        ToolSearchEngine.prewarmTransliterationEngine()

        // The initial tool reads the catalog synchronously if Emoji is restored.
        let initialTool = RootViewModel.startupSelection(preferences: ToolPreferenceStore()).toolID
        EmojiCatalog.prewarmCatalog(priority: initialTool == EmojiToolWorkspaceModel.key.toolID
            ? .userInitiated : .utility)

        // NSApplication.delegate 是弱引用，必须覆盖整个事件循环。
        withExtendedLifetime(delegate) { application.run() }
    }
}
