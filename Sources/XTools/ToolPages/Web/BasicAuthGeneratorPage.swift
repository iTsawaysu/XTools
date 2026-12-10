import XToolsCore
import AppKit
import Combine

@MainActor
final class BasicAuthToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "basic-auth-generator"

    static let key = ToolWorkspaceKey<BasicAuthToolWorkspaceModel>(toolID: toolID) { _ in
        BasicAuthToolWorkspaceModel()
    }

    @Published var session: BasicAuthWorkspaceSession

    init(session: BasicAuthWorkspaceSession = BasicAuthWorkspaceSession()) {
        self.session = session
    }
}

final class BasicAuthPageController: ToolPageController {
    private let workspace: BasicAuthToolWorkspaceModel
    private lazy var panels = BasicAuthPanels(owner: self, workspace: workspace)
    override var initialFocus: NSView? { panels.focusField }
    override func didFocusField() { panels.username.setFocused(true) }

    init(workspace: BasicAuthToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView(
            "Basic Auth", subtitle: "生成或解析 Basic Auth 请求头；Base64 不是加密，请仅通过 HTTPS 使用。",
            semantic: .securityTransformWorkspace
        )
        view = page
        let bar = IndexGenerateParseModeBar(onClearAll: { [weak self] in
            guard let self else { return }
            self.panels.clear()
            self.workspace.session.clearAll()
        }) { [workspace] mode in
            guard let next = BasicAuthWorkspaceSession.Mode(rawValue: mode.rawValue),
                  next != workspace.session.mode else { return }
            workspace.session.mode = next
        }
        page.addSection(bar) { bar.height(for: $0) }
        page.addSection(panels)
        workspace.$session.sink { [weak self, weak bar] session in
            guard let self else { return }
            bar?.display(session.mode == .generate ? .generate : .parse, clearAllDisabled: !session.hasAnyContent,
                         reduceMotion: self.reduceMotion)
            self.panels.display(session, live: self.entryGeneration > 0)
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        guard generation != entryGeneration else { return }
        super.setEntryGeneration(generation)
        if isViewLoaded { panels.setLive(generation > 0) }
    }
}

private final class BasicAuthPanels: ToolSurface {
    private let workspace: BasicAuthToolWorkspaceModel
    private weak var owner: BasicAuthPageController?
    private let scroll = NSScrollView()
    private let document = ToolSurface()
    private let credentials: BasicAuthFields
    private let input: ToolTextEditor
    private let output: ToolTextOutput
    private let results: BasicAuthResults
    private let source: BasicAuthDiagnosticContent
    private let header: BasicAuthDiagnosticContent
    private let toParse: ToolActionButton
    private let toGenerate: ToolActionButton
    private lazy var copy: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        guard let self else { return }
        self.owner?.copyText(self.workspace.session.output, from: self.copy)
    }
    private lazy var credentialsPanel = ToolPanelView("凭据", content: credentials)
    private lazy var headerPanel: ToolPanelView = {
        let actions = ToolButtonStrip()
        actions.addSubview(toParse)
        actions.addSubview(copy)
        return ToolPanelView("Authorization 请求头", content: header, accessory: actions)
    }()
    private lazy var inputPanel = ToolPanelView("Authorization 请求头", content: source)
    private lazy var resultsPanel = ToolPanelView("解析结果", content: results, accessory: toGenerate)
    private var mode: BasicAuthWorkspaceSession.Mode?
    var username: ToolInputView { credentials.username }
    var focusField: NSView { mode == .parse ? input.textView : username.field }

    init(owner: BasicAuthPageController, workspace: BasicAuthToolWorkspaceModel) {
        self.owner = owner
        self.workspace = workspace
        credentials = BasicAuthFields(workspace: workspace)
        results = BasicAuthResults(owner: owner, workspace: workspace)
        output = ToolTextOutput(placeholder: workspace.session.outputPlaceholder, semantic: .naturalHeightShortResultPanel)
        input = ToolTextEditor(placeholder: "Authorization: Basic dXNlcjpwYXNz", semantic: .longTextNaturalInput) { value in
            guard workspace.session.mode == .parse, !ExactUTF8Identity.isExactlyEqual(workspace.session.parseInput, value) else { return }
            var next = workspace.session
            next.parseInput = value
            next.parse()
            workspace.session = next
        }
        source = BasicAuthDiagnosticContent(input)
        header = BasicAuthDiagnosticContent(output)
        toParse = ToolActionButton("在解析中打开", symbol: "arrow.right.circle", style: .secondary) {
            workspace.session.transferGeneratedToParse()
        }
        toGenerate = ToolActionButton("用于生成", symbol: "arrow.left.circle", style: .secondary) {
            workspace.session.transferParsedToGenerate()
        }
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        document.wantsLayer = true
        input.onNaturalHeightChange = { [weak self] in self?.needsLayout = true }
        output.onNaturalHeightChange = { [weak self] in self?.needsLayout = true }
        results.onHeightChange = { [weak self] in self?.needsLayout = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        let generating = mode == .generate
        credentials.username.setLive(live && generating)
        credentials.password.setLive(live && generating)
        output.setLive(live && generating)
        input.textView.isEditable = live && !generating
        input.textView.isSelectable = live && !generating
        results.conceal()
    }

    func clear() {
        credentials.clear()
        output.display("")
        clearParse()
    }

    private func clearParse() {
        input.clear()
        results.display(nil)
        source.showError(nil)
    }

    func display(_ session: BasicAuthWorkspaceSession, live: Bool) {
        let changed = mode != session.mode
        let refocus = changed && mode != nil && live
        if changed {
            setLive(false)
            if refocus { owner?.settleContent(document) }
            document.subviews.forEach { $0.removeFromSuperview() }
            mode = session.mode
            if session.mode == .generate {
                document.addSubview(credentialsPanel)
                document.addSubview(headerPanel)
            } else {
                document.addSubview(inputPanel)
                document.addSubview(resultsPanel)
            }
            scroll.contentView.scroll(to: .zero)
        }
        // 模式切换时保留仓库中的草稿，离场的控件不再持有副本。
        switch session.mode {
        case .generate:
            if changed { clearParse() }
            username.display(session.username)
            credentials.password.display(session.password)
            let text = session.output
            header.showError(session.outputDiagnostic)
            output.setPlaceholder(session.outputPlaceholder)
            output.display(text)
            toParse.isEnabled = !text.isEmpty
            copy.isEnabled = !text.isEmpty
        case .parse:
            if changed {
                credentials.clear()
                header.showError(nil)
                output.display("")
            }
            input.display(session.parseInput)
            source.showError(session.parseError)
            results.display(session.parsedCredentials)
            toGenerate.isEnabled = session.parsedCredentials != nil
        }
        needsLayout = true
        if changed { setLive(live) }
        if refocus, let window, window.attachedSheet == nil, NSApp.modalWindow == nil,
           window.makeFirstResponder(focusField), let field = focusField as? NSTextField {
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
            AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
            username.setFocused(true)
        }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = scroll.contentSize.width
        layoutPanels(width: width)
        if width != scroll.contentSize.width { layoutPanels(width: scroll.contentSize.width) }
    }

    private func layoutPanels(width: CGFloat) {
        let inner = max(0, width - 2 * IndexPanelMetrics.contentPadding)
        var y: CGFloat = 0
        func place(_ panel: ToolPanelView, _ height: CGFloat) {
            panel.frame = NSRect(x: 0, y: y, width: width, height: ToolPanelView.height(forContent: height))
            y = panel.frame.maxY + ToolMetrics.Spacing.base
        }
        if mode == .generate {
            place(credentialsPanel, credentials.intrinsicContentSize.height)
            place(headerPanel, header.diagnosticHeight + output.naturalHeight(width: inner, minimum: 70))
        } else {
            place(inputPanel, source.diagnosticHeight + input.naturalHeight(width: inner, minimum: 84))
            place(resultsPanel, results.height(for: inner))
        }
        document.setFrameSize(NSSize(width: width, height: max(bounds.height, y - ToolMetrics.Spacing.base)))
    }
}

private final class BasicAuthDiagnosticContent: ToolDiagnosticPanelContent {
    private let content: NSView

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        content.frame = NSRect(x: 0, y: diagnosticHeight, width: bounds.width,
                               height: max(0, bounds.height - diagnosticHeight))
    }
}

private final class BasicAuthFields: ToolSurface {
    let username: ToolInputView
    let password: ToolSecureInput
    private let name = NSTextField.toolLabel("用户名", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private let secret = NSTextField.toolLabel("密码", font: ToolFonts.label, color: ToolPalette.textSecondary)

    init(workspace: BasicAuthToolWorkspaceModel) {
        username = ToolInputView("username") { workspace.session.username = $0 }
        password = ToolSecureInput("password") { workspace.session.password = $0 }
        super.init(frame: .zero)
        username.field.setAccessibilityLabel(name.stringValue)
        addSubview(name)
        addSubview(username)
        addSubview(secret)
        addSubview(password)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 2 * ToolMetrics.ControlHeight.field38 + 12)
    }

    func clear() {
        password.clear()
        let field = username.field
        if let editor = field.currentEditor(), window?.firstResponder === editor {
            window?.makeFirstResponder(nil)
        }
        username.display("")
        // 离焦后 cell 仍持有自己的编辑器，需同步丢弃文本与两个方向的撤销记录。
        (field.cell as? IndexPaddedTextFieldCell)?.fieldEditor(for: field)?.setStringWithoutUndoRegistration("")
    }

    override func layout() {
        super.layout()
        let height = ToolMetrics.ControlHeight.field38
        let width = min(420, max(0, bounds.width - 82))
        username.frame = NSRect(x: 82, y: 0, width: width, height: height)
        password.frame = username.frame.offsetBy(dx: 0, dy: height + 12)
        let h = name.intrinsicContentSize.height
        name.frame = NSRect(x: -2, y: username.frame.midY - h / 2, width: 70, height: h)
        secret.frame = name.frame.offsetBy(dx: 0, dy: height + 12)
    }
}

private final class BasicAuthResults: ToolSurface {
    var onHeightChange: (() -> Void)?
    private let empty = ToolResultStatus()
    private let username: BasicAuthResultRow
    private let password: BasicAuthResultRow
    private let line = ToolSurface()

    init(owner: BasicAuthPageController, workspace: BasicAuthToolWorkspaceModel) {
        username = BasicAuthResultRow("用户名", owner: owner)
        password = BasicAuthResultRow("密码", owner: owner, secret: { workspace.session.parsedCredentials?.password })
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        line.fill = ToolPalette.border
        password.onHeightChange = { [weak self] in self?.onHeightChange?() }
        empty.display(IndexEmptyStateCopy.autoParse("Basic Auth 请求头或 Base64 凭据"),
                      title: IndexEmptyStateCopy.noParsedResult, icon: "lock.shield")
        addSubview(empty)
        addSubview(username)
        addSubview(line)
        addSubview(password)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ credentials: BasicAuthCodec.Credentials?) {
        username.display(credentials?.username)
        password.display(credentials?.password)
        let absent = credentials == nil
        empty.isHidden = !absent
        username.isHidden = absent
        line.isHidden = absent
        password.isHidden = absent
        stroke = absent ? .clear : ToolPalette.border
        needsLayout = true
    }

    func conceal() { password.conceal() }

    func height(for width: CGFloat) -> CGFloat {
        if !empty.isHidden { return max(70, empty.intrinsicContentSize.height) }
        return username.height(for: width) + 1 + password.height(for: width)
    }

    override func layout() {
        super.layout()
        empty.frame = bounds
        guard empty.isHidden else { return }
        let w = bounds.width
        username.frame = NSRect(x: 0, y: 0, width: w, height: username.height(for: w))
        line.frame = NSRect(x: 0, y: username.frame.maxY, width: w, height: 1)
        password.frame = NSRect(x: 0, y: line.frame.maxY, width: w, height: password.height(for: w))
    }
}

private final class BasicAuthResultRow: ToolSurface {
    private let title: NSTextField
    private let value = ToolResultLabel(wrappingLabelWithString: "")
    private weak var owner: BasicAuthPageController?
    private let secret: (() -> String?)?
    private var revealed = false
    var onHeightChange: (() -> Void)?
    private lazy var eye = ToolActionButton("显示密码", symbol: "eye", style: .icon) { [weak self] in
        self?.toggle()
    }
    private lazy var copy: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self, !self.isHiddenOrHasHiddenAncestor, self.secret == nil || self.revealed else { return }
        self.owner?.copyText(self.value.stringValue, from: self.copy)
    }

    init(_ name: String, owner: BasicAuthPageController, secret: (() -> String?)? = nil) {
        self.owner = owner
        self.secret = secret
        title = .toolLabel(name, font: ToolFonts.monoLabel, color: ToolPalette.accentHover)
        super.init(frame: .zero)
        value.font = ToolFonts.monoLabel
        value.textColor = ToolPalette.textSecondary
        value.lineBreakMode = .byCharWrapping
        value.maximumNumberOfLines = 0
        value.setAccessibilityLabel(name)
        copy.setAccessibilityIdentifier(secret == nil ? "basic.username.copy" : "basic.password.copy")
        addSubview(title)
        addSubview(value)
        addSubview(copy)
        if secret != nil { addSubview(eye) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String?) {
        revealed = false
        update(text)
    }

    func conceal() {
        value.isSelectable = false
        guard revealed else { return }
        revealed = false
        update(secret?())
        onHeightChange?()
    }

    private func toggle() {
        guard !isHiddenOrHasHiddenAncestor, let text = secret?() else { return }
        revealed.toggle()
        update(text)
        onHeightChange?()
    }

    private func update(_ text: String?) {
        let hidden = secret != nil && !revealed
        if let editor = value.currentEditor(), window?.firstResponder === editor {
            window?.makeFirstResponder(nil)
        }
        let visible = text.map { $0.isEmpty ? "（空）" : $0 } ?? ""
        value.stringValue = hidden ? "••••••••" : visible
        value.isSelectable = !hidden && owner?.entryGeneration != 0
        copy.isHidden = hidden
        copy.isEnabled = !hidden && text?.isEmpty == false
        if hidden { copy.resetCopyFeedback() }
        if secret != nil {
            eye.image = NSImage(systemSymbolName: revealed ? "eye.slash" : "eye", accessibilityDescription: nil)
            eye.setActionLabel(revealed ? "隐藏密码" : "显示密码")
            eye.isEnabled = text != nil
        }
        needsLayout = true
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        max(1, width - 13 - 70 - 12 - 13 - (secret == nil ? 36 : 72))
    }

    func height(for width: CGFloat) -> CGFloat {
        value.preferredMaxLayoutWidth = textWidth(width)
        return max(24, ceil(value.intrinsicContentSize.height)) + 18
    }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 11, y: 9, width: 70, height: title.intrinsicContentSize.height)
        value.frame = NSRect(x: 93, y: 9, width: textWidth(bounds.width), height: max(0, bounds.height - 18))
        let x = bounds.width - 37
        copy.frame = NSRect(x: x - (secret == nil ? 0 : 36), y: 9, width: 24, height: 24)
        if secret != nil { eye.frame = NSRect(x: x, y: 9, width: 24, height: 24) }
    }
}
