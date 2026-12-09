import AppKit
import Testing
@testable import XTools

@MainActor
@Suite(.serialized)
struct MainWindowControllerTests {
    @Test func windowRoutesNumberShortcutsAndHonorsAttachedSheets() async throws {
        let domain = "XTools.WindowKeys.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let clipboard = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: clipboard)
        let window = try #require(controller.window)
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        defer {
            if let panel = window.attachedSheet { window.endSheet(panel) }
            window.close()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        await Task.yield()
        func send(_ character: String, _ code: UInt16, flags: NSEvent.ModifierFlags = .command) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
            ))
            NSApp.sendEvent(event)
        }
        let groups = controller.navigation.registry.categoryGroups()
        let keyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, group) in groups.prefix(9).enumerated() {
            let first = try #require(group.tools.first)
            try send(String(index + 1), keyCodes[index])
            #expect(controller.model.selectedToolID == first.id)
        }
        let last = try #require(controller.model.selectedToolID)
        try send("1", 18, flags: [.command, .shift])
        #expect(controller.model.selectedToolID == last)
        try send("0", 29)
        #expect(controller.model.selectedToolID == nil)
        controller.model.searchText = "键盘"
        let capture = KeyCaptureNSView(frame: NSRect(x: 0, y: 0, width: 160, height: 152))
        var capturedKeys: [UInt16] = []
        capture.onEvent = { capturedKeys.append($0.keyCode) }
        window.contentView?.addSubview(capture)
        capture.setActive(true)
        try #require(window.makeFirstResponder(capture))
        try send("\u{1B}", 53, flags: [])
        #expect(capturedKeys == [53])
        #expect(window.firstResponder !== capture)
        #expect(controller.model.searchText == "键盘")
        capture.removeFromSuperview()
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 160, height: 32))
        window.contentView?.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        try #require(editor.hasMarkedText())
        try send("1", 18)
        #expect(controller.model.selectedToolID == nil)
        #expect(editor.hasMarkedText())
        editor.unmarkText()
        editor.removeFromSuperview()
        controller.model.searchText = "HTTP"
        window.makeFirstResponder(nil)
        try send("\u{1B}", 53, flags: [])
        #expect(controller.model.searchText.isEmpty)
        try send("k", 40)
        #expect(controller.model.showsCommandPalette)
        try send("0", 29)
        #expect(!controller.model.showsCommandPalette)
        NotificationCenter.default.post(name: .presentXToolsPreferences, object: window)
        try #require(window.attachedSheet is RootPreferencesSheet)
        try send("1", 18)
        #expect(controller.model.selectedToolID == nil)
    }

    @Test func windowAndToolbarUseTheSameNavigationSession() async throws {
        let domain = "XTools.MainWindowTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let clipboard = NSPasteboard.withUniqueName()
        defer {
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: clipboard)
        let window = try #require(controller.window)
        let toolbar = try #require(window.toolbar)
        controller.showWindow(nil)
        defer { if window.isVisible { window.close() } }
        #expect(window.title == "Tools")
        #expect(window.titleVisibility == .hidden)
        #expect(window.contentMinSize == NSSize(width: 960, height: 640))
        #expect(window.contentView?.bounds.size == NSSize(width: 1200, height: 800))
        window.setContentSize(NSSize(width: 740, height: 480))
        window.layoutIfNeeded()
        #expect(window.contentView?.bounds.size == NSSize(width: 960, height: 640))
        #expect(window.contentMinSize == NSSize(width: 960, height: 640))
        #expect(window.toolbarStyle == .unifiedCompact)
        #expect(controller.model === controller.navigation.viewModel)
        let sidebar = try #require(toolbar.items.compactMap { $0.view as? TitlebarButton }.first)
        #expect(sidebar.accessibilityLabel() == "隐藏侧边栏")
        #expect(sidebar.sendAction(sidebar.action, to: sidebar.target))
        #expect(controller.model.sidebarVisibility == .hidden)
        #expect(sidebar.accessibilityLabel() == "显示侧边栏")
        #expect(toolbar.items.first { $0.view === sidebar }?.label == "显示侧边栏")
        #expect(sidebar.sendAction(sidebar.action, to: sidebar.target))
        #expect(controller.model.sidebarVisibility == .visible)
        let toggle = try #require(toolbar.items.compactMap { $0.view as? CommandTriggerButton }.first)
        #expect(toggle.sendAction(toggle.action, to: toggle.target))
        #expect(controller.model.showsCommandPalette)
        #expect(toggle.alphaValue < 1)
        #expect(toggle.sendAction(toggle.action, to: toggle.target))
        #expect(!controller.model.showsCommandPalette)
        #expect(toggle.alphaValue == 1)
        let id = TextStatisticsWorkspaceModel.toolID
        try #require(controller.navigation.selectTool(id))
        let favorite = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == "window.favorite" }?.view as? NSButton)
        #expect(favorite.sendAction(favorite.action, to: favorite.target))
        #expect(controller.navigation.favorites.isFavorite(id))
        #expect(favorite.accessibilityLabel() == "取消收藏")
        #expect(toolbar.items.first { $0.view === favorite }?.label == "取消收藏")
        #expect(FavoritesStore(defaults: defaults).favoriteIDs == [id])
        controller.navigation.openDashboard()
        #expect(!toolbar.items.contains { $0.itemIdentifier.rawValue == "window.favorite" })
        var closed = false
        controller.onClose = { closed = true }
        window.close()
        #expect(closed)
    }

    @Test func applicationReopensMainWindowAndPresentsSettingsFromMenu() async throws {
        let domain = "XTools.ReopenTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let clipboard = NSPasteboard.withUniqueName()
        let application = NSApplication.shared
        let previous = (application.mainMenu, application.servicesMenu, application.windowsMenu, application.helpMenu)
        let delegate = XToolsAppDelegate()
        delegate.makeMainController = {
            MainWindowController(defaults: defaults, autosave: false, pasteboard: clipboard)
        }
        let auxiliary = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 200),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        auxiliary.isReleasedWhenClosed = false
        auxiliary.title = "Auxiliary"
        auxiliary.orderFront(nil)
        defer {
            NotificationCenter.default.removeObserver(delegate)
            PendingPreferencesPresentation.isPending = false
            if let window = delegate.mainController?.window {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                window.close()
            }
            auxiliary.close()
            (application.mainMenu, application.servicesMenu, application.windowsMenu, application.helpMenu) = previous
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        delegate.applicationWillFinishLaunching(.init(name: NSApplication.willFinishLaunchingNotification, object: application))
        delegate.applicationDidFinishLaunching(.init(name: NSApplication.didFinishLaunchingNotification, object: application))
        let menu = try #require(application.mainMenu)
        let commands = menu.items.compactMap(\.submenu).flatMap(\.items)
        let settings = try #require(commands.first { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        let toggle = try #require(commands.first { $0.keyEquivalent == "b" && $0.keyEquivalentModifierMask == .command })
        let first = try #require(delegate.mainController)
        #expect(first.window?.isVisible == true)
        let toggleAction = try #require(toggle.action)
        #expect(application.sendAction(toggleAction, to: toggle.target, from: toggle))
        #expect(first.model.sidebarVisibility == .hidden)
        first.window?.close()
        #expect(delegate.mainController == nil)
        #expect(delegate.applicationShouldHandleReopen(application, hasVisibleWindows: true))
        let reopened = try #require(delegate.mainController)
        #expect(reopened !== first && reopened.window?.isVisible == true)
        #expect(reopened.model.sidebarVisibility == .hidden)
        reopened.window?.close()
        #expect(delegate.mainController == nil)
        let settingsAction = try #require(settings.action)
        #expect(application.sendAction(settingsAction, to: settings.target, from: settings))
        let restored = try #require(delegate.mainController?.window)
        let end = ContinuousClock.now + .seconds(3)
        while restored.attachedSheet == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restored.isVisible)
        #expect(restored.attachedSheet != nil)
        #expect(!PendingPreferencesPresentation.isPending)
        #expect(auxiliary.attachedSheet == nil)
    }
}
