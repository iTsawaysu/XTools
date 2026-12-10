import AppKit
import Combine
import XToolsCore

final class TextStatisticsPageController: ToolPageController {
    private let workspace: TextStatisticsWorkspaceModel
    private let editor: ToolTextEditor
    private let grid = ToolStatGrid(labels: ["字符", "不含空格", "单词", "行数", "句子", "字节"])
    private let progress = StatisticsProgressView()
    override var initialFocus: NSView? { editor.textView }

    init(workspace: TextStatisticsWorkspaceModel) {
        self.workspace = workspace
        editor = ToolTextEditor(placeholder: "粘贴文本，实时统计…", semantic: .fixedInputWorkspace) { value in
            if !ExactUTF8Identity.isExactlyEqual(value, workspace.text) { workspace.text = value }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("文本统计", subtitle: "统计字符、单词、行数、字节等。", semantic: .fixedInputWorkspace)
        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary) { [workspace] in
            workspace.text = ""
        }
        page.addSection(ToolPanelView("输入", content: editor, accessory: clear))
        page.addSection(ToolPanelView("统计", content: grid, accessory: progress),
                        height: ToolPanelView.height(forContent: grid.intrinsicContentSize.height))
        view = page
        workspace.$text.sink { [weak editor, weak clear] text in
            clear?.isEnabled = !text.isEmpty
            editor?.display(text)
        }.store(in: &observations)
        workspace.$stats.sink { [weak grid] stats in
            let numbers = [stats.characters, stats.nonWhitespaceCharacters, stats.words, stats.lines, stats.sentences, stats.bytes]
            grid?.display(numbers.map { NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal) })
        }.store(in: &observations)
        workspace.$isAnalyzing.sink { [weak progress] in progress?.display($0) }.store(in: &observations)
    }
}

private final class StatisticsProgressView: ToolSurface {
    private let spinner = NSProgressIndicator()
    private let label = NSTextField.toolLabel("统计中", font: ToolFonts.caption(), color: ToolPalette.textSecondary)

    override var intrinsicContentSize: NSSize { NSSize(width: 64, height: 18) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.frame = CGRect(x: 8, y: 2, width: 14, height: 14)
        label.frame = CGRect(x: 28, y: 2, width: 36, height: 14)
        addSubview(spinner)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("正在统计")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ analyzing: Bool) {
        isHidden = !analyzing
        if analyzing { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }
}

final class ToolStatGrid: ToolSurface {
    private let labels: [NSTextField]
    private let values: [NSTextField]

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 29 + labels[0].intrinsicContentSize.height + values[0].intrinsicContentSize.height)
    }

    init(labels titles: [String]) {
        precondition(!titles.isEmpty)
        labels = titles.map { NSTextField.toolLabel($0, font: ToolFonts.caption(), color: ToolPalette.textSecondary) }
        values = titles.map { _ in NSTextField.toolLabel("0", font: ToolFonts.statValue, color: ToolPalette.accentHover) }
        super.init(frame: .zero)
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.field
        for i in labels.indices {
            addSubview(values[i])
            addSubview(labels[i])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ numbers: [String]) {
        precondition(numbers.count == values.count)
        for (label, number) in zip(values, numbers) { label.stringValue = number }
    }

    override func layout() {
        super.layout()
        let width = bounds.width / CGFloat(labels.count)
        for i in labels.indices {
            let x = (width * CGFloat(i)).rounded() + 13
            let h = values[i].intrinsicContentSize.height
            values[i].frame = CGRect(x: x, y: 13, width: max(0, width - 16), height: h)
            labels[i].frame = CGRect(x: x, y: 16 + h, width: max(0, width - 16), height: labels[i].intrinsicContentSize.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ToolPalette.border.setFill()
        for label in labels.dropFirst() {
            CGRect(x: label.frame.minX - 14, y: 0, width: 1, height: bounds.height).fill()
        }
    }
}
