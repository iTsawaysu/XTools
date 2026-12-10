import XToolsCore
import AppKit
import Combine

struct TextEncryptionRequest: Sendable {
    let input: String
    let password: String
    let mode: String
    let algorithm: String
}

struct TextEncryptionOutcome: Sendable {
    let output: String
    let error: String?
}

typealias TextEncryptionOperation = @Sendable (TextEncryptionRequest) -> TextEncryptionOutcome

@MainActor
final class TextEncryptionToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "text-encryption"

    static let key = ToolWorkspaceKey<TextEncryptionToolWorkspaceModel>(toolID: toolID) { _ in
        TextEncryptionToolWorkspaceModel()
    }

    @Published var mode = "enc" {
        didSet { if mode != oldValue { clearResult() } }
    }
    @Published var algorithm = TextEncryptionService.Algorithm.aesGCM.rawValue {
        didSet { if algorithm != oldValue { clearResult() } }
    }
    @Published var password = "" {
        didSet { if !password.utf8.elementsEqual(oldValue.utf8) { clearResult() } }
    }
    @Published var input = "" {
        didSet { if !input.utf8.elementsEqual(oldValue.utf8) { clearResult() } }
    }
    @Published var output = ""
    @Published var error: String?

    private let execution = SupersedingExecutionSession(cancelInFlight: true)
    private let operation: TextEncryptionOperation

    convenience init() {
        self.init(operation: Self.defaultOperation)
    }

    init(operation: @escaping TextEncryptionOperation) {
        self.operation = operation
    }

    func changeMode(to newMode: String) {
        guard newMode != mode else {
            return
        }

        let nextInput = error == nil && !output.isEmpty ? output : nil
        mode = newMode
        if let nextInput {
            input = nextInput
        }
    }

    func changeAlgorithm(to newAlgorithm: String) {
        guard newAlgorithm != algorithm else {
            return
        }

        algorithm = newAlgorithm
    }

    func clearSensitiveState() {
        clearResult()
        input = ""
        password = ""
    }

    func clearResult() {
        execution.invalidate()
        output = ""
        error = nil
    }

    /// Computes the cipher/plaintext once and stores it. `output` must be stored
    /// state, not a `body`-read computed property: encryption uses a fresh random
    /// salt each call, so recomputing on every re-render would make the displayed
    /// (and copied) ciphertext change unpredictably between frames.
    func run() {
        guard !input.isEmpty else { clearResult(); return }
        guard !password.isEmpty else { clearResult(); error = "加密口令不能为空。"; return }

        let request = TextEncryptionRequest(input: input, password: password, mode: mode, algorithm: algorithm)
        let operation = self.operation
        output = ""
        error = nil
        execution.schedule(operation: { _ in operation(request) }) { [weak self] _, outcome in
            guard let self else { return }
            self.output = outcome.output
            self.error = outcome.error
        }
    }

    nonisolated private static let defaultOperation: TextEncryptionOperation = { request in
        let algorithm = TextEncryptionService.Algorithm(rawValue: request.algorithm) ?? .aesGCM
        do {
            let output = request.mode == "enc"
                ? try TextEncryptionService.encrypt(request.input, password: request.password, algorithm: algorithm)
                : try TextEncryptionService.decrypt(request.input, password: request.password, algorithm: algorithm)
            return TextEncryptionOutcome(output: output, error: nil)
        } catch let err as TextEncryptionService.Error {
            return TextEncryptionOutcome(
                output: "",
                error: err.errorDescription ?? (request.mode == "enc" ? "加密操作失败。" : "解密操作失败。")
            )
        } catch {
            DiagnosticFallbackLog.record(error, context: "TextEncryptionPage.convert")
            return TextEncryptionOutcome(output: "", error: request.mode == "enc" ? "加密操作失败。" : "解密操作失败。")
        }
    }
}

final class TextEncryptionPageController: ToolPageController {
    private let workspace: TextEncryptionToolWorkspaceModel
    private let controls: EncryptionControls
    private lazy var conversion = ToolTextConversionView(
        owner: self, inputTitle: "明文", outputTitle: "密文", placeholder: "输入要加密的文本…",
        semantic: .securityTransformWorkspace,
        onEdit: { [weak self] text in
            guard let self, self.entryGeneration > 0 else { return }
            self.workspace.input = text
        },
        onClear: { [weak self] in self?.clear() }
    )
    override var initialFocus: NSView? { conversion.editor.textView }

    init(workspace: TextEncryptionToolWorkspaceModel) {
        self.workspace = workspace
        controls = EncryptionControls(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView(
            "文本加密", subtitle: "默认使用 AES-GCM 认证加密，并保留 OpenSSL 旧格式兼容。",
            semantic: .securityTransformWorkspace
        )
        view = page
        page.addSection(controls) { [controls] width in controls.height(for: width) }
        page.addSection(conversion)
        workspace.$mode.combineLatest(workspace.$algorithm).sink { [weak self, weak page] mode, id in
            guard let self else { return }
            let algorithm = TextEncryptionService.Algorithm(rawValue: id) ?? .aesGCM
            self.controls.display(mode: mode, algorithm: algorithm, reduceMotion: self.reduceMotion)
            let enc = mode == "enc"
            let cipher = algorithm == .aesGCM ? "输入 DT-AES-GCM-v1 密文…" : "输入 OpenSSL Salted__ Base64 密文…"
            self.conversion.setTitles(input: enc ? "明文" : "密文", output: enc ? "密文" : "明文",
                                      placeholder: enc ? "输入要加密的文本…" : cipher)
            page?.needsLayout = true
        }.store(in: &observations)
        workspace.$input.combineLatest(workspace.$output, workspace.$error, workspace.$password)
            .sink { [weak self] input, output, error, password in
                guard let self else { return }
                self.controls.password.display(password)
                self.conversion.display(input: input, output: output, error: error,
                                        clearDisabled: input.isEmpty && output.isEmpty && error == nil && password.isEmpty)
            }.store(in: &observations)
        controls.setLive(entryGeneration > 0)
        conversion.setLive(entryGeneration > 0)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        controls.setLive(generation > 0)
        conversion.setLive(generation > 0)
    }

    private func clear() {
        controls.password.clear()
        workspace.clearSensitiveState()
    }
}

private final class EncryptionControls: ToolSurface {
    let password: ToolSecureInput
    private let modes: NumberConversionOptions
    private let algorithm: ToolOptionMenu
    private let label = NSTextField.toolLabel("算法", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let run: ToolActionButton
    private let warning = ToolSurface()
    private lazy var alert = ToolActionButton("", symbol: ToolFeedbackTone.warning.systemImage, style: .icon) { [weak self] in
        self?.toggleWarning()
    }
    private let message = "当前算法安全性较弱。"
    private var popover: NSPopover?
    private var reduceMotion = false
    private var live = false

    init(workspace: TextEncryptionToolWorkspaceModel) {
        modes = NumberConversionOptions(items: [("enc", "加密"), ("dec", "解密")]) { workspace.changeMode(to: $0) }
        algorithm = ToolOptionMenu(title: "算法", items: TextEncryptionService.Algorithm.allCases.map {
            ($0.rawValue, $0.displayName)
        }) { workspace.changeAlgorithm(to: $0) }
        password = ToolSecureInput("加密口令", secretNoun: "加密口令") { workspace.password = $0 }
        run = ToolActionButton("加密", symbol: "play.fill", style: .primary, keycap: "⌘↩") { workspace.run() }
        super.init(frame: .zero)
        run.keyEquivalentModifierMask = .command
        warning.fill = ToolPalette.warningSoft
        warning.stroke = ToolPalette.warning.withAlphaComponent(0.45)
        warning.radius = ToolMetrics.CornerRadius.control
        alert.contentTintColor = ToolPalette.warning
        alert.setActionLabel("\(ToolFeedbackTone.warning.accessibilityPrefix)：\(message)")
        alert.onPark = { [weak self] in self?.closeWarning() }
        warning.addSubview(alert)
        for child in [modes as NSView, label, algorithm, warning, password, run] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(mode: String, algorithm selected: TextEncryptionService.Algorithm, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        modes.select(mode, reduceMotion: reduceMotion)
        let warn = mode == "enc" && selected.isInsecure
        if !warn { closeWarning() }
        warning.isHidden = !warn
        alert.isEnabled = warn && live
        algorithm.display(selected.rawValue, warning: warn)
        run.title = mode == "enc" ? "加密" : "解密"
        run.setActionLabel("\(run.title)（⌘↩）")
        updateHelp()
        needsLayout = true
    }

    func setLive(_ live: Bool) {
        self.live = live
        password.setLive(live)
        algorithm.setLive(live)
        run.keyEquivalent = live ? "\r" : ""
        run.isEnabled = live
        alert.isEnabled = live && !warning.isHidden
        updateHelp()
        if !live { closeWarning() }
    }

    private func updateHelp() {
        let description = "\(run.title)文本（⌘↩）"
        run.setAccessibilityHelp(description)
        run.toolTip = live ? description : nil
    }

    private func closeWarning() {
        popover?.close()
        popover = nil
    }

    private func toggleWarning() {
        guard live, !warning.isHidden else { return }
        if popover?.isShown == true { closeWarning(); return }
        let content = NSViewController()
        let text = NSTextField.toolLabel(message, font: ToolFonts.label)
        text.setAccessibilityLabel(alert.accessibilityLabel())
        let size = text.intrinsicContentSize
        let panel = ToolSurface(frame: NSRect(x: 0, y: 0, width: min(320, size.width + 51), height: 44))
        panel.fill = ToolPalette.popoverBackground
        let icon = NSImageView(frame: NSRect(x: 12, y: 13, width: 18, height: 18))
        icon.contentTintColor = ToolPalette.warning
        icon.image = alert.image
        icon.setAccessibilityElement(false)
        panel.addSubview(icon)
        text.frame = NSRect(x: 39, y: panel.bounds.midY - size.height / 2, width: size.width, height: size.height)
        panel.addSubview(text)
        content.view = panel
        let popup = NSPopover()
        popup.contentViewController = content
        popup.behavior = .transient
        popup.animates = !reduceMotion && !ToolMotion.systemReduceMotionEnabled
        popover = popup
        popup.show(relativeTo: alert.bounds, of: alert, preferredEdge: .minY)
    }

    private var controlsWidth: CGFloat {
        let algorithmWidth = label.intrinsicContentSize.width + 6 + algorithm.intrinsicContentSize.width
        return 110 + 9 + algorithmWidth + (warning.isHidden ? 0 : 30)
    }

    private var actionWidth: CGFloat { max(76, run.intrinsicContentSize.width) }

    func height(for width: CGFloat) -> CGFloat {
        let line = ToolMetrics.ControlHeight.field38
        if width >= controlsWidth + 9 + 160 + 18 + actionWidth { return line }
        let compact = 2 * line + 8
        return width >= controlsWidth + 18 + actionWidth ? compact : compact + 9 + run.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        let line = ToolMetrics.ControlHeight.field38
        let width = bounds.width
        let stacked = width < controlsWidth + 18 + actionWidth
        let wide = width >= controlsWidth + 9 + 160 + 18 + actionWidth
        let modeSize = modes.intrinsicContentSize
        modes.frame = NSRect(x: 0, y: (line - modeSize.height) / 2, width: 110, height: modeSize.height)
        let labelSize = label.intrinsicContentSize
        label.frame = NSRect(origin: NSPoint(x: 119, y: (line - labelSize.height) / 2), size: labelSize)
        algorithm.frame = NSRect(origin: NSPoint(x: label.frame.maxX + 6, y: 0), size: algorithm.intrinsicContentSize)
        warning.frame = NSRect(x: algorithm.frame.maxX + 6, y: (line - 24) / 2, width: 24, height: 24)
        alert.frame = warning.bounds
        let passwordX = wide ? controlsWidth + 9 : 0
        let available = width - passwordX - (stacked ? 0 : 18 + actionWidth)
        password.frame = NSRect(x: passwordX, y: wide ? 0 : line + 8, width: max(0, min(wide ? 260 : 280, available)), height: line)
        let h = run.intrinsicContentSize.height
        run.frame = NSRect(x: stacked ? 0 : width - actionWidth, y: stacked ? password.frame.maxY + 9 : (bounds.height - h) / 2,
                           width: actionWidth, height: h)
    }
}
