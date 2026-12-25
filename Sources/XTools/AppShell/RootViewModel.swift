import AppKit

@MainActor
final class RootViewModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    @ObservedState var selectedToolID: ToolID? {
        didSet {
            guard oldValue != selectedToolID else { return }
            if let selectedToolID {
                preferences?.set(selectedToolID.rawValue, for: AppShellPreferenceKeys.selectedToolID)
            }
        }
    }
    @ObservedState var searchText = ""
    @ObservedState var autoResumeLastTool: Bool {
        didSet { preferences?.set(autoResumeLastTool, for: AppShellPreferenceKeys.autoResumeLastTool) }
    }
    @ObservedState var sidebarVisibility: SidebarVisibility {
        didSet {
            guard oldValue != sidebarVisibility else { return }
            preferences?.set(sidebarVisibility, for: Self.sidebarVisibilityPreference)
        }
    }
    @ObservedState private(set) var searchFocusToken = 0
    var hasHandledInitialToolSelection = false
    let commandPalettePresentation = CommandPalettePresentationModel()

    var showsCommandPalette: Bool { commandPalettePresentation.shows }
    var commandPaletteFocusToken: Int { commandPalettePresentation.focusToken }
    var commandPalettePresentationSession: Int { commandPalettePresentation.session }

    private static let sidebarVisibilityPreference = ToolPreferenceKey<SidebarVisibility>.rawRepresentable(
        "tools.shell.sidebarVisibility.v1",
        default: .visible
    )

    private let preferences: ToolPreferenceStore?

    init(preferences: ToolPreferenceStore? = nil) {
        self.preferences = preferences
        let startup = Self.startupSelection(preferences: preferences)
        self.selectedToolID = startup.toolID
        self.autoResumeLastTool = startup.autoResume
        self.sidebarVisibility = preferences?.value(for: Self.sidebarVisibilityPreference)
            ?? Self.sidebarVisibilityPreference.defaultValue
    }

    static func startupSelection(preferences: ToolPreferenceStore?) -> (autoResume: Bool, toolID: ToolID?) {
        guard let preferences, preferences.value(for: AppShellPreferenceKeys.autoResumeLastTool) else {
            return (false, nil)
        }
        let rawID = preferences.value(for: AppShellPreferenceKeys.selectedToolID)
        return (true, rawID.isEmpty ? nil : ToolID(rawValue: rawID))
    }

    func focusSearch() {
        closeCommandPalette()
        if sidebarVisibility == .hidden { sidebarVisibility = .visible }
        AppKitSearchFieldCoordinator.armSidebarSearchKeystrokeHandoff()
        searchFocusToken += 1
    }

    func focusCommandPalette() {
        commandPalettePresentation.focus()
    }

    func openCommandPalette() {
        AppKitSearchFieldCoordinator.invalidateSidebarSearchFocus()
        commandPalettePresentation.open()
    }

    func toggleCommandPalette() {
        if showsCommandPalette {
            closeCommandPalette()
        } else {
            openCommandPalette()
        }
    }

    func closeCommandPalette() {
        commandPalettePresentation.close()
    }

    var sidebarTogglePresentation: SidebarTogglePresentation {
        sidebarVisibility == .visible ? .hide : .show
    }

    private(set) var reduceSidebarMotion = false

    func toggleSidebar(reduceMotion: Bool) {
        let nextVisibility: SidebarVisibility = sidebarVisibility == .visible ? .hidden : .visible
        if nextVisibility == .hidden {
            AppKitSearchFieldCoordinator.invalidateSidebarSearchFocus()
        }
        reduceSidebarMotion = reduceMotion
        sidebarVisibility = nextVisibility
    }
}
