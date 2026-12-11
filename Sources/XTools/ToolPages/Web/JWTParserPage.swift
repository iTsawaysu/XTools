import XToolsCore
import AppKit
import Combine

@MainActor
final class JWTToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "jwt-parser"

    static let key = ToolWorkspaceKey<JWTToolWorkspaceModel>(toolID: toolID) { _ in
        JWTToolWorkspaceModel()
    }

    @Published var session: JWTWorkspaceSession {
        didSet {
            // 双向转交已经生成或解析了目标内容。其余输入变更按实际字节重新计算。
            guard session.mode == oldValue.mode else { return }
            switch session.mode {
            case .generate:
                if session.generateAlgorithm != oldValue.generateAlgorithm
                    || session.generateSecretEncoding != oldValue.generateSecretEncoding
                    || !session.generatePayload.utf8.elementsEqual(oldValue.generatePayload.utf8)
                    || !session.generateSecret.utf8.elementsEqual(oldValue.generateSecret.utf8) {
                    session.refreshGeneration()
                }
            case .parse:
                if !session.parseInput.utf8.elementsEqual(oldValue.parseInput.utf8) {
                    session.parse()
                } else if session.parseSecretEncoding != oldValue.parseSecretEncoding
                            || !session.parseSecret.utf8.elementsEqual(oldValue.parseSecret.utf8) {
                    session.verify()
                }
            }
        }
    }

    init(session: JWTWorkspaceSession = JWTWorkspaceSession()) {
        self.session = session
    }
}

final class JWTPageController: ToolPageController {
    private let workspace: JWTToolWorkspaceModel
    private let page = ToolPageView("JWT", subtitle: "生成、解析并执行有限的本地 JWT 检查，所有处理均在本地完成。",
                                    semantic: .structuredOutputReading)
    private let body = ToolSurface()
    private var form: JWTForm?
    private var state = JWTLocalCheckDisclosureState()
    private var showsClaims = false
    private lazy var bar = IndexGenerateParseModeBar(onClearAll: { [weak self] in
        guard let self else { return }
        self.state.reset()
        self.showsClaims = false
        self.form?.clear()
        self.workspace.session.clearAll()
    }) { [workspace] mode in
        let next: JWTWorkspaceSession.Mode = mode == .generate ? .generate : .parse
        if next != workspace.session.mode { workspace.session.mode = next }
    }

    init(workspace: JWTToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var initialFocus: NSView? { form?.input.textView }

    override func loadView() {
        view = page
        page.addSection(bar) { [bar] in bar.height(for: $0) }
        page.addSection(body) { [weak self] in self?.form?.height(for: $0) ?? 0 }
        workspace.session.refreshGeneration()
        workspace.$session.sink { [weak self] in self?.render($0) }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        form?.setLive(generation > 0)
    }

    private func render(_ session: JWTWorkspaceSession) {
        let changed = form?.mode != session.mode
        if changed {
            let replacing = form != nil
            form?.setLive(false)
            form?.removeFromSuperview()
            let next = JWTForm(mode: session.mode, workspace: workspace, owner: self)
            form = next
            next.frame = body.bounds
            next.autoresizingMask = [.width, .height]
            body.addSubview(next)
            next.setLive(entryGeneration > 0)
            if replacing && entryGeneration > 0 {
                settleContent(next)
                requestFocus()
            }
        }
        bar.display(session.mode == .generate ? .generate : .parse, clearAllDisabled: !session.hasAnyContent,
                    reduceMotion: reduceMotion)
        if session.mode == .parse {
            let status = JWTCheckStatus(session: session)
            state.prepare(hasSecret: !session.parseSecret.isEmpty, hasPresentation: session.localCheckPresentation != nil,
                          issueID: status.localCheckAttentionID)
            if session.transferError != nil && workspace.session.transferError != session.transferError { state.reveal() }
            form?.displayCheck(session, summary: status.localCheckCollapsedSummary, expanded: state.isExpanded,
                               claims: showsClaims, reduceMotion: reduceMotion)
        }
        form?.display(session, reduceMotion: reduceMotion)
        page.needsLayout = true
    }

    fileprivate func toggleDisclosure() {
        state.userToggle()
        render(workspace.session)
    }

    fileprivate func selectClaims(_ show: Bool) {
        showsClaims = show
        render(workspace.session)
    }

    fileprivate func transfer() {
        var session = workspace.session
        if session.mode == .generate {
            guard !session.generatedToken.isEmpty else { return }
            session.transferGeneratedToParse()
            state.revealForExplicitTransfer(issueID: JWTCheckStatus(session: session).localCheckAttentionID)
        } else {
            session.transferParsedToGenerate()
            if session.transferError != nil { state.reveal() }
        }
        workspace.session = session
    }
}

private struct JWTCheckStatus {
    let session: JWTWorkspaceSession

    var localCheckCollapsedSummary: String {
        if let presentation = session.localCheckPresentation {
            return presentation.summaryText
        }
        if session.parseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "输入 JWT 后可检查签名与时间声明"
        }
        return "等待可解码的 JWT"
    }

    var localCheckAttentionID: String? {
        guard let presentation = session.localCheckPresentation else {
            return nil
        }

        var components: [String] = []
        if localCheckNeedsAttention(presentation.signature.status) {
            components.append("signature:\(presentation.signature.title):\(presentation.signature.message)")
        }
        if localCheckNeedsAttention(presentation.timeClaims.status) {
            components.append("time:\(presentation.timeClaims.title):\(presentation.timeClaims.message)")
        }
        components.append(contentsOf: presentation.details.compactMap { detail in
            guard verificationNeedsAttention(detail.status) else { return nil }
            return "detail:\(detail.name):\(detail.message):\(String(reflecting: detail.status))"
        })
        return components.isEmpty ? nil : components.joined(separator: "|")
    }

    private func localCheckNeedsAttention(
        _ status: JWTWorkspaceSession.LocalCheckPresentation.Axis.Status
    ) -> Bool {
        status == .warning || status == .failed
    }

    private func verificationNeedsAttention(_ status: JWTVerifier.VerificationItem.Status) -> Bool {
        status == .warning || status == .failed
    }

}

/// 当前模式独占编辑器和密钥框，切换时只保留工作区中的草稿。
private final class JWTForm: ToolSurface {
    let mode: JWTWorkspaceSession.Mode
    let input: ToolTextEditor
    private let config: JWTSecretSection
    private let header = ToolTextOutput(placeholder: "Header 将显示在这里", semantic: .structuredOutputReading, json: true)
    private let result: ToolTextOutput
    private let inputBox: JWTField
    private let headerBox: JWTField
    private let copyHeader: ToolActionButton
    private let copyResult: ToolActionButton
    private let transfer: ToolActionButton
    private let configPanel: ToolPanelView
    private let headerPanel: NSView
    private let inputPanel: ToolPanelView
    private let resultPanel: NSView
    private var decodedPanel: ToolPanelView?
    private var presentation: NumberConversionOptions?
    private var claims: JWTResultDetails?
    private var disclaimer: NSTextField?
    private var disclosure: ToolActionButton?
    private var summary: NSTextField?
    private var checks: JWTResultDetails?
    private var live = false
    private var expanded = false
    private var usingClaims = false

    init(mode: JWTWorkspaceSession.Mode, workspace: JWTToolWorkspaceModel, owner: JWTPageController) {
        self.mode = mode
        let generating = mode == .generate
        config = JWTSecretSection(generating: generating, workspace: workspace)
        configPanel = ToolPanelView("签名配置", content: config)
        input = ToolTextEditor(placeholder: generating ? #"例如 {"sub":"1234567890"}"# : "粘贴 JWT（eyJ...）",
                               semantic: .longTextNaturalInput) { value in
            if generating { workspace.session.generatePayload = value }
            else { workspace.session.parseInput = value }
        }
        inputBox = JWTField(input)
        inputPanel = ToolPanelView(generating ? "Payload" : "JWT", content: inputBox)
        result = ToolTextOutput(placeholder: generating ? "填写有效 Payload 和 Secret 后自动生成" : IndexEmptyStateCopy.notAvailable,
                                semantic: .structuredOutputReading, json: !generating)
        headerBox = JWTField(header)
        func copy(_ output: ToolTextOutput, label: String) -> ToolActionButton {
            weak var reference: ToolActionButton?
            let button = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: generating ? .secondary : .icon) {
                [weak owner, weak output] in
                guard let output, let button = reference else { return }
                owner?.copyText(output.textView.string, from: button)
            }
            button.setActionLabel(label)
            reference = button
            return button
        }
        copyHeader = copy(header, label: "复制 Header")
        copyResult = copy(result, label: generating ? "复制 JWT" : "复制 Payload")
        transfer = ToolActionButton(generating ? "在解析中检查" : "用于生成",
                                    symbol: generating ? "arrow.right.circle" : "arrow.left.circle",
                                    style: .secondary) { [weak owner] in owner?.transfer() }
        if generating {
            headerPanel = ToolPanelView("Header", content: headerBox, accessory: copyHeader)
            let actions = ToolButtonStrip()
            actions.addSubview(transfer)
            actions.addSubview(copyResult)
            resultPanel = ToolPanelView("JWT", content: result, accessory: actions)
        } else {
            let selector = NumberConversionOptions(items: [("json", "JSON"), ("claims", "声明（Claims）")], compact: true) {
                [weak owner] in owner?.selectClaims($0 == "claims")
            }
            presentation = selector
            headerPanel = JWTDecodedField("Header", content: headerBox, copy: copyHeader)
            resultPanel = JWTDecodedField("Payload", content: result, copy: copyResult, selector: selector)
        }
        super.init(frame: .zero)
        addSubview(inputPanel)
        if generating {
            addSubview(configPanel)
            addSubview(headerPanel)
            addSubview(resultPanel)
        } else {
            header.setPlaceholder(IndexEmptyStateCopy.notAvailable)
            let decoded = ToolSurface()
            let panel = ToolPanelView("解码结果", content: decoded)
            decodedPanel = panel
            addSubview(panel)
            decoded.addSubview(headerPanel)
            decoded.addSubview(resultPanel)
            let insights = JWTResultDetails(frame: .zero)
            claims = insights
            resultPanel.addSubview(insights)
            let warning = JWTSecretSection.caption("Header 和 Payload 仅为解码内容，不代表可信输入或具体应用会接受此 Token。")
            disclaimer = warning
            addSubview(warning)
            let toggle = ToolActionButton("本地检查（可选）", symbol: "chevron.right", style: .quiet) {
                [weak owner] in owner?.toggleDisclosure()
            }
            let hint = JWTSecretSection.caption("")
            let details = JWTResultDetails(frame: .zero)
            disclosure = toggle
            summary = hint
            checks = details
            for item in [toggle, hint, transfer, config, details] as [NSView] { addSubview(item) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ value: Bool) {
        live = value
        config.secret.setLive(live && (mode == .generate || expanded))
        input.textView.isEditable = live
        input.textView.isSelectable = live
        header.setLive(live)
        result.setLive(live && !usingClaims)
    }

    func clear() {
        config.secret.clear()
        input.clear()
    }

    func display(_ session: JWTWorkspaceSession, reduceMotion: Bool) {
        let generating = mode == .generate
        config.display(session, reduceMotion: reduceMotion)
        input.display(generating ? session.generatePayload : session.parseInput)
        inputBox.showError(generating ? session.generationPayloadError : session.parseError)
        header.display(generating ? session.generatedHeader : session.parsedHeader)
        headerBox.showError(generating ? session.generationHeaderError : nil)
        result.display(generating ? session.generatedToken : session.parsedPayload)
        copyHeader.isEnabled = !header.textView.string.isEmpty
        copyResult.isEnabled = !result.textView.string.isEmpty
        transfer.isEnabled = copyResult.isEnabled && (generating || copyHeader.isEnabled)
        needsLayout = true
    }

    func displayCheck(_ session: JWTWorkspaceSession, summary hint: String, expanded: Bool,
                      claims showClaims: Bool, reduceMotion: Bool) {
        self.expanded = expanded
        usingClaims = showClaims
        presentation?.select(showClaims ? "claims" : "json", reduceMotion: reduceMotion)
        result.isHidden = showClaims
        result.setLive(live && !showClaims)
        claims?.isHidden = !showClaims
        claims?.displayClaims(showClaims ? session.registeredClaimInsights : [], waiting: session.parsedPayload.isEmpty)
        disclosure?.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        disclosure?.setAccessibilityExpanded(expanded)
        summary?.stringValue = hint
        summary?.isHidden = expanded
        config.isHidden = !expanded
        config.secret.setLive(live && expanded)
        checks?.isHidden = !expanded
        checks?.displayCheck(expanded ? session.localCheckPresentation : nil)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, place: true)
    }

    func height(for width: CGFloat) -> CGFloat { arrange(width: width, place: false) }

    private func arrange(width: CGFloat, place: Bool) -> CGFloat {
        let inset = IndexPanelMetrics.contentPadding
        let inner = max(0, width - 2 * inset)
        let gap: CGFloat = 12
        var y: CGFloat = 0
        func row(_ view: NSView, _ height: CGFloat) {
            if place { view.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + gap
        }
        func panelHeight(_ height: CGFloat) -> CGFloat { ToolPanelView.height(forContent: height) }
        let minHeight: CGFloat = 84
        // 生成页并排放置两个面板，解析页的两个字段共用解码面板的内容区。
        let available = mode == .generate ? width : inner
        let stacked = available < ToolMetrics.Breakpoint.pairCollapseFormatter
        let pane = stacked ? available : (available - gap) / 2
        func pair(_ payload: NSView, at top: CGFloat, headerHeight: CGFloat, payloadHeight: CGFloat) -> CGFloat {
            let height = max(headerHeight, payloadHeight)
            if place {
                headerPanel.frame = NSRect(x: 0, y: top, width: pane, height: stacked ? headerHeight : height)
                payload.frame = NSRect(x: stacked ? 0 : pane + gap, y: stacked ? top + headerHeight + gap : top,
                                       width: pane, height: stacked ? payloadHeight : height)
            }
            return stacked ? headerHeight + gap + payloadHeight : height
        }
        if mode == .generate {
            row(configPanel, panelHeight(config.height(for: inner)))
            let column = max(0, pane - 2 * inset)
            let height = pair(inputPanel, at: y,
                              headerHeight: panelHeight(header.naturalHeight(width: column, minimum: minHeight) + headerBox.diagnosticHeight),
                              payloadHeight: panelHeight(input.naturalHeight(width: column, minimum: minHeight) + inputBox.diagnosticHeight))
            y += height + gap
            row(resultPanel, panelHeight(result.naturalHeight(width: inner, minimum: minHeight)))
        } else if let decodedPanel, let disclaimer, let disclosure, let summary, let checks {
            row(inputPanel, panelHeight(input.naturalHeight(width: inner, minimum: minHeight) + inputBox.diagnosticHeight))
            let right = usingClaims ? claims?.height(for: pane) ?? 0 : result.naturalHeight(width: pane, minimum: minHeight)
            let height = pair(resultPanel, at: 0,
                              headerHeight: JWTDecodedField.top + header.naturalHeight(width: pane, minimum: minHeight),
                              payloadHeight: JWTDecodedField.top + right)
            row(decodedPanel, panelHeight(height))
            if place {
                claims?.frame = NSRect(x: 0, y: JWTDecodedField.top, width: pane,
                                       height: max(0, resultPanel.bounds.height - JWTDecodedField.top))
            }
            row(disclaimer, JWTSecretSection.textHeight(disclaimer, width))
            let toggle = disclosure.intrinsicContentSize
            let size = transfer.intrinsicContentSize
            if place {
                disclosure.frame = NSRect(origin: NSPoint(x: 0, y: y), size: toggle)
                transfer.frame = NSRect(origin: NSPoint(x: max(0, width - size.width), y: y), size: size)
            }
            y += max(toggle.height, size.height) + 8
            if expanded {
                row(config, config.height(for: width))
                row(checks, checks.height(for: width))
            } else {
                row(summary, JWTSecretSection.textHeight(summary, width))
            }
        }
        return max(0, y - gap)
    }
}

private final class JWTDecodedField: ToolSurface {
    static let top: CGFloat = 38
    private let label: NSTextField
    private let content: NSView
    private let copy: ToolActionButton
    private let selector: NumberConversionOptions?

    init(_ name: String, content: NSView, copy: ToolActionButton, selector: NumberConversionOptions? = nil) {
        self.content = content
        self.copy = copy
        self.selector = selector
        label = .toolLabel(name, font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)
        super.init(frame: .zero)
        addSubview(label)
        addSubview(content)
        addSubview(copy)
        if let selector { addSubview(selector) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        copy.frame = NSRect(x: bounds.width - 24, y: 3, width: 24, height: 24)
        var end = copy.frame.minX - 6
        if let selector {
            end -= selector.intrinsicContentSize.width
            selector.frame = NSRect(origin: NSPoint(x: end, y: 0), size: selector.intrinsicContentSize)
        }
        label.frame = NSRect(x: 0, y: 7, width: max(0, end - 6), height: label.intrinsicContentSize.height)
        content.frame = NSRect(x: 0, y: Self.top, width: bounds.width, height: max(0, bounds.height - Self.top))
    }
}

private final class JWTField: ToolDiagnosticPanelContent {
    let field: NSView

    init(_ field: NSView) {
        self.field = field
        super.init(frame: .zero)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: diagnosticHeight, width: bounds.width, height: max(0, bounds.height - diagnosticHeight))
    }
}

private final class JWTSecretSection: ToolDiagnosticPanelContent {
    let secret: ToolSecureInput
    private let algorithm: NumberConversionOptions?
    private let encoding: NumberConversionOptions
    private let help = JWTSecretSection.caption("")

    init(generating: Bool, workspace: JWTToolWorkspaceModel) {
        let modes = [(JWTSecretEncoding.utf8.rawValue, "普通文本"), (JWTSecretEncoding.base64.rawValue, "Base64")]
        encoding = NumberConversionOptions(label: "密钥格式", items: modes) { value in
            guard let next = JWTSecretEncoding(rawValue: value) else { return }
            if generating { workspace.session.generateSecretEncoding = next }
            else { workspace.session.parseSecretEncoding = next }
        }
        if generating {
            algorithm = NumberConversionOptions(label: "算法", items: JWTAlgorithm.allCases.map { ($0.rawValue, $0.rawValue) }) {
                if let value = JWTAlgorithm(rawValue: $0) { workspace.session.generateAlgorithm = value }
            }
        } else { algorithm = nil }
        secret = ToolSecureInput(generating ? "输入 HMAC Secret" : "输入 HMAC Secret（用于 HS256/HS384/HS512）",
                                 secretNoun: "Secret") { value in
            if generating { workspace.session.generateSecret = value }
            else { workspace.session.parseSecret = value }
        }
        super.init(frame: .zero)
        if let algorithm { addSubview(algorithm) }
        addSubview(encoding)
        addSubview(secret)
        addSubview(help)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = ToolFonts.caption()
        label.textColor = ToolPalette.textSecondary
        return label
    }

    static func textHeight(_ label: NSTextField, _ width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10000)).height ?? 0)
    }

    func display(_ session: JWTWorkspaceSession, reduceMotion: Bool) {
        let generating = algorithm != nil
        let format = generating ? session.generateSecretEncoding : session.parseSecretEncoding
        algorithm?.select(session.generateAlgorithm.rawValue, reduceMotion: reduceMotion)
        encoding.select(format.rawValue, reduceMotion: reduceMotion)
        secret.display(generating ? session.generateSecret : session.parseSecret)
        help.stringValue = secretEncodingHelp(format)
        showError(generating ? session.generationSecretError : session.transferError)
        needsLayout = true
    }

    private func encodingFrame(for width: CGFloat) -> NSRect {
        let size = encoding.intrinsicContentSize
        let first = algorithm?.intrinsicContentSize ?? .zero
        let x = first.width > 0 ? first.width + 8 : 0
        let wrap = x > 0 && x + size.width > width
        return NSRect(origin: NSPoint(x: wrap ? 0 : x, y: diagnosticHeight + (wrap ? first.height + 8 : 0)), size: size)
    }

    func height(for width: CGFloat) -> CGFloat {
        encodingFrame(for: width).maxY + 24 + secret.intrinsicContentSize.height + Self.textHeight(help, width)
    }

    override func layout() {
        super.layout()
        if let algorithm {
            algorithm.frame = NSRect(origin: NSPoint(x: 0, y: diagnosticHeight), size: algorithm.intrinsicContentSize)
        }
        encoding.frame = encodingFrame(for: bounds.width)
        secret.frame = NSRect(x: 0, y: encoding.frame.maxY + 12, width: bounds.width, height: secret.intrinsicContentSize.height)
        help.frame = NSRect(x: 0, y: secret.frame.maxY + 12, width: bounds.width, height: Self.textHeight(help, bounds.width))
    }

    private func secretEncodingHelp(_ encoding: JWTSecretEncoding) -> String {
        switch encoding {
        case .utf8:
            return "常用：直接使用输入文本的 UTF-8 字节作为密钥。"
        case .base64:
            return "仅当其他系统提供的是 Base64 密钥时使用；签名或本地检查前会先解码为原始字节。"
        }
    }

}
