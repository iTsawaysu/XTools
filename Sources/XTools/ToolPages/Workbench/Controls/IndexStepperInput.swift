import AppKit

/// 仅允许步进，不把数量加入文本输入和焦点恢复链路。
final class IndexStepperInput: ToolSurface {
    private let range: ClosedRange<Int>
    private let change: (Int) -> Void
    private var value: Int
    private let label = NSTextField.toolLabel("", font: ToolFonts.codeBody)
    private lazy var minus = ToolActionButton("减少", symbol: "minus", style: .icon) { [weak self] in self?.step(-1) }
    private lazy var plus = ToolActionButton("增加", symbol: "plus", style: .icon) { [weak self] in self?.step(1) }

    init(value: Int, range: ClosedRange<Int>, onChange: @escaping (Int) -> Void) {
        self.value = value
        self.range = range
        change = onChange
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        label.alignment = .center
        addSubview(minus)
        addSubview(label)
        addSubview(plus)
        refreshValue()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 76, height: ToolMetrics.ControlHeight.compact28) }

    override func layout() {
        super.layout()
        minus.frame = NSRect(x: 0, y: 0, width: 24, height: bounds.height)
        plus.frame = NSRect(x: 52, y: 0, width: 24, height: bounds.height)
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 24, y: bounds.midY - height / 2, width: 28, height: height)
    }

    private func step(_ delta: Int) {
        guard range.contains(value + delta) else { return }
        value += delta
        refreshValue()
        change(value)
    }

    private func refreshValue() {
        label.stringValue = String(value)
        minus.isEnabled = value > range.lowerBound
        plus.isEnabled = value < range.upperBound
        for button in [minus, plus] {
            button.contentTintColor = button.isEnabled ? ToolPalette.textSecondary : ToolPalette.textTertiary
        }
    }
}
