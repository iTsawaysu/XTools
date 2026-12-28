import AppKit
import XToolsCore

@MainActor
final class RomanNumeralToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "roman-numeral-converter"

    static let key = ToolWorkspaceKey<RomanNumeralToolWorkspaceModel>(toolID: toolID) { _ in
        RomanNumeralToolWorkspaceModel()
    }

    @ObservedState var mode = "toRoman" {
        didSet {
            guard mode != oldValue else { return }
            let next = ConverterModeBackfill.currentValidOutput(
                input: input, currentMode: oldValue, hasError: error != nil,
                isEmptyInput: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                convert: convert
            )
            input = next ?? input
        }
    }
    @ObservedState var input = "" {
        didSet {
            if mode == "toNum" {
                let uppercased = input.uppercased()
                if !ExactUTF8Identity.isExactlyEqual(input, uppercased) { input = uppercased }
            }
            validate()
        }
    }
    @ObservedState var error: String?
    @ObservedState private(set) var output: String?

    private func convert(_ value: String, mode: String) throws -> String {
        switch mode {
        case "toRoman": return try RomanNumeralConverter.validatedRoman(fromArabic: value)
        case "toNum": return String(try RomanNumeralConverter.validatedNumber(fromRoman: value))
        default: throw IndexConverterFailure.invalidInput
        }
    }

    private func validate() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = nil
            output = nil
            return
        }
        do {
            output = try convert(input, mode: mode)
            error = nil
        } catch let issue as RomanNumeralConverter.ValidationIssue {
            output = nil
            error = issue.errorDescription
        } catch {
            output = nil
            self.error = "罗马数字转换失败。"
        }
    }
}

final class RomanNumeralPageController: ToolPageController {
    private let workspace: RomanNumeralToolWorkspaceModel
    private let input: ToolInputView
    override var initialFocus: NSView? { input.field }
    override func didFocusField() { input.setFocused(true) }

    init(workspace: RomanNumeralToolWorkspaceModel) {
        self.workspace = workspace
        input = ToolInputView("例如 2024 或 MMXXIV") {
            if !ExactUTF8Identity.isExactlyEqual(workspace.input, $0) { workspace.input = $0 }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("罗马数字", subtitle: "阿拉伯数字与罗马数字互转。", semantic: .naturalHeightShortResultPanel)
        let options = NumberConversionOptions(items: [("toRoman", "数字 → 罗马"), ("toNum", "罗马 → 数字")]) { [workspace] id in
            if workspace.mode != id { workspace.mode = id }
        }
        page.addSection(options, height: options.intrinsicContentSize.height)
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [workspace] in
            workspace.input = ""
        }
        page.addSection(ToolPanelView("输入", content: input, accessory: clear)) { [input] width in
            ToolPanelView.height(forContent: input.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        let content = ToolSurface()
        let status = ToolResultStatus()
        let value = NumberConversionValue(owner: self)
        for child in [status as NSView, value] {
            child.autoresizingMask = [.width, .height]
            content.addSubview(child)
        }
        let result = ToolPanelView("结果", content: content)
        page.addSection(result, height: ToolPanelView.height(forContent: 96))
        view = page
        workspace.$mode.sink { [weak self, weak options] mode in
            options?.select(mode, reduceMotion: self?.reduceMotion ?? true)
        }.store(in: &observations)
        workspace.$input.sink { [weak input, weak clear] text in
            input?.display(text)
            clear?.isEnabled = !text.isEmpty
        }.store(in: &observations)
        workspace.$output.combineLatest(workspace.$error)
            .sink { [weak input, weak page, weak result, weak status, weak value] output, error in
                guard let page, let result, let status, let value else { return }
                if input?.error != error { input?.error = error }
                value.isHidden = output == nil || error != nil
                status.isHidden = !value.isHidden
                let height: CGFloat
                if let error {
                    status.display(error, title: "无法转换", icon: "exclamationmark.triangle")
                    height = max(96, status.intrinsicContentSize.height)
                } else if let output {
                    value.display(output)
                    height = value.height(forWidth: result.bounds.width)
                } else {
                    status.display("输入数字或罗马数字后自动转换。", title: "等待输入", icon: "arrow.left.arrow.right")
                    height = max(96, status.intrinsicContentSize.height)
                }
                page.setSectionHeight(result, height: ToolPanelView.height(forContent: height))
                page.needsLayout = true
            }.store(in: &observations)
    }
}
