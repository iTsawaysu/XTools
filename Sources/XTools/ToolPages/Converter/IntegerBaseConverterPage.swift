import XToolsCore
import AppKit
import Combine

typealias IntegerBasePreparedRenderer = @Sendable (
    _ prepared: IntegerBaseConverter.PreparedInput
) -> IntegerBaseConverter.Conversions

typealias IntegerBaseBackgroundRenderer = @Sendable (
    _ prepared: IntegerBaseConverter.PreparedInput
) async -> IntegerBaseConverter.Conversions

@MainActor
final class IntegerBaseToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "integer-base-converter"

    static let key = ToolWorkspaceKey<IntegerBaseToolWorkspaceModel>(toolID: toolID) { preferences in
        IntegerBaseToolWorkspaceModel(preferences: preferences)
    }

    @Published var base: String {
        didSet {
            preferences.set(base, for: TextDevelopmentToolPreferenceKeys.integerBase)
            refresh()
        }
    }
    @Published var input = "" {
        didSet { refresh() }
    }
    @Published private(set) var conversions: IntegerBaseConverter.Conversions?
    @Published private(set) var error: String?
    @Published private(set) var isProcessing = false

    private let preferences: ToolPreferenceStore
    private let synchronousDigitLimit: Int
    private var backgroundDebounce: InputDebounce
    private let renderer: IntegerBasePreparedRenderer
    private let backgroundRenderer: IntegerBaseBackgroundRenderer
    private let workGate = AsyncWorkGate()

    init(
        preferences: ToolPreferenceStore,
        synchronousDigitLimit: Int = 128,
        backgroundDebounce: Duration = IndexDebouncer.keystrokeDebounce,
        renderer: @escaping IntegerBasePreparedRenderer = IntegerBaseConverter.conversions(from:),
        backgroundRenderer: IntegerBaseBackgroundRenderer? = nil
    ) {
        self.preferences = preferences
        self.synchronousDigitLimit = synchronousDigitLimit
        self.backgroundDebounce = InputDebounce(backgroundDebounce)
        self.renderer = renderer
        self.backgroundRenderer = backgroundRenderer ?? { prepared in
            await Task.detached(priority: .userInitiated) {
                IntegerBaseConverter.conversions(from: prepared)
            }.value
        }
        base = preferences.value(for: TextDevelopmentToolPreferenceKeys.integerBase)
    }

    func clear() {
        input = ""
    }

    private func refresh() {
        workGate.invalidate()

        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            conversions = nil
            error = nil
            isProcessing = false
            return
        }

        guard let fromBase = Int(base) else {
            conversions = nil
            error = IntegerBaseConverter.ValidationIssue.unsupportedBase.errorDescription
            isProcessing = false
            return
        }

        let prepared: IntegerBaseConverter.PreparedInput
        do {
            prepared = try IntegerBaseConverter.prepare(input: input, fromBase: fromBase)
        } catch let issue as IntegerBaseConverter.ValidationIssue {
            conversions = nil
            error = issue.errorDescription
            isProcessing = false
            return
        } catch {
            conversions = nil
            self.error = "无法转换当前输入。"
            isProcessing = false
            return
        }

        error = nil
        if prepared.digitCount <= synchronousDigitLimit {
            conversions = renderer(prepared)
            isProcessing = false
            return
        }

        conversions = nil
        isProcessing = true
        let token = workGate.token
        workGate.schedule(debounce: backgroundDebounce.delay()) { [weak self] in
            guard let self, self.workGate.isCurrent(token) else { return }
            let result = await backgroundRenderer(prepared)
            guard self.workGate.isCurrent(token) else { return }
            self.conversions = result
            self.error = nil
            self.isProcessing = false
        }
    }
}

final class IntegerBasePageController: ToolPageController {
    private let workspace: IntegerBaseToolWorkspaceModel
    private let input: ToolInputView
    override var initialFocus: NSView? { input.field }
    override func didFocusField() { input.setFocused(true) }

    init(workspace: IntegerBaseToolWorkspaceModel) {
        self.workspace = workspace
        input = ToolInputView("输入数值…") {
            if !ExactUTF8Identity.isExactlyEqual(workspace.input, $0) { workspace.input = $0 }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("进制转换", subtitle: "在二进制、八进制、十进制、十六进制之间转换。",
                                semantic: .naturalHeightShortResultPanel)
        let items = IntegerBaseConverter.InputBase.allCases.map { base in
            let label: String
            switch base {
            case .binary: label = "二进制"
            case .octal: label = "八进制"
            case .decimal: label = "十进制"
            case .hexadecimal: label = "十六进制"
            }
            return (String(base.rawValue), label)
        }
        let options = NumberConversionOptions(label: "输入进制", items: items) { [workspace] id in
            if workspace.base != id { workspace.base = id }
        }
        page.addSection(options, height: options.intrinsicContentSize.height)
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [workspace] in
            workspace.clear()
        }
        page.addSection(ToolPanelView("输入数值", content: input, accessory: clear)) { [input] width in
            ToolPanelView.height(forContent: input.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        let results = IntegerBaseResults(owner: self)
        page.addSection(ToolPanelView("各进制结果", content: results)) { width in
            ToolPanelView.height(forContent: results.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        view = page
        workspace.$base.sink { [weak self, weak options] base in
            options?.select(base, reduceMotion: self?.reduceMotion ?? true)
        }.store(in: &observations)
        workspace.$input.combineLatest(workspace.$error).sink { [weak input, weak clear] text, error in
            input?.display(text)
            clear?.isEnabled = !text.isEmpty || error != nil
        }.store(in: &observations)
        workspace.$conversions.combineLatest(workspace.$error, workspace.$isProcessing)
            .sink { [weak input, weak results, weak page] values, error, busy in
                if input?.error != error { input?.error = error }
                results?.display(values, error: error, busy: busy)
                page?.needsLayout = true
            }.store(in: &observations)
    }
}

private final class IntegerBaseResults: ToolSurface {
    private let status = ToolResultStatus()
    private let rows: [NumberConversionValue]

    init(owner: ToolPageController) {
        rows = ["二进制 (2)", "八进制 (8)", "十进制 (10)", "十六进制 (16)"].map {
            NumberConversionValue(key: $0, owner: owner)
        }
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        addSubview(status)
        for row in rows { addSubview(row) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ values: IntegerBaseConverter.Conversions?, error: String?, busy: Bool) {
        let hasRows = !busy && error == nil && values != nil
        status.isHidden = hasRows
        stroke = hasRows ? ToolPalette.border : .clear
        for row in rows { row.isHidden = !hasRows }
        if busy {
            status.display("正在换算…", busy: true)
        } else if let error {
            status.display(error, title: "无法换算", icon: "exclamationmark.triangle")
        } else if let values {
            status.display("")
            for (row, number) in zip(rows, [values.binary, values.octal, values.decimal, values.hex]) {
                row.display(number)
            }
        } else {
            status.display(IndexEmptyStateCopy.autoCalculate("数值"))
        }
        needsLayout = true
        needsDisplay = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if !status.isHidden { return status.intrinsicContentSize.height }
        return rows.reduce(CGFloat(rows.count - 1)) { $0 + $1.height(forWidth: width) }
    }

    override func layout() {
        super.layout()
        status.frame = bounds
        guard status.isHidden else { return }
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: row.height(forWidth: bounds.width))
            y = row.frame.maxY + 1
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard status.isHidden else { return }
        ToolPalette.border.setFill()
        for row in rows.dropFirst() {
            NSRect(x: 0, y: row.frame.minY - 1, width: bounds.width, height: 1).fill()
        }
    }
}
