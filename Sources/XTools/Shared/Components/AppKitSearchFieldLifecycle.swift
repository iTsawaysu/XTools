import AppKit

@MainActor
struct SearchTextBinding {
    let get: () -> String
    let set: (String) -> Void
    var wrappedValue: String {
        get { self.get() }
        nonmutating set { self.set(newValue) }
    }

    static func constant(_ value: String) -> Self {
        Self(get: { value }, set: { _ in })
    }
}

struct AppKitSearchFieldConfiguration {
    let placeholder: String
    let font: NSFont
    let contentInsets: IndexTextFieldContentInsets

    init(
        placeholder: String,
        font: NSFont,
        contentInsets: IndexTextFieldContentInsets = .zero
    ) {
        self.placeholder = placeholder
        self.font = font
        self.contentInsets = contentInsets
    }
}

enum AppKitSearchFieldFocusAttemptSource: Equatable, Sendable {
    case immediate
    case delayed(TimeInterval)
}

struct AppKitSearchFieldFocusAttempt: Sendable {
    let source: AppKitSearchFieldFocusAttemptSource
    let isRequestValid: Bool
    let hasWindow: Bool
    let isKeyWindow: Bool
    let hasNonzeroFrame: Bool
    let makeFirstResponderResult: Bool?
    let makeFirstResponderMilliseconds: Double?
    let firstResponderIsFieldEditor: Bool
}

@MainActor
final class AppKitSearchFieldCoordinator: NSObject, NSTextFieldDelegate {
    typealias CommandHandler = (NSTextView, Selector) -> Bool
    typealias FocusRequestValidity = @MainActor @Sendable () -> Bool
    typealias FocusRequester = @MainActor @Sendable (
        NSTextField,
        [TimeInterval],
        @escaping FocusRequestValidity
    ) -> Void

    private var text: SearchTextBinding
    private var onFocusChange: ((Bool) -> Void)?
    private var commandHandler: CommandHandler?
    private var canRequestFocus: FocusRequestValidity = { true }
    private var focusedToken: Int?
    private var focusRequestGeneration = 0
    private var acceptsFocusRequests = true
    private var handoffGeneration = 0
    private var handoffMonitor: Any?
    private var handoffEvents: [NSEvent] = []
    private var handoffTimeout: DispatchWorkItem?
    private var isHandoffReplayScheduled = false
    private var takeOpeningKeys: (() -> [NSEvent])?
    private let focusRetryDelays: [TimeInterval]
    private let focusRequester: FocusRequester

    private static weak var sidebarSearchField: NSTextField?
    private static weak var sidebarSearchCoordinator: AppKitSearchFieldCoordinator?

    static func registerSidebarSearch(
        field: NSTextField,
        coordinator: AppKitSearchFieldCoordinator
    ) {
        sidebarSearchField = field
        sidebarSearchCoordinator = coordinator
    }

    static func isEditingSidebarSearch(_ editor: NSTextView) -> Bool {
        sidebarSearchField?.currentEditor() === editor
    }

    static func unregisterSidebarSearch(_ coordinator: AppKitSearchFieldCoordinator? = nil) {
        if let coordinator, sidebarSearchCoordinator !== coordinator { return }
        sidebarSearchField = nil
        sidebarSearchCoordinator = nil
    }

    static func armSidebarSearchKeystrokeHandoff() {
        guard let field = sidebarSearchField,
              let coordinator = sidebarSearchCoordinator else { return }
        coordinator.rearmFocusRequests()
        coordinator.beginKeystrokeHandoff(for: field)
    }

    static func invalidateSidebarSearchFocus() {
        sidebarSearchCoordinator?.invalidateFocusRequests()
    }

    init(
        text: SearchTextBinding,
        processedFocusToken: Int?,
        focusRetryDelays: [TimeInterval],
        requestFocus: @escaping FocusRequester = AppKitSearchFieldLifecycle.requestFocus
    ) {
        self.text = text
        self.focusedToken = processedFocusToken
        self.focusRetryDelays = focusRetryDelays
        self.focusRequester = requestFocus
    }

    func update(
        text: SearchTextBinding,
        onFocusChange: ((Bool) -> Void)?,
        commandHandler: CommandHandler?,
        canRequestFocus: @escaping FocusRequestValidity = { true }
    ) {
        self.text = text
        self.onFocusChange = onFocusChange
        self.commandHandler = commandHandler
        self.canRequestFocus = canRequestFocus
    }

    func focus(_ textField: NSTextField, focusToken: Int) {
        guard focusedToken != focusToken else { return }
        focusedToken = focusToken
        focusRequestGeneration &+= 1
        beginKeystrokeHandoff(for: textField)
        let generation = focusRequestGeneration
        focusRequester(textField, focusRetryDelays) { [weak self] in
            guard let self else { return false }
            return self.acceptsFocusRequests
                && self.focusRequestGeneration == generation
                && self.canRequestFocus()
        }
    }

    func invalidateFocusRequests() {
        acceptsFocusRequests = false
        focusRequestGeneration &+= 1
        cancelKeystrokeHandoff()
    }

    static let keystrokeHandoffTimeout: TimeInterval = 0.8

    static func canBufferBeforeFocus(_ event: NSEvent, includesSubmit: Bool = false) -> Bool {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
        switch event.specialKey {
        case .delete, .backspace, .deleteForward: return true
        case .carriageReturn, .newline, .enter: return includesSubmit
        case nil: return event.characters?.isEmpty == false
        default: return false
        }
    }

    func beginKeystrokeHandoff(for textField: NSTextField, takeOpeningKeys: (() -> [NSEvent])? = nil) {
        guard acceptsFocusRequests else { return }
        if let takeOpeningKeys { self.takeOpeningKeys = takeOpeningKeys }
        if handoffMonitor != nil {
            flushKeystrokeHandoffIfEditing(textField)
            return
        }
        guard !isEditing(textField) || self.takeOpeningKeys != nil else { return }
        handoffGeneration &+= 1
        let generation = handoffGeneration
        handoffMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak textField] event in
            guard let self, let textField else { return event }
            guard (textField.window ?? NSApp.keyWindow)?.windowNumber == event.windowNumber else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.contains(.command) else { return event }
            if self.isEditing(textField) {
                guard !self.handoffEvents.isEmpty else {
                    self.finishKeystrokeHandoff(flushTo: textField)
                    return event
                }
                self.handoffEvents.append(event)
                self.finishKeystrokeHandoff(flushTo: textField)
                return nil
            }
            guard !self.isHandoffReplayScheduled else {
                self.cancelKeystrokeHandoff()
                return event
            }
            guard Self.canBufferBeforeFocus(event, includesSubmit: self.commandHandler != nil) else { return event }
            self.handoffEvents.append(event)
            return nil
        }
        let work = DispatchWorkItem { [weak self, weak textField] in
            guard let self, self.handoffGeneration == generation else { return }
            guard let textField else {
                self.cancelKeystrokeHandoff()
                return
            }
            self.finishKeystrokeHandoff(flushTo: textField)
        }
        handoffTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keystrokeHandoffTimeout, execute: work)
        flushKeystrokeHandoffIfEditing(textField)
        for delay in [0.06, 0.12, 0.2, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak textField] in
                guard let self, self.handoffGeneration == generation, let textField else { return }
                self.flushKeystrokeHandoffIfEditing(textField)
            }
        }
    }

    private func flushKeystrokeHandoffIfEditing(_ textField: NSTextField) {
        guard handoffMonitor != nil, isEditing(textField) else { return }
        finishKeystrokeHandoff(flushTo: textField)
    }

    private func isEditing(_ textField: NSTextField) -> Bool {
        guard let editor = textField.currentEditor(), let window = textField.window else { return false }
        return window.firstResponder === editor
    }

    private func finishKeystrokeHandoff(flushTo textField: NSTextField) {
        guard handoffMonitor != nil, !isHandoffReplayScheduled else { return }
        guard !handoffEvents.isEmpty || takeOpeningKeys != nil, let window = textField.window,
              let editor = textField.currentEditor(), window.firstResponder === editor else {
            cancelKeystrokeHandoff()
            return
        }
        isHandoffReplayScheduled = true
        handoffTimeout?.cancel()
        handoffTimeout = nil
        let generation = handoffGeneration
        DispatchQueue.main.async { [weak self, weak textField, weak window, weak editor] in
            guard let self, self.handoffGeneration == generation else { return }
            guard let textField, let window, let editor,
                  self.canRequestFocusNow(), textField.window === window,
                  textField.currentEditor() === editor, window.firstResponder === editor else {
                self.cancelKeystrokeHandoff()
                return
            }
            var pending = self.takeOpeningKeys?() ?? []
            pending.append(contentsOf: self.takeKeystrokeHandoffEvents())
            for event in pending {
                guard self.handoffGeneration == generation, self.acceptsFocusRequests,
                      textField.window === window, textField.currentEditor() === editor,
                      window.firstResponder === editor
                else { return }
                if event.windowNumber == window.windowNumber { NSApp.sendEvent(event) }
            }
        }
    }

    private func cancelKeystrokeHandoff() {
        handoffGeneration &+= 1
        _ = takeKeystrokeHandoffEvents()
    }

    private func takeKeystrokeHandoffEvents() -> [NSEvent] {
        if let handoffMonitor { NSEvent.removeMonitor(handoffMonitor) }
        handoffMonitor = nil
        handoffTimeout?.cancel()
        handoffTimeout = nil
        isHandoffReplayScheduled = false
        takeOpeningKeys = nil
        let pending = handoffEvents
        handoffEvents.removeAll()
        return pending
    }

    func canRequestFocusNow() -> Bool {
        acceptsFocusRequests && canRequestFocus()
    }

    func rearmFocusRequests() {
        acceptsFocusRequests = true
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let textField = notification.object as? NSTextField {
            AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: textField)
            flushKeystrokeHandoffIfEditing(textField)
        }
        onFocusChange?(true)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let openingKeys = takeOpeningKeys
        cancelKeystrokeHandoff()
        if let openingKeys, let field = notification.object as? NSTextField {
            let generation = handoffGeneration
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.handoffGeneration == generation,
                      self.canRequestFocusNow() else { return }
                self.beginKeystrokeHandoff(for: field, takeOpeningKeys: openingKeys)
            }
        }
        onFocusChange?(false)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField else { return }
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: textField)
        if text.wrappedValue != textField.stringValue {
            text.wrappedValue = textField.stringValue
        }
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        commandHandler?(textView, commandSelector) ?? false
    }
}

@MainActor
enum AppKitSearchFieldLifecycle {
    typealias FocusAttemptObserver = @MainActor @Sendable (AppKitSearchFieldFocusAttempt) -> Void

    private final class FocusRequestState {
        var succeeded = false
    }

    static func makeTextField(
        configuration: AppKitSearchFieldConfiguration,
        text: SearchTextBinding,
        focusToken: Int,
        coordinator: AppKitSearchFieldCoordinator,
        onFocusChange: ((Bool) -> Void)? = nil,
        commandHandler: AppKitSearchFieldCoordinator.CommandHandler? = nil,
        canRequestFocus: @escaping AppKitSearchFieldCoordinator.FocusRequestValidity = { true }
    ) -> NSTextField {
        let textField = IndexPaddedTextField()
        attach(
            textField,
            configuration: configuration,
            text: text,
            focusToken: focusToken,
            coordinator: coordinator,
            onFocusChange: onFocusChange,
            commandHandler: commandHandler,
            canRequestFocus: canRequestFocus
        )
        return textField
    }

    static func attach(
        _ textField: NSTextField,
        configuration: AppKitSearchFieldConfiguration,
        text: SearchTextBinding,
        focusToken: Int,
        coordinator: AppKitSearchFieldCoordinator,
        onFocusChange: ((Bool) -> Void)? = nil,
        commandHandler: AppKitSearchFieldCoordinator.CommandHandler? = nil,
        canRequestFocus: @escaping AppKitSearchFieldCoordinator.FocusRequestValidity = { true }
    ) {
        coordinator.update(
            text: text,
            onFocusChange: onFocusChange,
            commandHandler: commandHandler,
            canRequestFocus: canRequestFocus
        )
        configure(textField, with: configuration)
        textField.delegate = coordinator
        textField.stringValue = text.wrappedValue
        coordinator.focus(textField, focusToken: focusToken)
    }

    static func update(
        _ textField: NSTextField,
        configuration: AppKitSearchFieldConfiguration,
        text: SearchTextBinding,
        focusToken: Int,
        coordinator: AppKitSearchFieldCoordinator,
        onFocusChange: ((Bool) -> Void)? = nil,
        commandHandler: AppKitSearchFieldCoordinator.CommandHandler? = nil,
        canRequestFocus: @escaping AppKitSearchFieldCoordinator.FocusRequestValidity = { true }
    ) {
        coordinator.update(
            text: text,
            onFocusChange: onFocusChange,
            commandHandler: commandHandler,
            canRequestFocus: canRequestFocus
        )
        configure(textField, with: configuration)

        if textField.stringValue != text.wrappedValue {
            replaceText(in: textField, with: text.wrappedValue)
        }

        coordinator.focus(textField, focusToken: focusToken)
    }

    static func replaceText(in textField: NSTextField, with text: String) {
        if let field = textField as? IndexPaddedTextField {
            field.setStringFromExternalBinding(text)
        } else {
            textField.stringValue = text
        }
    }

    static func requestFocus(
        _ textField: NSTextField,
        delayedRetries: [TimeInterval],
        isValid: @escaping AppKitSearchFieldCoordinator.FocusRequestValidity
    ) {
        requestFocus(
            textField,
            delayedRetries: delayedRetries,
            isValid: isValid,
            observer: nil
        )
    }

    static func requestFocus(
        _ textField: NSTextField,
        delayedRetries: [TimeInterval],
        isValid: @escaping AppKitSearchFieldCoordinator.FocusRequestValidity,
        observer: FocusAttemptObserver?
    ) {
        let state = FocusRequestState()
        DispatchQueue.main.async { [weak textField] in
            guard !state.succeeded else { return }
            state.succeeded = performFocusAttempt(
                textField,
                source: .immediate,
                isValid: isValid,
                observer: observer
            )
        }
        for delay in delayedRetries {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak textField] in
                guard !state.succeeded else { return }
                state.succeeded = performFocusAttempt(
                    textField,
                    source: .delayed(delay),
                    isValid: isValid,
                    observer: observer
                )
            }
        }
    }

    @discardableResult
    static func grabFocusOnWindowAttach(
        _ textField: NSTextField,
        isValid: AppKitSearchFieldCoordinator.FocusRequestValidity
    ) -> Bool {
        guard isValid(), textField.isEnabled, let window = textField.window,
              window.makeFirstResponder(textField),
              let editor = textField.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    private static func performFocusAttempt(
        _ textField: NSTextField?,
        source: AppKitSearchFieldFocusAttemptSource,
        isValid: AppKitSearchFieldCoordinator.FocusRequestValidity,
        observer: FocusAttemptObserver?
    ) -> Bool {
        guard let observer else {
            guard isValid(), let textField, let window = textField.window,
                  window.makeFirstResponder(textField),
                  let editor = textField.currentEditor() else { return false }
            return window.firstResponder === editor
        }

        let isRequestValid = isValid()
        guard let textField else {
            observer(
                AppKitSearchFieldFocusAttempt(
                    source: source,
                    isRequestValid: isRequestValid,
                    hasWindow: false,
                    isKeyWindow: false,
                    hasNonzeroFrame: false,
                    makeFirstResponderResult: nil,
                    makeFirstResponderMilliseconds: nil,
                    firstResponderIsFieldEditor: false
                )
            )
            return false
        }

        let window = textField.window
        let isKeyWindow = window?.isKeyWindow ?? false
        let hasNonzeroFrame = textField.frame.width > 0 && textField.frame.height > 0
        let makeFirstResponderStartedAt = isRequestValid && window != nil
            ? ContinuousClock.now
            : nil
        let makeFirstResponderResult = isRequestValid
            ? window?.makeFirstResponder(textField)
            : nil
        let makeFirstResponderMilliseconds = makeFirstResponderStartedAt.map {
            $0.duration(to: .now).milliseconds
        }
        let firstResponderIsFieldEditor: Bool
        if let window, let editor = textField.currentEditor() {
            firstResponderIsFieldEditor = window.firstResponder === editor
        } else {
            firstResponderIsFieldEditor = false
        }

        observer(
            AppKitSearchFieldFocusAttempt(
                source: source,
                isRequestValid: isRequestValid,
                hasWindow: window != nil,
                isKeyWindow: isKeyWindow,
                hasNonzeroFrame: hasNonzeroFrame,
                makeFirstResponderResult: makeFirstResponderResult,
                makeFirstResponderMilliseconds: makeFirstResponderMilliseconds,
                firstResponderIsFieldEditor: firstResponderIsFieldEditor
            )
        )
        return makeFirstResponderResult == true && firstResponderIsFieldEditor
    }

    private static func configure(
        _ textField: NSTextField,
        with configuration: AppKitSearchFieldConfiguration
    ) {
        textField.placeholderString = configuration.placeholder
        textField.font = configuration.font
        textField.textColor = .labelColor
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.usesSingleLineMode = true
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.indexContentInsets = configuration.contentInsets
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
}

extension Duration {
    var milliseconds: Double {
        let value = components
        return Double(value.seconds) * 1_000
            + Double(value.attoseconds) / 1_000_000_000_000_000
    }
}
