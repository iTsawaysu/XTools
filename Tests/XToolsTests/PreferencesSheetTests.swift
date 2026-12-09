import AppKit
import Testing
@testable import XTools

@MainActor
@Suite(.serialized)
struct PreferencesSheetTests {
    private func button(_ name: String, in panel: NSPanel) throws -> NSButton {
        func find(_ view: NSView) -> NSButton? {
            if let control = view as? NSButton, control.title == name || control.accessibilityLabel() == name {
                return control
            }
            for child in view.subviews {
                if let button = find(child) { return button }
            }
            return nil
        }
        let content = try #require(panel.contentView)
        return try #require(find(content))
    }

    private func waitForSheetToClose(in window: NSWindow) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while window.attachedSheet != nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(window.attachedSheet == nil)
    }

    @Test func nativeSettingsUseTheOwningWindowAndPersistPreferences() async throws {
        let domain = "XTools.PreferencesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set("light", forKey: "dt.theme")
        let clipboard = NSPasteboard.withUniqueName()
        let controller = MainWindowController(defaults: defaults, autosave: false, pasteboard: clipboard)
        let window = try #require(controller.window)
        controller.showWindow(nil)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let request = { NotificationCenter.default.post(name: .presentXToolsPreferences, object: window) }
        controller.model.togglePaletteWithMotion()
        request()
        let panel = try #require(window.attachedSheet as? RootPreferencesSheet)
        #expect(!controller.model.showsCommandPalette)
        #expect(panel.contentView?.bounds.size == NSSize(width: 440, height: 280))
        #expect(panel.appearance?.name == .aqua)
        request()
        #expect(window.sheets.count == 1)
        #expect(window.attachedSheet === panel)
        let light = try button("浅色", in: panel)
        let dark = try button("深色", in: panel)
        let system = try button("跟随系统", in: panel)
        #expect(light.state == .on && dark.state == .off && system.state == .off)
        #expect(dark.sendAction(dark.action, to: dark.target))
        #expect(light.state == .off && dark.state == .on && system.state == .off)
        #expect(panel.appearance?.name == .darkAqua)
        #expect(window.appearance?.name == .darkAqua)
        #expect(defaults.string(forKey: "dt.theme") == "dark")
        let resume = try button("启动时继续上次工具", in: panel)
        #expect(resume.state == .off)
        resume.state = .on
        #expect(resume.sendAction(resume.action, to: resume.target))
        #expect(controller.model.autoResumeLastTool)
        #expect(defaults.bool(forKey: "tools.shell.autoResumeLastTool.v1"))
        let done = try button("完成", in: panel)
        #expect(done.keyEquivalent == "\r")
        #expect(panel.defaultButtonCell === done.cell)
        #expect(done.sendAction(done.action, to: done.target))
        try await waitForSheetToClose(in: window)
        request()
        let next = try #require(window.attachedSheet as? RootPreferencesSheet)
        #expect(next !== panel)
        #expect(next.appearance?.name == .darkAqua)
        let restored = try button("启动时继续上次工具", in: next)
        #expect(restored.state == .on)
        controller.model.autoResumeLastTool = false
        #expect(restored.state == .off)
        let restore = try button("跟随系统", in: next)
        #expect(restore.sendAction(restore.action, to: restore.target))
        #expect(next.appearance == nil && window.appearance == nil)
        #expect(defaults.string(forKey: "dt.theme") == "system")
        defaults.set("light", forKey: "dt.theme")
        let deadline = ContinuousClock.now + .seconds(3)
        while next.appearance?.name != .aqua || window.appearance?.name != .aqua {
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(next.appearance?.name == .aqua && window.appearance?.name == .aqua)
        let changed = try button("浅色", in: next)
        #expect(changed.state == .on && restore.state == .off)
        next.cancelOperation(nil)
        try await waitForSheetToClose(in: window)
        request()
        let final = try #require(window.attachedSheet as? RootPreferencesSheet)
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: final.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ))
        final.sendEvent(escape)
        try await waitForSheetToClose(in: window)
        #expect(window.isVisible)
    }
}
