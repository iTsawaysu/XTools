import XToolsCore
import AppKit
import Combine

typealias CaseConversionStyleRow = (label: String, value: String)

typealias CaseConversionStyleRenderer = @Sendable (
    _ input: String
) -> [CaseConversionStyleRow]

typealias CaseConversionBackgroundRenderer = @Sendable (
    _ input: String
) async -> [CaseConversionStyleRow]

/// 大小写转换工作台模型：套用同域 IndexConverterToolWorkspaceModel 的完整
/// 方案（4KB 同步阈值 + 后台执行 + 防抖 + 过期结果丢弃）。阈值/防抖直接
/// 引用转换族的校准常量，不另立档位——大小写转换的整串分词 + 8 路拼接
/// 与 StringObfuscator 的单遍线性扫描不同量级（1MB 输入实测 215–264ms
/// 主线程），适合保守的 4KB 边界。
@MainActor
final class CaseConverterToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "case-converter"

    static let synchronousInputByteLimit = IndexConverterToolWorkspaceModel.defaultSynchronousInputByteLimit
    static let backgroundDebounce = IndexConverterToolWorkspaceModel.defaultBackgroundDebounce

    static let key = ToolWorkspaceKey<CaseConverterToolWorkspaceModel>(toolID: toolID) { _ in
        CaseConverterToolWorkspaceModel()
    }

    @Published var text = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(text, oldValue) else { return }
            refresh()
        }
    }
    @Published private(set) var styles: [CaseConversionStyleRow] = []
    @Published private(set) var isProcessing = false

    private let synchronousInputByteLimit: Int
    private let backgroundDebounce: Duration
    private let renderer: CaseConversionStyleRenderer
    private let backgroundRenderer: CaseConversionBackgroundRenderer
    private let workGate = AsyncWorkGate()

    init(
        synchronousInputByteLimit: Int = CaseConverterToolWorkspaceModel.synchronousInputByteLimit,
        backgroundDebounce: Duration = CaseConverterToolWorkspaceModel.backgroundDebounce,
        renderer: @escaping CaseConversionStyleRenderer = CaseConversion.styles,
        backgroundRenderer: CaseConversionBackgroundRenderer? = nil
    ) {
        self.synchronousInputByteLimit = synchronousInputByteLimit
        self.backgroundDebounce = backgroundDebounce
        self.renderer = renderer
        let capturedRenderer = renderer
        self.backgroundRenderer = backgroundRenderer ?? { input in
            await Task.detached(priority: .userInitiated) {
                capturedRenderer(input)
            }.value
        }
    }

    private func refresh() {
        workGate.invalidate()

        guard !text.isEmpty else {
            styles = []
            isProcessing = false
            return
        }

        guard text.utf8.count > synchronousInputByteLimit else {
            // 小输入同步即时：交互与既有行为一致，避免每帧 body 重算即可。
            styles = renderer(text)
            isProcessing = false
            return
        }

        styles = []
        isProcessing = true
        scheduleBackgroundRender(for: text)
    }

    private func scheduleBackgroundRender(for input: String) {
        let debounce = backgroundDebounce
        let backgroundRenderer = backgroundRenderer
        let token = workGate.token

        workGate.schedule(debounce: debounce) { [weak self] in
            guard let self, self.workGate.isCurrent(token) else { return }

            let styles = await backgroundRenderer(input)

            guard self.workGate.isCurrent(token) else { return }
            self.styles = styles
            self.isProcessing = false
        }
    }
}

final class CaseConverterPageController: ToolPageController {
    private let workspace: CaseConverterToolWorkspaceModel
    private lazy var editor = ToolTextEditor(
        placeholder: "输入文本，自动转换所有格式…", semantic: .longTextNaturalInput
    ) { [weak self] text in
        guard let self, self.entryGeneration > 0 else { return }
        if !ExactUTF8Identity.isExactlyEqual(text, self.workspace.text) { self.workspace.text = text }
    }
    override var initialFocus: NSView? { editor.textView }

    init(workspace: CaseConverterToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("大小写转换", subtitle: "在 camelCase、snake_case、kebab-case 等之间转换。",
                                semantic: .longTextNaturalInput)
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [workspace] in
            workspace.text = ""
        }
        page.addNaturalInput(editor, minimum: 76, accessory: clear)
        let results = ToolKeyValueResults(layout: .table, controller: self)
        let actions = CaseResultActions(controller: self, workspace: workspace)
        page.addResults("转换结果", results, accessory: actions)
        view = page
        workspace.$text.sink { [weak editor, weak clear] text in
            editor?.display(text)
            clear?.isEnabled = !text.isEmpty
        }.store(in: &observations)
        workspace.$styles.combineLatest(workspace.$isProcessing)
            .sink { [weak results, weak actions] rows, processing in
                actions?.display(processing: processing, canCopy: !rows.isEmpty)
                results?.display(rows, empty: processing ? "正在转换…" : IndexEmptyStateCopy.autoShow("文本"))
            }.store(in: &observations)
    }
}

private final class CaseResultActions: ToolSurface {
    private let spinner = NSProgressIndicator()
    private let status = NSTextField.toolLabel("正在转换…", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private weak var controller: CaseConverterPageController?
    private let workspace: CaseConverterToolWorkspaceModel
    private lazy var copyAll: ToolActionButton = ToolActionButton("全部复制", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        guard let self else { return }
        // 保持一行一种结果，按需拼接，标签不写入剪贴板。
        self.controller?.copyText(self.workspace.styles.map(\.value).joined(separator: "\n"), from: self.copyAll)
    }

    init(controller: CaseConverterPageController, workspace: CaseConverterToolWorkspaceModel) {
        self.controller = controller
        self.workspace = workspace
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.frame = NSRect(x: 0, y: 7, width: 14, height: 14)
        spinner.setAccessibilityLabel("正在转换…")
        status.frame = NSRect(x: 20, y: 7, width: 60, height: 14)
        copyAll.frame = NSRect(origin: NSPoint(x: 88, y: 0), size: copyAll.intrinsicContentSize)
        addSubview(spinner)
        addSubview(status)
        addSubview(copyAll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: copyAll.frame.maxX, height: 28) }

    func display(processing: Bool, canCopy: Bool) {
        status.isHidden = !processing
        spinner.isHidden = !processing
        if processing { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        copyAll.isEnabled = canCopy
    }
}
