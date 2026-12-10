import XToolsCore
import AppKit
import Combine

@MainActor
final class KeycodeToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "keycode-info"

    static let key = ToolWorkspaceKey<KeycodeToolWorkspaceModel>(toolID: toolID) { _ in
        KeycodeToolWorkspaceModel()
    }

    @Published var snapshot: KeyboardEventSnapshot?
}

final class KeycodePageController: ToolPageController {
    private let workspace: KeycodeToolWorkspaceModel
    private let capture = KeyCaptureNSView(frame: .zero)

    init(workspace: KeycodeToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView(
            "键盘事件", subtitle: "根据本机按键事件推导对应的 Web KeyboardEvent 字段。",
            semantic: .fixedInputWorkspace
        )
        page.addSection(capture, height: 152)
        let scroll = ToolKeyValueScroll(layout: .detailedTable, controller: self)
        let results = scroll.values
        page.addSection(ToolPanelView("最近事件", content: scroll))
        view = page
        capture.onEvent = { [weak workspace] in workspace?.snapshot = KeycodeMapper.snapshot(for: $0) }
        workspace.$snapshot.sink { [weak capture, weak results] event in
            capture?.display(event)
            guard let event else {
                results?.display([], empty: "等待按键", explanation: "在此区域按下按键后显示事件字段。", symbol: "keyboard")
                return
            }
            results?.display([
                ("事件类型", event.kindDescription),
                ("event.key", event.webKey == " " ? "\" \"（空格）" : event.webKey),
                ("event.code", event.webCode),
                ("event.location", event.location.displayText),
                ("修饰键", event.modifiers.displayText),
                ("重复事件", event.isRepeat ? "是" : "否"),
                ("macOS keyCode", String(event.keyCode))
            ])
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        capture.setActive(generation > 0)
        capture.requestInitialFocus(token: generation)
    }
}

private extension KeyboardEventSnapshot {
    var kindDescription: String { "\(kind.rawValue) · \(kind.displayName)" }
}

final class KeyCaptureNSView: ToolSurface {
    private enum InitialFocusAttempt {
        case focused
        case deferredUntilWindowIsKey
        case blockedByActiveTextInput
    }

    private(set) var isListening = false
    private var snapshot: KeyboardEventSnapshot?
    var onEvent: ((KeyboardEventInput) -> Void)?
    private var isActive = false

    private let initialFocusRetryDelays: [TimeInterval] = [0.05, ToolMotion.Duration.fast + 0.05]
    private var processedInitialFocusToken = 0
    private var initialFocusRequestGeneration = 0
    private var pendingInitialFocusGeneration: Int?

    override var acceptsFirstResponder: Bool { isActive }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            processedInitialFocusToken = 0
            cancelInitialFocusRequests()
            if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAccessibility()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAccessibility()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )

        guard let window else {
            cancelInitialFocusRequests()
            updateListening(false)
            return
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
    }

    override func becomeFirstResponder() -> Bool {
        guard isActive else { return false }
        let accepted = super.becomeFirstResponder()
        if accepted {
            updateListening(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            updateListening(false)
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        guard isActive else { return }
        cancelInitialFocusRequests()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard isActive else { return }
        onEvent?(input(from: event, kind: .keyDown))

        if event.keyCode == 0x35 {
            cancelInitialFocusRequests()
            window?.makeFirstResponder(nil)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        guard isActive else { return }
        onEvent?(input(from: event, kind: .modifierFlagsChanged))
    }

    override func accessibilityPerformPress() -> Bool {
        guard isActive else { return false }
        cancelInitialFocusRequests()
        window?.makeFirstResponder(self)
        return window?.firstResponder === self
    }

    func requestInitialFocus(token: Int) {
        guard isActive, token > 0, processedInitialFocusToken != token else { return }
        processedInitialFocusToken = token
        initialFocusRequestGeneration &+= 1
        let generation = initialFocusRequestGeneration
        pendingInitialFocusGeneration = generation

        for (index, delay) in initialFocusRetryDelays.enumerated() {
            let isFinalAttempt = index == initialFocusRetryDelays.count - 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.isActive,
                      self.pendingInitialFocusGeneration == generation else { return }

                let outcome = self.attemptInitialFocus()
                if outcome == .focused || (isFinalAttempt && outcome != .deferredUntilWindowIsKey) {
                    self.pendingInitialFocusGeneration = nil
                }
            }
        }
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard isActive, pendingInitialFocusGeneration != nil else { return }

        switch attemptInitialFocus() {
        case .focused, .blockedByActiveTextInput:
            pendingInitialFocusGeneration = nil
        case .deferredUntilWindowIsKey:
            break
        }
    }

    func display(_ event: KeyboardEventSnapshot?) {
        snapshot = event
        configureAccessibility()
        needsDisplay = true
    }

    private func configureAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("键盘事件捕获")
        setAccessibilityHelp("按下按键查看事件；按 Escape 停止监听，点击此区域恢复监听。")
        let state = isListening ? "正在监听" : "未监听"
        let summary = snapshot.map {
            "最近事件：\($0.kindDescription)，\($0.displayKey)，event.code \($0.webCode)"
        } ?? "暂无按键结果"
        setAccessibilityValue("\(state)。\(summary)")
    }

    private func updateListening(_ value: Bool) {
        guard isListening != value else { return }
        isListening = value
        configureAccessibility()
        if !ToolMotion.systemReduceMotionEnabled, window != nil {
            let fade = CATransition()
            fade.duration = ToolMotion.Duration.quick
            layer?.add(fade, forKey: "focus")
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let border: CGFloat = isListening ? 1.5 : 0.5
        let radius = ToolMetrics.CornerRadius.field
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: border / 2, dy: border / 2),
                                xRadius: radius, yRadius: radius)
        ToolPalette.editorBackground.setFill()
        card.fill()
        (isListening ? ToolPalette.focusRing : ToolPalette.strongBorder).setStroke()
        card.lineWidth = border
        card.stroke()
        let inset = ToolMetrics.Spacing.base
        (isListening ? ToolPalette.success : ToolPalette.textSecondary).setFill()
        NSBezierPath(ovalIn: NSRect(x: inset, y: inset + 4, width: 8, height: 8)).fill()
        let title = isListening ? "正在监听" : "监听已暂停"
        let help = isListening ? "按下任意键；Esc 结束监听" : "点击此区域继续监听"
        title.draw(at: NSPoint(x: inset + 18, y: inset), withAttributes: [
            .font: ToolFonts.bodyMedium(), .foregroundColor: ToolPalette.textPrimary
        ])
        help.draw(at: NSPoint(x: inset + 18, y: inset + 19), withAttributes: [
            .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textSecondary
        ])
        if isListening {
            let stop = "Esc 停止"
            drawBadge(stop, active: false, x: bounds.width - inset - badgeWidth(stop), y: inset)
        }
        let key = snapshot?.displayKey ?? "按下任意键"
        let width = key.size(withAttributes: [.font: ToolFonts.heroValue]).width
        let scale = min(1, max(0.65, (bounds.width - 2 * inset) / max(1, width)))
        let font = NSFont.monospacedSystemFont(ofSize: ToolFonts.heroValue.pointSize * scale, weight: .semibold)
        let size = key.size(withAttributes: [.font: font])
        key.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 + 5),
                 withAttributes: [.font: font, .foregroundColor: snapshot == nil ? ToolPalette.textSecondary : ToolPalette.textPrimary])
        let flags = snapshot?.modifiers ?? KeyboardModifierState()
        let badges = [("Control", flags.control), ("Shift", flags.shift), ("Option", flags.option),
                      ("Command", flags.command), ("Caps Lock", flags.capsLock), ("Fn", flags.function)]
        let total = badges.reduce(CGFloat.zero) { $0 + badgeWidth($1.0) + 6 } - 6
        var x = bounds.midX - total / 2
        for (name, active) in badges {
            drawBadge(name, active: active, x: x, y: bounds.height - inset - 21)
            x += badgeWidth(name) + 6
        }
    }

    private func badgeWidth(_ name: String) -> CGFloat {
        ceil(name.size(withAttributes: [.font: ToolFonts.monoValueSmall]).width) + 16
    }

    private func drawBadge(_ name: String, active: Bool, x: CGFloat, y: CGFloat) {
        let rect = NSRect(x: x, y: y, width: badgeWidth(name), height: 21)
        let radius = ToolMetrics.CornerRadius.control
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let color = active ? ToolPalette.accentHover : ToolPalette.textSecondary
        (active ? ToolPalette.accentSoft : ToolPalette.editorBackground).setFill()
        path.fill()
        (active ? color.withAlphaComponent(0.26) : ToolPalette.border).setStroke()
        path.stroke()
        name.draw(at: NSPoint(x: x + 8, y: y + 3), withAttributes: [.font: ToolFonts.monoValueSmall, .foregroundColor: color])
    }

    private func cancelInitialFocusRequests() {
        initialFocusRequestGeneration &+= 1
        pendingInitialFocusGeneration = nil
    }

    private func attemptInitialFocus() -> InitialFocusAttempt {
        guard let window, window.isKeyWindow else {
            return .deferredUntilWindowIsKey
        }

        guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return .blockedByActiveTextInput }
        if let responderView = window.firstResponder as? NSView,
           responderView !== self,
           responderView.window === window,
           responderView is NSTextView || responderView is NSTextField {
            return .blockedByActiveTextInput
        }

        return window.makeFirstResponder(self) ? .focused : .blockedByActiveTextInput
    }

    private func input(from event: NSEvent, kind: KeyboardEventKind) -> KeyboardEventInput {
        KeyboardEventInput(
            kind: kind,
            keyCode: event.keyCode,
            characters: kind == .keyDown ? event.characters : nil,
            charactersIgnoringModifiers: kind == .keyDown ? event.charactersIgnoringModifiers : nil,
            modifiers: KeyboardModifierState(
                control: event.modifierFlags.contains(.control),
                shift: event.modifierFlags.contains(.shift),
                option: event.modifierFlags.contains(.option),
                command: event.modifierFlags.contains(.command),
                capsLock: event.modifierFlags.contains(.capsLock),
                function: event.modifierFlags.contains(.function)
            ),
            isRepeat: kind == .keyDown && event.isARepeat
        )
    }
}
