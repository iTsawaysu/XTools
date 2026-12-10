import AppKit

@MainActor
final class CommandPaletteContentLifecycle: CommandPalettePresentationLifecycle {
    let revealRegistry = CommandPaletteRevealRegistry()
    let pointerMovementTracker = CommandPalettePointerMovementTracker()
    private(set) var sessionRevealRequest: CommandPaletteRevealRequest?

    private var liveSession: Int?
    private weak var sessionModel: CommandPaletteSessionModel?
    private var baseActions: [CommandActionEntry]
    private var revealRequestToken = 0
    private weak var searchField: NSTextField?
    private weak var searchCoordinator: AppKitSearchFieldCoordinator?
    private weak var presentation: CommandPalettePresentationModel?

    init(
        session: Int,
        actions: [CommandActionEntry],
        presentation: CommandPalettePresentationModel? = nil
    ) {
        self.baseActions = actions
        self.presentation = presentation
        resume(session: session)
    }

    func attachSessionModel(_ sessionModel: CommandPaletteSessionModel) {
        self.sessionModel = sessionModel
    }

    func updateActions(_ actions: [CommandActionEntry]) {
        baseActions = actions
    }

    func commandPaletteDidOpen(session: Int) {
        sessionModel?.beginSession(session, actions: baseActions)
        resume(session: session)
        // 重用编辑器时先清理查询和撤销历史。字段尚未挂到窗口时由挂接回调补焦点。
        if let field = searchField {
            AppKitSearchFieldLifecycle.replaceText(in: field, with: "")
            searchCoordinator?.rearmFocusRequests()
            field.isEnabled = true
            field.window?.makeFirstResponder(field)
        }
        sessionRevealRequest = makeRevealRequest(
            source: .openReset,
            snapshot: sessionModel?.snapshot,
            session: session
        )
    }

    func prepareSessionIfNeeded(session: Int) {
        guard sessionModel?.session != session else { return }
        commandPaletteDidOpen(session: session)
    }

    func makeRevealRequest(
        source: CommandPaletteActiveChangeSource,
        snapshot: CommandPaletteRowSnapshot?,
        session: Int
    ) -> CommandPaletteRevealRequest? {
        guard liveSession == session,
              let snapshot,
              let anchor = source.revealAnchor,
              let activeID = sessionModel?.navigationState.activeRowID(in: snapshot)
        else {
            return nil
        }

        revealRequestToken &+= 1
        revealRegistry.markRevealRequest(
            token: revealRequestToken,
            session: session
        )
        if case .keyboard = source {
            revealRegistry.markKeyboardRevealPending(
                itemID: activeID,
                token: revealRequestToken,
                session: session
            )
        }
        return CommandPaletteRevealRequest(
            id: activeID,
            anchor: anchor,
            token: revealRequestToken,
            session: session
        )
    }

    func resume(session: Int) {
        liveSession = session
        pointerMovementTracker.clear()
        revealRegistry.resume(session: session)
    }

    func attachSearchField(
        _ field: NSTextField,
        coordinator: AppKitSearchFieldCoordinator,
        session: Int? = nil
    ) {
        searchField = field
        searchCoordinator = coordinator
        if let session, let presentation, presentation.isWaitingForOpeningKeys {
            coordinator.beginKeystrokeHandoff(for: field) { [weak presentation] in
                presentation?.takeOpeningKeys(session: session) ?? []
            }
        }
    }

    func detachSearchField(_ field: NSTextField) {
        guard searchField === field else { return }
        searchField = nil
        searchCoordinator = nil
    }

    func commandPaletteDidClose(session: Int) {
        guard liveSession == session else { return }
        liveSession = nil
        revealRegistry.suspend(session: session)
        pointerMovementTracker.clear()

        // The persistent field stays in the retained tree after close, so the
        // close path owns dropping its field editor and disabling input —
        // exactly the editor teardown the per-session rebuild used to do.
        searchCoordinator?.invalidateFocusRequests()
        searchField?.isEnabled = false
        if let field = searchField,
           let window = field.window,
           let editor = field.currentEditor(),
           window.firstResponder === editor {
            window.makeFirstResponder(nil)
        }
    }

    func tearDown() {
        if let liveSession {
            commandPaletteDidClose(session: liveSession)
        }
    }
}
