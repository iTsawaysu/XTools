import AppKit

@MainActor
protocol CommandPalettePresentationLifecycle: AnyObject {
    func commandPaletteDidOpen(session: Int)
    func commandPaletteDidClose(session: Int)
}

@MainActor
final class CommandPalettePresentationModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    private struct State {
        var shows = false
        var focusToken = 0
        var session = 0
        var hasPresented = false
    }

    @ObservedState private var state = State()
    private weak var lifecycle: (any CommandPalettePresentationLifecycle)?
    private var openingKeys: [NSEvent] = []
    private var openingKeyDeadline: TimeInterval?

    var shows: Bool { state.shows }
    var visibility: ObservedStream<Bool> {
        $state.map(\.shows).removeDuplicates()
    }
    var focusToken: Int { state.focusToken }
    var session: Int { state.session }
    var hasPresented: Bool { state.hasPresented }
    var isWaitingForOpeningKeys: Bool { openingKeyDeadline != nil }

    func installLifecycle(_ lifecycle: any CommandPalettePresentationLifecycle) {
        self.lifecycle = lifecycle
    }

    func removeLifecycle(_ lifecycle: any CommandPalettePresentationLifecycle) {
        guard self.lifecycle === lifecycle else { return }
        self.lifecycle = nil
    }

    func focus() {
        var next = state
        next.focusToken += 1
        state = next
    }

    func open() {
        if state.shows {
            focus()
            return
        }

        let nextSession = state.session + 1
        CommandPaletteTrace.requestStarted(session: nextSession)
        var next = state
        next.shows = true
        next.focusToken += 1
        next.session = nextSession
        next.hasPresented = true
        CommandPaletteTrace.opened(session: nextSession)
        openingKeyDeadline = ProcessInfo.processInfo.systemUptime + AppKitSearchFieldCoordinator.keystrokeHandoffTimeout
        lifecycle?.commandPaletteDidOpen(session: nextSession)
        state = next
    }

    func close() {
        guard state.shows else { return }
        openingKeyDeadline = nil
        openingKeys.removeAll()
        let closingSession = state.session
        var next = state
        next.shows = false
        next.session += 1
        state = next
        lifecycle?.commandPaletteDidClose(session: closingSession)
    }

    func bufferOpeningKey(_ event: NSEvent) -> Bool {
        guard shows, let deadline = openingKeyDeadline else { return false }
        guard ProcessInfo.processInfo.systemUptime <= deadline else {
            openingKeyDeadline = nil
            openingKeys.removeAll()
            return false
        }
        guard AppKitSearchFieldCoordinator.canBufferBeforeFocus(event, includesSubmit: true) else { return false }
        openingKeys.append(event)
        return true
    }

    func takeOpeningKeys(session: Int) -> [NSEvent] {
        guard shows, state.session == session, let deadline = openingKeyDeadline else { return [] }
        openingKeyDeadline = nil
        defer { openingKeys.removeAll() }
        return ProcessInfo.processInfo.systemUptime <= deadline ? openingKeys : []
    }
}
