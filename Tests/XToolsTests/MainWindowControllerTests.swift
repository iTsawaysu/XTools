import AppKit
import UniformTypeIdentifiers
import Testing
@testable import XTools

@MainActor
@Suite(.serialized)
struct MainWindowControllerTests {
    @Test func everyToolMountsInsideTheNativeWindowAndReleasesItsPredecessor() async throws {
        let domain = "XTools.NativeWindow.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: board)
        let window = try #require(controller.window)
        let root = try #require(window.contentView as? RootView)
        controller.showWindow(nil)
        defer {
            window.close()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let tools = ToolRegistry.default.categoryGroups().flatMap(\.tools)
        try #require(tools.count == 33)
        var previous: ToolPageController?
        var times: [Double] = []
        for size in [NSSize(width: 960, height: 640), NSSize(width: 1200, height: 800)] {
            window.setContentSize(size)
            window.layoutIfNeeded()
            let sidebar = try #require(root.subviews.compactMap { $0 as? SidebarView }.first)
            #expect(sidebar.frame.width == 220)
            #expect(root.detail.frame.minX == sidebar.frame.maxX)
            #expect(root.detail.frame.maxX == root.bounds.width)
            #expect(root.detail.frame == root.convert(window.contentLayoutRect, from: nil)
                .intersection(NSRect(x: 220, y: 0, width: size.width - 220, height: size.height)))
            for tool in tools {
                let start = ContinuousClock.now
                try #require(controller.navigation.selectTool(tool.id))
                let stage = root.detail.stage
                let key = ToolPageKey.tool(tool.id)
                try await waitUntil(timeout: .seconds(5), interval: .milliseconds(1)) {
                    (stage.controller(for: key) as? ToolPageController)?.entryGeneration ?? 0 > 0
                }
                window.layoutIfNeeded()
                let elapsed = start.duration(to: .now).components
                times.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
                let current = try #require(stage.controller(for: key) as? ToolPageController)
                let page = try #require(current.view as? ToolPageView)
                #expect(page.accessibilityLabel() == tool.title)
                #expect(page.window === window && page.isLive)
                #expect(page.bounds.size == root.detail.bounds.size)
                #expect(!page.isHiddenOrHasHiddenAncestor)
                #expect(current.pasteboard === board && current.toastCenter != nil)
                if let previous { #expect(previous.entryGeneration == 0) }
                #expect(stage.children.count <= 4)
                previous = current
            }
        }
        times.sort()
        print("Native window, selection to active layout (ms), n=\(times.count), p50=\(times[32]), p95=\(times[62])")
    }

    @Test func nativePageCanCancelRealOpenAndSaveSheets() async throws {
        let domain = "XTools.NativePanel.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: board)
        let window = try #require(controller.window)
        let root = try #require(window.contentView as? RootView)
        controller.showWindow(nil)
        defer {
            window.close()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let key = ToolPageKey.tool(Base64FileWorkflowSession.toolID)
        try #require(controller.navigation.selectTool(Base64FileWorkflowSession.toolID))
        try await waitUntil(timeout: .seconds(5)) { root.detail.stage.controller(for: key) != nil }
        let page = try #require(root.detail.stage.controller(for: key) as? ToolPageController)
        for saving in [false, true] {
            var finished = false
            let task = Task { @MainActor () throws -> URL? in
                defer { finished = true }
                if saving {
                    return try await page.fileOutputPanelClient.selectFile(
                        .init(defaultFilename: "xtools-fixture.txt", allowedContentTypes: [.plainText])
                    )
                }
                return try await page.fileInputPanelClient.selectFile(.init(allowedContentTypes: [.plainText]))
            }
            defer {
                task.cancel()
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
            }
            try await waitUntil(timeout: .seconds(10)) { window.attachedSheet != nil }
            let sheet = try #require(window.attachedSheet as? NSSavePanel)
            #expect((sheet is NSOpenPanel) == !saving)
            try cancelPanel(sheet)
            try await waitUntil(timeout: .seconds(10)) { window.attachedSheet == nil && finished }
            let result = try await task.value
            #expect(result == nil)
        }
    }

    // AppKit 在取消面板时可能停止当前事件循环。让取消动作在自己的循环中完成，
    // 防止 Swift Testing 主循环在核对结果和打开下一个面板前结束。
    private func cancelPanel(_ sheet: NSSavePanel) throws {
        var cancelled = false
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                sheet.cancel(nil)
                cancelled = true
            }
        }
        let deadline = Date(timeIntervalSinceNow: 5)
        while !cancelled && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: deadline)
        }
        try #require(cancelled)
    }

    @Test func paletteIsolatesToolShortcutsAndClosesOnCategoryJump() async throws {
        let domain = "XTools.PaletteKeys.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: board)
        let window = try #require(controller.window)
        let root = try #require(window.contentView as? RootView)
        controller.showWindow(nil)
        defer {
            window.close()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            for child in view.subviews {
                if let match = find(type, in: child) { return match }
            }
            return nil
        }
        func command(_ key: String, _ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            ))
        }
        try #require(controller.navigation.selectTool("formatter"))
        try await waitUntil { find(IndexFormatWorkbench.self, in: root) != nil }
        let bench = try #require(find(IndexFormatWorkbench.self, in: root))
        let editor = bench.editor.textView
        editor.insertText(#"{"x":1}"#, replacementRange: NSRange(location: 0, length: 0))
        let format = try #require(bench.subviews.compactMap { $0 as? ToolActionButton }.first { $0.title == "格式化" })
        try await waitUntil { format.isEnabled }
        controller.model.openCommandPalette()
        try await waitUntil {
            guard let field = find(CommandPaletteTextField.self, in: root) else { return false }
            return field.currentEditor() != nil && field.currentEditor() === window.firstResponder
        }
        let search = try #require(find(CommandPaletteTextField.self, in: root))
        let page = try #require(root.detail.stage.controller(for: .tool("formatter")) as? ToolPageController)
        page.requestFocus()
        await page.focusRequest?.value
        #expect(search.currentEditor() != nil && search.currentEditor() === window.firstResponder)
        let shortcut = try command("\r", 36)
        #expect(!window.performKeyEquivalent(with: shortcut))
        #expect(controller.model.showsCommandPalette)
        NSApp.sendEvent(try command("2", 19))
        #expect(controller.model.selectedToolID == controller.navigation.registry.categoryGroups()[1].tools.first?.id)
        #expect(!controller.model.showsCommandPalette)
    }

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

    @Test(arguments: [false, true])
    func applicationReopensMainWindowAndPresentsSettingsFromMenu(resume: Bool) async throws {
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
        #expect(!first.model.autoResumeLastTool)
        if resume { first.model.autoResumeLastTool = true }
        let tool: ToolID = "jwt-parser"
        try #require(first.navigation.selectTool(tool))
        let originalRoot = try #require(first.window?.contentView as? RootView)
        try await waitUntil {
            (originalRoot.detail.stage.controller(for: .tool(tool)) as? ToolPageController)?.entryGeneration ?? 0 > 0
        }
        let toggleAction = try #require(toggle.action)
        #expect(application.sendAction(toggleAction, to: toggle.target, from: toggle))
        #expect(first.model.sidebarVisibility == .hidden)
        first.window?.close()
        #expect(delegate.mainController == nil)
        #expect(delegate.applicationShouldHandleReopen(application, hasVisibleWindows: true))
        let reopened = try #require(delegate.mainController)
        #expect(reopened !== first && reopened.window?.isVisible == true)
        #expect(reopened.model.sidebarVisibility == .hidden)
        #expect(reopened.model.autoResumeLastTool == resume)
        #expect(reopened.model.selectedToolID == (resume ? tool : nil))
        let root = try #require(reopened.window?.contentView as? RootView)
        let expected: ToolPageKey = resume ? .tool(tool) : .dashboard
        let visible = try #require(root.detail.stage.controller(for: expected)?.view)
        #expect(visible.window === reopened.window && !visible.isHiddenOrHasHiddenAncestor)
        if resume {
            #expect((visible as? ToolPageView)?.isLive == true)
        } else {
            #expect(visible is DashboardContentView)
        }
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
