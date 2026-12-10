@testable import XTools
import AppKit
import Testing

struct WindowAppearanceOwnerTests {
    @MainActor
    @Test func systemAppearanceSourceMapsNativeAppearanceAndCanBeInjected() {
        let source = SystemAppearanceSource()
        guard let darkAppearance = NSAppearance(named: .darkAqua),
              let lightAppearance = NSAppearance(named: .aqua) else {
            Issue.record("Unable to create standard NSAppearance values")
            return
        }

        source.refresh(using: darkAppearance)
        #expect(source.colorScheme == .dark)
        source.refresh(using: lightAppearance)
        #expect(source.colorScheme == .light)
        #expect(SystemAppearanceSource.resolvedColorScheme(
            preference: .system,
            systemColorScheme: source.colorScheme
        ) == .light)
        #expect(SystemAppearanceSource.resolvedColorScheme(
            preference: .light,
            systemColorScheme: .dark
        ) == .light)
        #expect(SystemAppearanceSource.resolvedColorScheme(
            preference: .dark,
            systemColorScheme: .light
        ) == .dark)
    }

    @MainActor
    @Test func systemAppearanceSourceRefreshesFromApplicationKVO() async {
        let source = SystemAppearanceSource()
        let previousAppearance = NSApp.appearance
        defer { NSApp.appearance = previousAppearance }

        let targetName: NSAppearance.Name = source.colorScheme == .dark ? .aqua : .darkAqua
        let expected: ToolColorScheme = targetName == .darkAqua ? .dark : .light
        NSApp.appearance = NSAppearance(named: targetName)
        await Self.wait(until: { source.colorScheme == expected })
        #expect(source.colorScheme == expected)
    }

    @MainActor
    @Test func contentFollowsSystemAndKeepsFixedPreference() async {
        let window = Self.window()
        let initial = NSApp.appearance
        defer { NSApp.appearance = initial; window.contentView = nil }
        NSApp.appearance = NSAppearance(named: .aqua)
        let owner = WindowAppearanceOwnerView(preference: .dark)
        let content = NSView()
        content.addSubview(owner)
        window.contentView = content
        func currentScheme() -> NSAppearance.Name? {
            content.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        }
        await Self.wait { currentScheme() == .darkAqua }
        #expect(currentScheme() == .darkAqua)
        owner.preference = .system
        await Self.wait { currentScheme() == .aqua }
        #expect(currentScheme() == .aqua)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await Self.wait { currentScheme() == .darkAqua }
        #expect(currentScheme() == .darkAqua)
        owner.preference = .light
        await Self.wait { currentScheme() == .aqua }
        #expect(currentScheme() == .aqua)
        NSApp.appearance = NSAppearance(named: .aqua)
        try? await Task.sleep(for: .milliseconds(10))
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(10))
        #expect(currentScheme() == .aqua)
    }

    @MainActor
    @Test func systemPreferenceClearsAnExistingWindowOverride() {
        let window = Self.window()
        window.appearance = NSAppearance(named: .darkAqua)
        let owner = WindowAppearanceOwnerView(preference: .system)
        window.contentView?.addSubview(owner)

        #expect(window.appearance == nil)
    }

    @MainActor
    @Test func latestPreferenceIsAppliedWhenTheOwnerIsMounted() {
        let window = Self.window()
        let owner = WindowAppearanceOwnerView(preference: .dark)
        owner.preference = .light
        window.contentView?.addSubview(owner)

        #expect(window.appearance?.name == .aqua)
    }

    @MainActor
    @Test func ownersControlOnlyTheirOwnWindows() {
        let lightWindow = Self.window()
        let darkWindow = Self.window()
        lightWindow.contentView?.addSubview(WindowAppearanceOwnerView(preference: .light))
        darkWindow.contentView?.addSubview(WindowAppearanceOwnerView(preference: .dark))

        #expect(lightWindow.appearance?.name == .aqua)
        #expect(darkWindow.appearance?.name == .darkAqua)
    }

    @MainActor
    @Test func rootViewUsesTheWindowAppearanceOwnerForThemeChanges() async {
        let suiteName = "WindowAppearanceOwnerTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Unable to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(AppThemePreference.dark.rawValue, forKey: "dt.theme")
        let window = Self.window()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let hostingView = RootView(defaults: defaults, pasteboard: pasteboard)
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        #expect(window.appearance?.name == .darkAqua)

        defaults.set(AppThemePreference.system.rawValue, forKey: "dt.theme")
        await Self.wait { window.appearance == nil }
        hostingView.layoutSubtreeIfNeeded()

        #expect(window.appearance == nil)
    }

    @MainActor
    private static func window() -> NSWindow {
        NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
    }

    @MainActor
    private static func wait(until condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
