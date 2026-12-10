import XToolsCore
import AppKit
import Combine

@MainActor
final class UserAgentToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "useragent-parser"

    static let key = ToolWorkspaceKey<UserAgentToolWorkspaceModel>(toolID: toolID) { _ in
        UserAgentToolWorkspaceModel()
    }

    @Published var input = "" {
        didSet {
            if !ExactUTF8Identity.isExactlyEqual(input, oldValue) { parse() }
        }
    }
    @Published private(set) var result: UserAgentParser.Result?
    @Published private(set) var error: String?

    var browser: String { result?.browser ?? "" }

    var hasAnyContent: Bool {
        !input.isEmpty
            || result != nil
            || error != nil
    }

    func clear() {
        input = ""
    }

    func parse() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = UserAgentParser.parse(trimmed)
        let issue = trimmed.isEmpty || parsed != nil ? nil
            : UserAgentParser.validationIssue(trimmed)?.errorDescription ?? "User-Agent 结构无效。"
        // 连续编辑同一种错误时保留提示，避免反复关闭弹窗或重复播报。
        if result != parsed { result = parsed }
        if error != issue { error = issue }
    }
}

final class UserAgentParserPageController: ToolPageController {
    private let workspace: UserAgentToolWorkspaceModel
    private lazy var editor = ToolTextEditor(
        placeholder: "粘贴 User-Agent 字符串…", semantic: .longTextNaturalInput
    ) { [weak self] text in
        guard let self, self.entryGeneration > 0 else { return }
        if !ExactUTF8Identity.isExactlyEqual(text, self.workspace.input) { self.workspace.input = text }
    }

    init(workspace: UserAgentToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView(
            "User-Agent 解析", subtitle: "本地尽力识别浏览器、操作系统与设备类型，仅供调试，不用于能力判断或安全决策。",
            semantic: .longTextNaturalInput
        )
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary, action: workspace.clear)
        let input = UserAgentInput(editor: editor)
        let panel = ToolPanelView("输入", content: input, accessory: clear)
        editor.onNaturalHeightChange = { [weak page] in page?.needsLayout = true }
        page.addSection(panel) { width in
            let available = width - 2 * IndexPanelMetrics.contentPadding
            return ToolPanelView.height(forContent: input.height(for: available))
        }
        let results = ToolKeyValueResults(layout: .list, controller: self)
        page.addResults("解析结果", results)
        view = page
        setEditingEnabled(entryGeneration > 0)
        workspace.$input.sink { [weak editor] text in editor?.display(text) }.store(in: &observations)
        workspace.$input.combineLatest(workspace.$result, workspace.$error)
            .sink { [weak clear] input, result, error in
                clear?.isEnabled = !input.isEmpty || result != nil || error != nil
            }.store(in: &observations)
        workspace.$error.sink { [weak self, weak page, weak panel, weak input] error in
            guard let self, let input else { return }
            if let error, input.diagnostic == nil, self.entryGeneration > 0 {
                self.toastCenter?.announce(error)
            }
            input.display(error)
            panel?.stroke = error == nil ? .clear : ToolPalette.error.withAlphaComponent(0.55)
            panel?.strokeWidth = error == nil ? 0.5 : 1
            page?.needsLayout = true
        }.store(in: &observations)
        workspace.$result.combineLatest(workspace.$error)
            .sink { [weak results] result, error in
                if let result {
                    results?.display([
                        ("浏览器", result.browser), ("浏览器版本", result.browserVersion),
                        ("操作系统", result.os), ("系统版本", result.osVersion), ("设备类型", result.device)
                    ])
                } else {
                    results?.display([], empty: error == nil ? IndexEmptyStateCopy.noParsedResult : "无法解析此 User-Agent",
                                     explanation: error ?? IndexEmptyStateCopy.autoShow("User-Agent"),
                                     symbol: error == nil ? "globe" : "exclamationmark.triangle")
                }
            }.store(in: &observations)
    }

    // 此工具默认不抢焦点，仍需在停靠时关闭编辑器。
    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        if isViewLoaded { setEditingEnabled(generation > 0) }
    }

    private func setEditingEnabled(_ enabled: Bool) {
        editor.textView.isEditable = enabled
        editor.textView.isSelectable = enabled
    }
}

private final class UserAgentInput: ToolSurface {
    private let editor: ToolTextEditor
    private(set) var diagnostic: ToolInputDiagnostic?

    init(editor: ToolTextEditor) {
        self.editor = editor
        super.init(frame: .zero)
        addSubview(editor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ error: String?) {
        diagnostic?.closeDetails()
        if let error {
            let banner = diagnostic ?? ToolInputDiagnostic()
            banner.display(error)
            if banner.superview == nil { addSubview(banner, positioned: .below, relativeTo: editor) }
            diagnostic = banner
        } else {
            diagnostic?.removeFromSuperview()
            diagnostic = nil
        }
        needsLayout = true
    }

    private var bannerHeight: CGFloat { diagnostic == nil ? 0 : ToolInputDiagnostic.height }

    func height(for width: CGFloat) -> CGFloat {
        bannerHeight + editor.naturalHeight(width: width, minimum: 80)
    }

    override func layout() {
        super.layout()
        diagnostic?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bannerHeight)
        editor.frame = NSRect(x: 0, y: bannerHeight, width: bounds.width,
                              height: max(0, bounds.height - bannerHeight))
    }
}
