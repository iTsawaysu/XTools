import AppKit
import Combine
import XToolsCore

enum IndexDiffSyntax {
    case plain
    case json
}

struct DiffDifferenceNavigationProgress: Equatable, Sendable {
    let current: Int?
    let total: Int
}

final class IndexEditableDiffWorkspace: ToolHubContent {
    private let workspace: DiffToolWorkspaceModel
    private let syntax: IndexDiffSyntax
    private let editor: IndexEditableDiffMergeView
    private let banner: IndexDiagnosticBanner
    private let inputTitle = ToolConversionTitle("STDIN")
    private let outputTitle = ToolConversionTitle("STDOUT")
    private let separator = ToolSurface()
    private let status = NSTextField.toolLabel("", font: ToolFonts.caption())
    private let statusIcon = NSImageView()
    private let counter = ToolSurface()
    private let counterText = NSTextField.toolLabel("", font: ToolFonts.keycap, color: ToolPalette.accent)
    private var options: [ToolActionButton] = []
    private lazy var fold = ToolActionButton("", symbol: "chevron.up.chevron.down", style: .secondary) { [weak self] in
        self?.workspace.foldUnchanged.toggle()
    }
    private lazy var previous = navigationButton(forward: false)
    private lazy var next = navigationButton(forward: true)
    private lazy var clear = ToolActionButton("清空对比", style: .secondary) { [weak self] in
        guard let self else { return }
        editor.coordinator.endEditsBeforeClearing()
        droppedFileDiagnostic = nil
        workspace.clear()
        refresh()
    }
    private var droppedFileDiagnostic: String?
    private var navigationProgress = DiffDifferenceNavigationProgress(current: nil, total: 0)
    private var refreshPending = false
    private var resultState: DiffExecutionResultState { workspace.execution.resultState }
    private var error: String? { workspace.error }
    private var warning: String? { workspace.execution.binding.warning }

    /// 只在输入或结果变化时扫描，按钮状态和诊断信息共用该结果。
    struct DiffSummary {
        let leftNonEmpty: Bool
        let rightNonEmpty: Bool
        let isIdentical: Bool
        let differenceBlockCount: Int
    }

    private var diffSummary = DiffSummary(
        leftNonEmpty: false, rightNonEmpty: false, isIdentical: false, differenceBlockCount: 0
    )

    init(owner: ToolPageController, workspace: DiffToolWorkspaceModel) {
        self.workspace = workspace
        switch workspace.kind {
        case .json: syntax = .json
        case .text: syntax = .plain
        }
        let json = syntax == .json
        inputTitle.title.stringValue = json ? "原始 JSON" : "原始文本"
        outputTitle.title.stringValue = json ? "对比 JSON" : "对比文本"
        editor = IndexEditableDiffMergeView(
            left: DiffTextSource(get: { workspace.left }, set: { workspace.left = $0 }),
            right: DiffTextSource(get: { workspace.right }, set: { workspace.right = $0 }),
            leftPlaceholder: json ? #"{"name":"Alice","age":30}"# : "原始文本…",
            rightPlaceholder: json ? #"{"name":"Bob","age":30,"city":"NY"}"# : "对比文本…",
            leftAccessibilityLabel: inputTitle.title.stringValue,
            rightAccessibilityLabel: outputTitle.title.stringValue
        )
        banner = IndexDiagnosticBanner(owner: owner)
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        wantsLayer = true
        let panelShadow = NSShadow()
        panelShadow.shadowColor = ToolPalette.panelShadow
        panelShadow.shadowBlurRadius = ToolTheme.Shadow.panel.radius
        panelShadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.panel.y)
        shadow = panelShadow
        radius = ToolMetrics.CornerRadius.panel
        strokeWidth = 1
        separator.fill = ToolPalette.border
        separator.strokeWidth = 0
        counter.fill = ToolPalette.accentSoft
        counter.radius = 9
        counter.addSubview(counterText)
        statusIcon.setAccessibilityElement(false)
        options = json
            ? [ToolActionButton("忽略数组顺序", style: .secondary) { workspace.ignoreArrayOrder.toggle() }]
            : [ToolActionButton("忽略空白", style: .secondary) { workspace.ignoreWhitespace.toggle() },
               ToolActionButton("忽略大小写", style: .secondary) { workspace.ignoreCase.toggle() }]
        fold.setActionLabel("折叠未变更行")
        for control in options + [fold, previous, next, clear] { addSubview(control) }
        for item in [inputTitle, outputTitle, statusIcon, status, counter, separator, banner, editor] as [NSView] {
            addSubview(item)
        }
        editor.onNavigateDifference = { [weak self] in self?.navigate(forward: $0) }
        editor.coordinator.onDifferenceNavigationChange = { [weak self] progress in
            self?.navigationProgress = progress
            self?.refreshCounter()
        }
        editor.coordinator.onFileDropDiagnostic = { [weak self] diagnostic in
            self?.droppedFileDiagnostic = diagnostic
            self?.refreshStatus()
        }
        workspace.objectWillChange.merge(with: workspace.execution.objectWillChange)
            .sink { [weak self] in self?.scheduleRefresh() }.store(in: &observations)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setLive(_ live: Bool) {
        editor.setLive(live)
        guard live else {
            banner.closeDetails()
            return
        }
        workspace.restoreResultIfNeeded()
        refresh()
    }

    private func navigationButton(forward: Bool) -> ToolActionButton {
        let button = ToolActionButton("", symbol: forward ? "chevron.down" : "chevron.up", style: .secondary) {
            [weak self] in self?.navigate(forward: forward)
        }
        button.setActionLabel(forward ? "下一处差异（⌥⌘↓）" : "上一处差异（⌥⌘↑）")
        return button
    }

    private func navigate(forward: Bool) {
        guard editor.isPageActive, canNavigateDifferences else { return }
        editor.coordinator.navigateDifference(forward: forward)
    }

    private func scheduleRefresh() {
        guard editor.isPageActive, !refreshPending else { return }
        refreshPending = true
        // 同一轮的草稿、任务状态和结果由多个 Published 属性依次发布。
        Task { @MainActor [weak self] in
            guard let self, refreshPending, editor.isPageActive else { return }
            refresh()
        }
    }

    private func refresh() {
        refreshPending = false
        let binding = workspace.execution.binding
        let current = resultState == .current
        diffSummary = Self.computeDiffSummary(
            left: workspace.left, right: workspace.right, rows: binding.rows,
            resultState: resultState, syntax: syntax, error: error
        )
        editor.coordinator.update(
            left: current ? binding.leftDisplayText ?? workspace.left : workspace.left,
            right: current ? binding.rightDisplayText ?? workspace.right : workspace.right,
            rows: current ? binding.rows : [], syntax: syntax, foldUnchanged: workspace.foldUnchanged
        )
        if syntax == .json {
            options[0].state = workspace.ignoreArrayOrder ? .on : .off
        } else {
            options[0].state = workspace.ignoreWhitespace ? .on : .off
            options[1].state = workspace.ignoreCase ? .on : .off
        }
        fold.state = workspace.foldUnchanged ? .on : .off
        for button in options + [fold] { button.setAccessibilitySelected(button.state == .on) }
        previous.isEnabled = canNavigateDifferences
        next.isEnabled = canNavigateDifferences
        clear.isEnabled = workspace.hasAnyContent
        refreshCounter()
        refreshStatus()
    }

    private func refreshCounter() {
        if let current = navigationProgress.current, navigationProgress.total == diffSummary.differenceBlockCount {
            counterText.stringValue = "\(current) / \(navigationProgress.total)"
            counterText.setAccessibilityLabel("当前差异块 \(current)，共 \(navigationProgress.total) 个")
            counter.isHidden = false
        } else {
            counter.isHidden = true
        }
        needsLayout = true
    }

    private func refreshStatus() {
        let tone = diagnosticTone
        let text = diagnosticText
        let needsBanner = tone == .error || tone == .warning
        let dismiss: (() -> Void)? = droppedFileDiagnostic == nil ? nil : { [weak self] in
            self?.droppedFileDiagnostic = nil
            self?.refreshStatus()
        }
        banner.display(diagnostic: nil, message: needsBanner ? text : nil, tone: tone, onDismiss: dismiss)
        stroke = tone == .error ? ToolPalette.error.withAlphaComponent(0.55) : .clear
        statusIcon.image = NSImage(systemSymbolName: tone.systemImage, accessibilityDescription: nil)
        statusIcon.contentTintColor = tone.nativeTint
        status.textColor = tone.nativeTint
        status.stringValue = needsBanner ? "" : text ?? ""
        status.setAccessibilityLabel("\(tone.accessibilityPrefix)：\(status.stringValue)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bar = ToolMetrics.ControlHeight.bar44
        let inset = ToolMetrics.Spacing.md
        let gap: CGFloat = 6
        let contentWidth = max(0, bounds.width - 2 * inset)
        let middle = bounds.midX + IndexDiffEditorMetrics.paneGap / 2
        let optionsWidth = options.reduce(28 + gap) { $0 + $1.intrinsicContentSize.width + gap }
        let leftWidth = max(0, middle - inset - IndexDiffEditorMetrics.paneGap - optionsWidth)
        inputTitle.isHidden = inputTitle.intrinsicContentSize.width > leftWidth
        inputTitle.frame = NSRect(origin: NSPoint(x: inset, y: 12), size: inputTitle.intrinsicContentSize)
        var x = inputTitle.isHidden ? inset : inputTitle.frame.maxX + gap
        for button in options + [fold] {
            button.frame = NSRect(x: x, y: 8, width: button === fold ? 28 : button.intrinsicContentSize.width, height: 28)
            x = button.frame.maxX + gap
        }
        var trailing = bounds.width - inset
        for button in [clear, next, previous] {
            let width = button === clear ? button.intrinsicContentSize.width : 28
            button.frame = NSRect(x: trailing - width, y: 8, width: width, height: 28)
            trailing -= width + gap
        }
        if !counter.isHidden {
            let size = counterText.intrinsicContentSize
            let width = size.width + 14
            counter.frame = NSRect(x: trailing - width, y: 13, width: width, height: 18)
            counterText.frame = NSRect(origin: NSPoint(x: 7, y: 9 - size.height / 2), size: size)
            trailing -= width + gap
        }
        x = max(middle, x)
        outputTitle.isHidden = outputTitle.intrinsicContentSize.width > trailing - x
        outputTitle.frame = NSRect(origin: NSPoint(x: x, y: 12), size: outputTitle.intrinsicContentSize)
        if !outputTitle.isHidden { x = outputTitle.frame.maxX + gap }
        status.isHidden = status.stringValue.isEmpty || trailing - x < 32
        statusIcon.isHidden = status.isHidden
        statusIcon.frame = NSRect(x: x, y: 16, width: 12, height: 12)
        status.frame = NSRect(x: x + 16, y: 13, width: max(0, trailing - x - 16), height: 18)
        separator.frame = NSRect(x: 0, y: bar - 0.5, width: bounds.width, height: 0.5)
        banner.frame = NSRect(x: inset, y: bar, width: contentWidth, height: banner.isHidden ? 0 : 36)
        let top = banner.frame.maxY + ToolMetrics.Spacing.sm
        editor.frame = NSRect(x: inset, y: top, width: contentWidth, height: max(0, bounds.height - top - inset))
    }

    /// 「非空」用 contains(where:) 首个非空白字符即返回（零拷贝、早退），
    /// 取代 trimmingCharacters 的全文分配；Character.isWhitespace 与
    /// .whitespacesAndNewlines 覆盖同一 Unicode 空白集合，语义等价。
    static func computeDiffSummary(
        left: String,
        right: String,
        rows: [DiffAlignedRow],
        resultState: DiffExecutionResultState,
        syntax: IndexDiffSyntax,
        error: String?
    ) -> DiffSummary {
        let leftNonEmpty = left.contains { !$0.isWhitespace }
        let rightNonEmpty = right.contains { !$0.isWhitespace }

        var identical = false
        if resultState == .current,
           error == nil,
           leftNonEmpty,
           rightNonEmpty {
            if syntax == .json && rows.isEmpty {
                identical = true
            } else if !rows.isEmpty {
                identical = rows.allSatisfy { !$0.kind.isDifference }
            }
        }

        let inputsPresent = resultState == .current
            && error == nil
            && (leftNonEmpty || rightNonEmpty)
        let blocks = inputsPresent ? differenceBlockCount(in: rows) : 0

        return DiffSummary(
            leftNonEmpty: leftNonEmpty,
            rightNonEmpty: rightNonEmpty,
            isIdentical: identical,
            differenceBlockCount: blocks
        )
    }

    private var canNavigateDifferences: Bool {
        Self.navigationEnabled(resultState: resultState, diffCount: diffSummary.differenceBlockCount)
    }

    static func navigationEnabled(
        resultState: DiffExecutionResultState,
        diffCount: Int
    ) -> Bool {
        resultState == .current && diffCount > 0
    }

    /// A consecutive replacement, insertion, or removal is one navigation
    /// destination. Inline segments remain a rendering detail of that block.
    static func differenceBlockCount(in rows: [DiffAlignedRow]) -> Int {
        var previousWasDifference = false
        var count = 0
        for row in rows {
            if row.kind.isDifference, !previousWasDifference {
                count += 1
            }
            previousWasDifference = row.kind.isDifference
        }
        return count
    }

    private var diagnosticText: String? {
        if let droppedFileDiagnostic { return droppedFileDiagnostic }
        // Running/stale notes only make sense once there is something to
        // compare; toggling options on empty panes must stay visually quiet.
        let hasInput = diffSummary.leftNonEmpty || diffSummary.rightNonEmpty
        if resultState == .running {
            return hasInput ? "正在对比…" : nil
        }
        if resultState == .stale {
            return hasInput ? "正在更新对比结果…" : nil
        }
        guard resultState == .current else {
            return nil
        }
        if let error, !error.isEmpty {
            return error
        }
        if let warning, !warning.isEmpty {
            return warning
        }
        let summary = diffSummary
        if summary.isIdentical {
            return syntax == .json ? "两段 JSON 完全一致" : "两段文本完全一致"
        }
        if summary.differenceBlockCount > 0 {
            return "共 \(summary.differenceBlockCount) 个差异块"
        }
        return nil
    }

    private var diagnosticTone: ToolFeedbackTone {
        if droppedFileDiagnostic != nil { return .error }
        guard resultState == .current else {
            return .info
        }
        if let error, !error.isEmpty {
            return .error
        }
        if let warning, !warning.isEmpty {
            return .warning
        }
        if diffSummary.isIdentical {
            return .success
        }
        return .info
    }
}
