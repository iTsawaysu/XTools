import AppKit
import Combine
import XToolsCore

final class HashTextPageController: ToolPageController {
    private let workspace: HashTextToolWorkspaceModel
    private lazy var editor = ToolTextEditor(
        placeholder: "输入要计算摘要的文本…", semantic: .boundedLongTextInput
    ) { [weak self] text in
        guard let self, self.entryGeneration > 0 else { return }
        if !ExactUTF8Identity.isExactlyEqual(text, self.workspace.input) { self.workspace.input = text }
    }
    override var initialFocus: NSView? { editor.textView }
    private var items: [IndexResultCardItem] = []
    private lazy var copyAll: ToolActionButton = ToolActionButton(
        "全部复制", symbol: IndexActionSymbol.copy, style: .secondary
    ) { [weak self] in
        guard let self else { return }
        self.copyText(self.items.map { "\($0.label): \($0.value)" }.joined(separator: "\n"), from: self.copyAll)
    }

    init(workspace: HashTextToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("Hash 文本", subtitle: "计算 SHA-2、SHA-3、RIPEMD-160 摘要；SHA-1 与 MD5 仅用于兼容校验。",
                                semantic: .boundedLongTextInput)
        let formats = NumberConversionOptions(
            items: DigestEncoding.Mode.allCases.map { ($0.rawValue, $0.label) }, accessibilityLabel: "输出编码"
        ) { [workspace] id in
            guard let encoding = DigestEncoding.Mode(rawValue: id), encoding != workspace.encoding else { return }
            workspace.encoding = encoding
        }
        let bar = ToolSurface()
        let label = NSTextField.toolLabel("输出编码", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
        let h = formats.intrinsicContentSize.height + 2
        label.frame = NSRect(origin: NSPoint(x: 2, y: (h - label.intrinsicContentSize.height) / 2), size: label.intrinsicContentSize)
        formats.frame = NSRect(origin: NSPoint(x: label.frame.maxX + 8, y: 1), size: formats.intrinsicContentSize)
        bar.addSubview(label)
        bar.addSubview(formats)
        page.addSection(bar, height: h)

        let clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [workspace, weak editor] in
            editor?.clear()
            workspace.input = ""
        }
        let run = ToolActionButton("计算摘要", symbol: "function", style: .secondary, action: workspace.computeExplicitly)
        let inputActions = HashPanelActions(trailing: clear, compute: run)
        page.addSection(ToolPanelView("输入", content: editor, accessory: inputActions)) { [weak page] _ in
            ToolPanelView.height(forContent: min(148, max(104, (page?.bounds.height ?? 0) * 0.18)))
        }
        let results = IndexShortResultCardList(owner: self)
        let outputActions = HashPanelActions(trailing: copyAll)
        page.addSection(ToolPanelView("摘要结果", content: results, accessory: outputActions)) { width in
            ToolPanelView.height(forContent: results.height(for: width - 2 * IndexPanelMetrics.contentPadding))
        }
        view = page

        workspace.$input.sink { [weak editor, weak clear] text in
            editor?.display(text)
            clear?.isEnabled = !text.isEmpty
        }.store(in: &observations)
        // 仅重新编码已有字节，不因切换输出格式重跑摘要。
        workspace.$digests.combineLatest(workspace.$encoding).sink { [weak self, weak page] digests, encoding in
            guard let self else { return }
            formats.select(encoding.rawValue, reduceMotion: self.reduceMotion || self.entryGeneration == 0)
            self.items = digests.map { item in
                IndexResultCardItem(id: item.algorithm.rawValue, label: item.name,
                                    value: DigestEncoding.format(item.bytes, mode: encoding),
                                    badgeText: item.isCompatibilityOnly ? "仅兼容" : nil, copyHelp: "复制此摘要")
            }
            self.copyAll.resetCopyFeedback()
            self.copyAll.isEnabled = !digests.isEmpty
            results.display(self.items)
            page?.needsLayout = true
        }.store(in: &observations)
        workspace.$isComputing.combineLatest(workspace.$usesExplicitComputation, workspace.$digests)
            .sink { [weak self] computing, manual, digests in
                guard let self else { return }
                inputActions.display(busy: manual && computing, manual: manual, hasResults: !digests.isEmpty)
                outputActions.display(busy: !manual && computing)
                if self.workspace.input.isEmpty {
                    results.emptyText = "输入文本后实时显示摘要"
                } else if manual && !computing {
                    results.emptyText = "内容较大，点击输入区右上角的“计算摘要”后显示结果"
                } else {
                    results.emptyText = "正在计算摘要…"
                }
            }.store(in: &observations)
    }
}

/// 短文本在结果区反馈计算进度。超长输入只在手动按钮旁显示进度。
private final class HashPanelActions: ToolSurface {
    private let trailing: ToolActionButton
    private let compute: ToolActionButton?
    private let spinner = NSProgressIndicator()
    private let status = NSTextField.toolLabel("计算中", font: ToolFonts.caption(), color: ToolPalette.textSecondary)

    init(trailing: ToolActionButton, compute: ToolActionButton? = nil) {
        self.trailing = trailing
        self.compute = compute
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("正在计算摘要")
        status.setAccessibilityElement(false)
        addSubview(spinner)
        addSubview(status)
        if let compute { addSubview(compute) }
        addSubview(trailing)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 128 + trailing.intrinsicContentSize.width, height: 28) }

    func display(busy: Bool, manual: Bool = false, hasResults: Bool = false) {
        if let compute {
            compute.isHidden = !manual
            compute.isEnabled = manual && !busy
            compute.title = busy ? "计算中" : hasResults ? "重新计算" : "计算摘要"
            compute.setActionLabel(compute.title)
        }
        status.isHidden = !busy || compute != nil
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x = bounds.width
        for case let item? in [trailing, compute, status] as [NSView?] where !item.isHidden {
            let size = item.intrinsicContentSize
            x -= size.width
            item.frame = NSRect(origin: NSPoint(x: x, y: bounds.midY - size.height / 2), size: size)
            x -= 8
        }
        spinner.frame = NSRect(x: x - 14, y: bounds.midY - 7, width: 14, height: 14)
    }
}

private extension DigestEncoding.Mode {
    var label: String {
        switch self {
        case .hex: return "Hex"
        case .binary: return "Binary"
        case .base64: return "Base64"
        case .base64url: return "Base64url"
        }
    }
}
