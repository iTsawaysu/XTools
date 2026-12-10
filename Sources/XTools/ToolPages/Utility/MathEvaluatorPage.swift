import XToolsCore
import AppKit
import Combine

typealias MathBackgroundEvaluation = @Sendable (
    _ expression: String,
    _ shouldCancel: @escaping @Sendable () -> Bool
) throws -> MathExpressionEvaluator.LiveEvaluation

@MainActor
final class MathToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "math-evaluator"

    static let synchronousUTF8ByteLimit = 4 * 1_024

    static let key = ToolWorkspaceKey<MathToolWorkspaceModel>(toolID: toolID) { _ in
        MathToolWorkspaceModel()
    }

    @Published var expression = "" {
        didSet {
            guard expression != oldValue else { return }
            refreshEvaluation()
        }
    }
    @Published var evaluation = MathExpressionEvaluator.LiveEvaluation.empty

    private let execution = SupersedingExecutionSession(cancelInFlight: true)
    private let backgroundEvaluation: MathBackgroundEvaluation
    private let synchronousUTF8ByteLimit: Int

    convenience init() {
        self.init(
            backgroundEvaluation: { input, shouldCancel in
                try MathExpressionEvaluator.evaluateLiveInput(input, shouldCancel: shouldCancel)
            },
            synchronousUTF8ByteLimit: Self.synchronousUTF8ByteLimit
        )
    }

    init(
        backgroundEvaluation: @escaping MathBackgroundEvaluation,
        synchronousUTF8ByteLimit: Int
    ) {
        self.backgroundEvaluation = backgroundEvaluation
        self.synchronousUTF8ByteLimit = max(0, synchronousUTF8ByteLimit)
    }

    var hasAnyContent: Bool {
        if !expression.isEmpty {
            return true
        }
        if case .empty = evaluation {
            return false
        }
        return true
    }

    func clear() {
        expression = ""
        evaluation = .empty
    }

    /// 追加片段，供快捷按钮使用，用户不必背语法。
    func insert(_ snippet: String) {
        expression += snippet
    }

    private func refreshEvaluation() {
        let input = expression
        guard input.utf8.prefix(synchronousUTF8ByteLimit + 1).count > synchronousUTF8ByteLimit else {
            execution.invalidate()
            evaluation = MathExpressionEvaluator.evaluateLiveInput(input)
            return
        }

        evaluation = .empty
        let backgroundEvaluation = self.backgroundEvaluation
        execution.schedule(operation: { shouldCancel in
            try backgroundEvaluation(input, shouldCancel)
        }) { [weak self] _, result in
            guard let self else { return }
            self.evaluation = result
        }
    }
}

// MARK: - 快捷片段

private struct MathSnippetGroup {
    let title: String
    let items: [String]

    static let groups: [MathSnippetGroup] = [
        MathSnippetGroup(title: "运算符", items: ["+", "-", "*", "/", "%", "^", "(", ")"]),
        MathSnippetGroup(title: "常量", items: ["pi", "e", "phi"]),
        MathSnippetGroup(
            title: "函数",
            // 不带右括号：插入后光标落在括号内，用户直接输入参数再补 `)`，
            // 与计算器的用法一致。自带 `()` 会让下一个字符落到括号外。
            items: [
                "sqrt(", "abs(", "round(", "floor(", "ceil(", "min(", "max(",
                "sin(", "cos(", "tan(", "asin(", "acos(", "atan(",
                "sinh(", "cosh(", "tanh(", "log(", "ln(", "exp(", "cbrt("
            ]
        )
    ]
}

final class MathPageController: ToolPageController {
    private let workspace: MathToolWorkspaceModel
    private let editor: MathExpressionView
    private let result = MathResultView()
    private lazy var copyButton = ToolActionButton("复制结果", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        self?.copyResult()
    }
    override var initialFocus: NSView? { editor.input.field }
    override func didFocusField() { editor.input.setFocused(true) }

    init(workspace: MathToolWorkspaceModel) {
        self.workspace = workspace
        editor = MathExpressionView(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("数学计算", subtitle: "输入数学表达式即时求值；三角函数按弧度计算。",
                                semantic: .naturalHeightShortResultPanel)
        view = page
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary, action: workspace.clear)
        page.addSection(ToolPanelView("表达式", content: editor, accessory: clear)) { [editor] width in
            ToolPanelView.height(forContent: editor.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        page.addSection(ToolPanelView("结果", content: result, accessory: copyButton)) { [result] width in
            ToolPanelView.height(forContent: result.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        let usage = MathUsageView()
        let badge = NSTextField.toolLabel("实时求值", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
        page.addSection(ToolPanelView("用法", content: usage, accessory: badge)) { width in
            ToolPanelView.height(forContent: usage.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        workspace.$expression.combineLatest(workspace.$evaluation).sink { [weak self, weak page, weak clear] text, evaluation in
            guard let self else { return }
            self.editor.input.display(text)
            clear?.isEnabled = !text.isEmpty || evaluation != .empty
            let error: String?
            if case .invalid(let failure) = evaluation { error = failure.errorDescription } else { error = nil }
            self.editor.input.error = error
            if case .valid(let value) = evaluation {
                self.copyButton.isHidden = false
                self.result.display(value, expression: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                    animated: self.entryGeneration > 0 && !self.reduceMotion)
            } else {
                self.copyButton.isHidden = true
                self.result.showPlaceholder(invalid: error != nil)
            }
            page?.needsLayout = true
        }.store(in: &observations)
    }

    private func copyResult() {
        guard case .valid(let result) = workspace.evaluation else { return }
        copyText(result, from: copyButton)
    }
}

private final class MathExpressionView: ToolSurface {
    let input: ToolInputView
    private var groups: [(NSTextField, [ToolActionButton])] = []

    init(workspace: MathToolWorkspaceModel) {
        input = ToolInputView("例如 (3 + 4) * 2 / sqrt(16)") { workspace.expression = $0 }
        super.init(frame: .zero)
        addSubview(input)
        for group in MathSnippetGroup.groups {
            let label = NSTextField.toolLabel(group.title, font: ToolFonts.caption(), color: ToolPalette.textTertiary)
            addSubview(label)
            let buttons = group.items.map { item in
                let button = ToolActionButton(item, style: .snippet) { [weak input] in
                    workspace.insert(item)
                    guard let field = input?.field, field.window?.makeFirstResponder(field) == true else { return }
                    input?.setFocused(true)
                    field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
                }
                button.setActionLabel("插入 \(item)")
                addSubview(button)
                return button
            }
            groups.append((label, buttons))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat, place: Bool = false) -> CGFloat {
        let height = input.height(forWidth: width)
        if place { input.frame = NSRect(x: 0, y: 0, width: width, height: height) }
        var y = height + 10
        for (label, buttons) in groups {
            var x: CGFloat = 54
            if place { label.frame = NSRect(x: -2, y: y + 5, width: 46, height: label.intrinsicContentSize.height) }
            for button in buttons {
                let size = button.intrinsicContentSize
                if x > 54, x + size.width > width {
                    x = 54
                    y += size.height + 4
                }
                if place { button.frame = NSRect(origin: NSPoint(x: x, y: y), size: size) }
                x += size.width + 4
            }
            y += ToolMetrics.ControlHeight.icon24 + 6
        }
        return y - 6
    }

    override func layout() {
        super.layout()
        _ = height(forWidth: bounds.width, place: true)
    }
}

private final class MathResultView: ToolSurface {
    private let empty = ToolResultStatus()
    private let heading = NSTextField.toolLabel("计算结果", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let result = ToolResultLabel(labelWithString: "")
    private let expression = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = ToolMetrics.CornerRadius.field
        result.font = ToolFonts.heroValue
        result.textColor = ToolPalette.accentHover
        result.setAccessibilityLabel("计算结果")
        result.wantsLayer = true
        expression.maximumNumberOfLines = 2
        expression.lineBreakMode = .byTruncatingMiddle
        expression.cell?.wraps = true
        for child in [empty as NSView, heading, result, expression] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func showResult(_ visible: Bool) {
        empty.isHidden = visible
        for label in [heading, result, expression] { label.isHidden = !visible }
        fill = visible ? ToolPalette.editorBackground : .clear
        stroke = visible ? ToolPalette.border : .clear
        needsLayout = true
    }

    func showPlaceholder(invalid: Bool) {
        showResult(false)
        empty.display(invalid ? "修正上方表达式后自动求值。" : "输入完整的表达式后自动求值。",
                      title: invalid ? "无法求值" : "等待输入", icon: invalid ? "exclamationmark.triangle" : "function")
    }

    func display(_ value: String, expression text: String, animated: Bool) {
        if animated, result.stringValue != value {
            let fade = CATransition()
            fade.duration = ToolMotion.Duration.base
            result.layer?.add(fade, forKey: "value")
        }
        result.stringValue = value
        expression.stringValue = text
        showResult(true)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if !empty.isHidden { return max(96, empty.intrinsicContentSize.height) }
        return 48 + heading.intrinsicContentSize.height + 36 + expressionHeight(width: width)
    }

    private func expressionHeight(width: CGFloat) -> CGFloat {
        let w = max(1, width - 32)
        return min(2 * ceil(ToolFonts.monoCaption.boundingRectForFont.height),
                   ceil(expression.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 100)).height ?? 16))
    }

    override func layout() {
        super.layout()
        empty.frame = bounds
        guard empty.isHidden else { return }
        let width = max(0, bounds.width - 32)
        let valueWidth = (result.stringValue as NSString).size(withAttributes: [.font: ToolFonts.heroValue]).width
        let scale = max(0.5, min(1, width / max(1, valueWidth)))
        result.font = NSFontManager.shared.convert(ToolFonts.heroValue, toSize: ToolFonts.heroValue.pointSize * scale)
        heading.frame = NSRect(x: 14, y: 14, width: width, height: heading.intrinsicContentSize.height)
        result.frame = NSRect(x: 14, y: heading.frame.maxY + 10, width: width, height: 36)
        expression.frame = NSRect(x: 14, y: result.frame.maxY + 10, width: width, height: expressionHeight(width: bounds.width))
    }
}

private final class MathUsageView: ToolSurface {
    private let rows = [
        ("运算符", "+  -  *  /  %  ^，括号按常规优先级求值"),
        ("常量", "pi ≈ 3.14159、e ≈ 2.71828、phi ≈ 1.61803"),
        ("函数", "sqrt  abs  round  floor  ceil  min  max  log  ln  exp  cbrt"),
        ("三角函数", "sin / cos / tan 及反函数、双曲函数均按弧度，例如 sin(pi/2) = 1")
    ].map { title, detail in
        let label = NSTextField.toolLabel(title, font: ToolFonts.monoLabel, color: ToolPalette.accentHover)
        let text = NSTextField(wrappingLabelWithString: detail)
        text.font = ToolFonts.caption()
        text.textColor = ToolPalette.textSecondary
        return (label, text)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (label, detail) in rows { addSubview(label); addSubview(detail) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat, place: Bool = false) -> CGFloat {
        var y: CGFloat = 0
        let available = max(1, width - 82)
        for (label, detail) in rows {
            let rect = NSRect(x: 0, y: 0, width: available, height: 500)
            let height = max(label.intrinsicContentSize.height, ceil(detail.cell?.cellSize(forBounds: rect).height ?? 16))
            if place {
                label.frame = NSRect(x: -2, y: y, width: 72, height: height)
                detail.frame = NSRect(x: 80, y: y + 1, width: available, height: height)
            }
            y += height + 8
        }
        return y - 8
    }

    override func layout() {
        super.layout()
        _ = height(forWidth: bounds.width, place: true)
    }
}
