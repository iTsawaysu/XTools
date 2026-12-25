import AppKit

enum ToolColorScheme { case light, dark }

extension AppThemePreference {
    var colorScheme: ToolColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class SystemAppearanceSource: ObservableModel {
    let objectWillChange = ChangeSignal()
    @ObservedState private(set) var colorScheme: ToolColorScheme

    private let application: NSApplication
    private var appearanceObserver: NSKeyValueObservation?

    init(application: NSApplication = .shared) {
        self.application = application
        colorScheme = Self.colorScheme(for: application.effectiveAppearance)
        appearanceObserver = nil
        appearanceObserver = application.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    deinit {
        if let appearanceObserver {
            appearanceObserver.invalidate()
        }
    }

    func refresh() {
        update(Self.colorScheme(for: application.effectiveAppearance))
    }

    func refresh(using appearance: NSAppearance) {
        update(Self.colorScheme(for: appearance))
    }

    static func resolvedColorScheme(
        preference: AppThemePreference,
        systemColorScheme: ToolColorScheme
    ) -> ToolColorScheme {
        preference.colorScheme ?? systemColorScheme
    }

    private static func colorScheme(for appearance: NSAppearance) -> ToolColorScheme {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    private func update(_ newColorScheme: ToolColorScheme) {
        guard colorScheme != newColorScheme else { return }
        colorScheme = newColorScheme
    }
}

@MainActor
final class WindowAppearanceOwnerView: NSView {
    var preference: AppThemePreference {
        didSet {
            applyAppearanceIfNeeded()
        }
    }

    init(preference: AppThemePreference) {
        self.preference = preference
        super.init(frame: .zero)
        isHidden = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) {
        preference = .system
        super.init(coder: coder)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearanceIfNeeded()
    }

    private func applyAppearanceIfNeeded() {
        guard let window else { return }

        trace("before preference=\(preference.rawValue)", window: window)

        preference.apply(to: window)

        trace("after preference=\(preference.rawValue)", window: window)
    }

    private func trace(_ phase: String, window: NSWindow) {
#if DEBUG
        guard ProcessInfo.processInfo.environment["TOOLS_APPEARANCE_TRACE"] == "1" else { return }

        let windowAppearance = window.appearance?.name.rawValue ?? "nil"
        let windowEffective = window.effectiveAppearance.name.rawValue
        let applicationAppearance = NSApp.appearance?.name.rawValue ?? "nil"
        let applicationEffective = NSApp.effectiveAppearance.name.rawValue
        let viewChain = sequence(first: self as NSView, next: \.superview)
            .map {
                let appearance = $0.appearance?.name.rawValue ?? "nil"
                return "\(type(of: $0))(appearance=\(appearance),effective=\($0.effectiveAppearance.name.rawValue))"
            }
            .joined(separator: " <- ")

        NSLog(
            "[XTools appearance] %@ window=%@ effective=%@ app=%@ appEffective=%@ chain=%@",
            phase,
            windowAppearance,
            windowEffective,
            applicationAppearance,
            applicationEffective,
            viewChain
        )
#else
        _ = phase
        _ = window
#endif
    }
}
