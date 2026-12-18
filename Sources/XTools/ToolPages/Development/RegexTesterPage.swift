import AppKit
import Combine
import XToolsCore

@MainActor
final class RegexToolWorkspaceModel: ObservableObject, ToolWorkspacePayloadEvicting {
    nonisolated static let toolID: ToolID = "regex-tester"

    static let key = ToolWorkspaceKey<RegexToolWorkspaceModel>(toolID: toolID) { _ in
        RegexToolWorkspaceModel()
    }

    @Published var pattern = ""
    @Published var flags = "g"
    @Published var text = ""
    let debouncer = IndexDebouncer()
    var inputDebounce = InputDebounce(IndexDebouncer.keystrokeDebounce)
    let execution = RegexExecutionSession()
    private var needsResultRestore = false

    var hasAnyContent: Bool {
        !pattern.isEmpty
            || flags != "g"
            || !text.isEmpty
            || execution.state != .idle
    }

    var activePreset: RegexMatcher.Preset? {
        let normalizedFlags = RegexMatcher.normalizeFlagsForUI(flags)
        return RegexMatcher.presets.first {
            $0.pattern == pattern && RegexMatcher.normalizeFlagsForUI($0.flags) == normalizedFlags
        }
    }

    func applyPreset(_ preset: RegexMatcher.Preset) {
        let target = RegexWorkspaceInput(preset: preset)
        guard target != RegexWorkspaceInput(workspace: self) else { return }
        needsResultRestore = false
        debouncer.cancel()
        execution.invalidate()
        pattern = target.pattern
        flags = target.flags
        text = preset.exampleText
    }

    func clear() {
        needsResultRestore = false
        debouncer.cancel()
        execution.invalidate()
        pattern = ""
        flags = "g"
        text = ""
    }

    func evictHeavyPayloads() {
        guard case .succeeded = execution.state else { return }
        needsResultRestore = true
        execution.invalidate()
    }

    func restoreResultIfNeeded() {
        guard needsResultRestore else { return }
        needsResultRestore = false
        execution.run(pattern: pattern, text: text, flags: flags)
    }
}

struct RegexWorkspaceInput: Equatable {
    let pattern: String
    let flags: String
    let text: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.flags == rhs.flags
            && ExactUTF8Identity.isExactlyEqual(lhs.pattern, rhs.pattern)
            && ExactUTF8Identity.isExactlyEqual(lhs.text, rhs.text)
    }

    init(pattern: String, flags: String, text: String) {
        self.pattern = pattern
        self.flags = flags
        self.text = text
    }

    @MainActor
    init(workspace: RegexToolWorkspaceModel) {
        self.init(pattern: workspace.pattern, flags: workspace.flags, text: workspace.text)
    }

    init(preset: RegexMatcher.Preset) {
        self.init(
            pattern: preset.pattern,
            flags: RegexMatcher.normalizeFlagsForUI(preset.flags),
            text: preset.exampleText
        )
    }
}

final class RegexPageController: ToolPageController {
    private let workspace: RegexToolWorkspaceModel
    private var execution: RegexExecutionSession { workspace.execution }
    private var lastInput: RegexWorkspaceInput
    private var refreshPending = false
    private var copyTask: Task<Void, Never>?
    private weak var pair: RegexPanePair?
    private var selectedMatchIndex: Int?
    private var scrollRequestToken = 0
    private var cachedHighlights: (report: RegexMatcher.Report, sourceText: String, highlights: IndexTextAreaTemporaryHighlights, matchToStyledIndex: [Int?])?

    private lazy var pattern = ToolInputView(#"示例：\b\w+@\w+\.\w+\b"#) { [weak self] in
        self?.workspace.pattern = $0
    }
    private lazy var editor = ToolTextEditor(placeholder: "粘贴待匹配文本…", semantic: .regexResultWorkspace) {
        [weak self] value in
        guard let self, entryGeneration > 0 else { return }
        workspace.text = value
    }
    private lazy var preset = RegexOptionsMenu(
        title: "预设", options: RegexMatcher.presets.map { ($0.id, $0.title) }
    ) { [weak self] id in
        guard let self, entryGeneration > 0,
              let preset = RegexMatcher.presets.first(where: { $0.id == id }) else { return }
        endComposition()
        workspace.applyPreset(preset)
        settleContent(pattern)
    }
    private lazy var flags = RegexOptionsMenu(title: "g", options: [
        ("g", "全局匹配 (g)"), ("i", "忽略大小写 (i)"), ("m", "多行模式 (m)"),
        ("s", "点号匹配换行 (s)"), ("x", "允许注释与空白 (x)")
    ]) { [weak self] key in
        guard let self, entryGeneration > 0, let flag = key.first else { return }
        var selected = Set(workspace.flags)
        if !selected.insert(flag).inserted { selected.remove(flag) }
        workspace.flags = RegexMatcher.normalizeFlagsForUI(String("gimsx".filter { selected.contains($0) }))
    }
    private lazy var panel = RegexPatternPanel(owner: self, input: pattern, flags: flags)
    private lazy var clear = ToolActionButton("清空工作区", symbol: IndexActionSymbol.clear, style: .quiet) {
        [weak self] in
        guard let self else { return }
        endComposition()
        editor.clear()
        workspace.clear()
        refresh()
    }
    private lazy var copyButton: ToolActionButton = ToolActionButton(
        "复制匹配结果", symbol: IndexActionSymbol.copy, style: .secondary
    ) { [weak self] in
        guard let self, report != nil else { return }
        copyTask?.cancel()
        copyTask = copyPreparedText(from: copyButton, prepareText: prepareCopyText)
    }

    init(workspace: RegexToolWorkspaceModel) {
        self.workspace = workspace
        lastInput = RegexWorkspaceInput(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("正则测试", subtitle: "使用 ICU 引擎实时测试正则并高亮匹配。", semantic: .regexResultWorkspace)
        let actions = ToolButtonStrip()
        actions.addSubview(preset)
        actions.addSubview(clear)
        let leading = ToolPanelView("正则表达式", content: panel, accessory: actions)
        let trailing = ToolPanelView("测试文本", content: editor, accessory: copyButton)
        let pair = RegexPanePair(leading, trailing, controls: panel)
        self.pair = pair
        page.addSection(pair)
        view = page
        panel.matches.onSelect = { [weak self] index in self?.selectMatch(index) }
        workspace.objectWillChange.merge(with: execution.objectWillChange)
            .sink { [weak self] in self?.scheduleRefresh() }.store(in: &observations)
        updateInteraction()
    }

    override func setEntryGeneration(_ generation: Int) {
        guard generation != entryGeneration else { return }
        super.setEntryGeneration(generation)
        if isViewLoaded { updateInteraction() }
    }

    private func updateInteraction() {
        let live = entryGeneration > 0
        flags.font = ToolFonts.monoLabel
        panel.setLive(live)
        preset.isEnabled = live
        editor.textView.isEditable = live
        editor.textView.isSelectable = live
        guard live else {
            preset.menu?.cancelTracking()
            copyTask?.cancel()
            editor.textView.invalidateDroppedFile()
            return
        }
        workspace.restoreResultIfNeeded()
        if execution.state == .idle, !workspace.pattern.isEmpty, workspaceInput == lastInput { schedule(lastInput) }
        refresh()
    }

    private func endComposition() {
        if let field = pattern.field.currentEditor() as? NSTextView, field.hasMarkedText() { field.unmarkText() }
        if editor.textView.hasMarkedText() { editor.textView.unmarkText() }
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        // 等预设的表达式、正文和标志全部写入后，只为这组输入启动一次匹配。
        Task { @MainActor [weak self] in
            guard let self, refreshPending else { return }
            refresh()
        }
    }

    private func refresh() {
        refreshPending = false
        let input = workspaceInput
        if lastInput != input {
            lastInput = input
            copyTask?.cancel()
            copyButton.resetCopyFeedback()
            schedule(input)
        }
        pattern.display(input.pattern)
        editor.display(input.text)
        let active = workspace.activePreset
        preset.display(title: active?.title ?? "预设", label: "正则预设，当前为\(active?.title ?? "自定义")") {
            active?.id == $0
        }
        let label = input.flags.isEmpty ? "无" : input.flags
        flags.display(title: label, label: "正则标志，当前为 \(label)") { input.flags.contains($0) }
        clear.isEnabled = workspace.hasAnyContent
        copyButton.isEnabled = report != nil
        if report == nil { selectedMatchIndex = nil }
        let status = resultStatus
        panel.display(error: error, message: status.text, tint: status.tone.tint, stats: report.map(stats(for:)) ?? [])
        panel.matches.display(report?.matches ?? [], selected: selectedMatchIndex)
        refreshHighlights()
        panel.superview?.needsLayout = true
        pair?.needsLayout = true
    }

    private func schedule(_ input: RegexWorkspaceInput) {
        if execution.state != .idle { execution.invalidate() }
        guard !input.pattern.isEmpty else {
            workspace.debouncer.cancel()
            return
        }
        workspace.debouncer.schedule(workspace.inputDebounce.delay()) { [execution] in
            execution.run(pattern: input.pattern, text: input.text, flags: input.flags)
        }
    }

    private func refreshHighlights() {
        guard let result = matchingResult else {
            cachedHighlights = nil
            editor.refreshTemporaryHighlights(nil)
            return
        }
        let prepared = preparedHighlights(for: result, selectedMatchIndex: selectedMatchIndex)
        editor.refreshTemporaryHighlights(prepared)
    }

    private func preparedHighlights(
        for result: RegexExecutionSession.MatchOutput,
        selectedMatchIndex: Int?
    ) -> IndexTextAreaTemporaryHighlights {
        if let cached = cachedHighlights,
           cached.report == result.report,
           ExactUTF8Identity.isExactlyEqual(cached.sourceText, result.sourceText) {
            return cached.highlights
        }
        var styled: [IndexTextAreaStyledRange] = []
        styled.reserveCapacity(result.report.matches.count + result.report.statistics.captureCount)
        var map = [Int?](repeating: nil, count: result.report.matches.count)
        for (index, match) in result.report.matches.enumerated() {
            if let range = RegexHighlightProjection.range(
                exact: match.utf16Range, start: match.index, end: match.end, in: result.sourceText
            ) {
                map[index] = styled.count
                styled.append(.init(range: range, style: index == selectedMatchIndex ? .activeMatch : .match))
            }
        }
        for match in result.report.matches {
            for (groupIndex, capture) in match.captures.enumerated() {
                if let range = RegexHighlightProjection.range(
                    exact: capture.utf16Range, start: capture.start, end: capture.end, in: result.sourceText
                ) {
                    styled.append(.init(range: range, style: .capture(groupIndex)))
                }
            }
        }
        let highlights = IndexTextAreaTemporaryHighlights(sourceText: result.sourceText, styledRanges: styled)
        cachedHighlights = (result.report, result.sourceText, highlights, map)
        return highlights
    }

    private func selectMatch(_ index: Int) {
        guard entryGeneration > 0, let result = matchingResult, result.report.matches.indices.contains(index) else { return }
        let previous = selectedMatchIndex
        let next = selectedMatchIndex == index ? nil : index
        selectedMatchIndex = next
        panel.matches.select(next)

        // 原地 O(1) 切换旧/新两项选中样式（保留 viewportIndex 零重排）并走局部差量重绘。
        _ = preparedHighlights(for: result, selectedMatchIndex: previous)
        if var cached = cachedHighlights {
            var previousRange: NSRange?
            var nextRange: NSRange?
            if let previous, previous < cached.matchToStyledIndex.count,
               let styledIdx = cached.matchToStyledIndex[previous] {
                previousRange = cached.highlights.styledRanges[styledIdx].range
                cached.highlights.updateStyle(at: styledIdx, to: .match)
            }
            if let next, next < cached.matchToStyledIndex.count,
               let styledIdx = cached.matchToStyledIndex[next] {
                nextRange = cached.highlights.styledRanges[styledIdx].range
                cached.highlights.updateStyle(at: styledIdx, to: .activeMatch)
            }
            editor.updateActiveTemporaryHighlight(
                from: previousRange,
                to: nextRange,
                highlights: &cached.highlights
            )
            cachedHighlights = cached
        } else {
            refreshHighlights()
        }

        guard selectedMatchIndex != nil else { return }
        let match = result.report.matches[index]
        guard let range = RegexHighlightProjection.range(
            exact: match.utf16Range, start: match.index, end: match.end, in: result.sourceText
        ), range.length > 0 else { return }
        scrollRequestToken &+= 1
        editor.scrollToVisibleIfRequested(.init(token: scrollRequestToken, utf16Range: range))
    }

    private var resultStatus: (text: String, tone: IndexBadgeTone) {
        guard !workspace.pattern.isEmpty else {
            return ("输入正则表达式后显示匹配。", .neutral)
        }

        if error != nil {
            return ("请修正上方正则表达式。", .error)
        }

        guard let report else {
            return ("正在更新匹配…", .neutral)
        }

        guard !report.matches.isEmpty else {
            return ("未找到匹配。", .neutral)
        }

        let highlightedCount = report.matches.count { ($0.utf16Range?.length ?? ($0.end - $0.index)) > 0 }
        if highlightedCount == report.matches.count {
            return ("已高亮 \(highlightedCount) 个匹配。", .success)
        }
        if highlightedCount == 0 {
            return ("找到 \(report.matches.count) 个零长度匹配；详情见下方。", .neutral)
        }
        return ("找到 \(report.matches.count) 个匹配，其中 \(highlightedCount) 个已高亮。", .success)
    }

    private var workspaceInput: RegexWorkspaceInput {
        RegexWorkspaceInput(workspace: workspace)
    }

    private func stats(for report: RegexMatcher.Report) -> [(String, String)] {
        // 匹配数已由状态行播报，这里只保留非零的捕获/命名组/覆盖字符，
        // 避免零值统计在结果区占位。
        var entries: [(String, String)] = []
        if report.statistics.captureCount > 0 {
            entries.append(("捕获", "\(report.statistics.captureCount)"))
        }
        if report.statistics.namedGroupCount > 0 {
            entries.append(("命名组", "\(report.statistics.namedGroupCount)"))
        }
        if report.statistics.matchedCharacterCount > 0 {
            entries.append(("字符", "\(report.statistics.matchedCharacterCount)"))
        }
        return entries
    }

    private func prepareCopyText() async -> String? {
        guard let requestedReport = report else { return nil }
        let requestedInput = workspaceInput
        let summary = await Task.detached(priority: .userInitiated) {
            RegexMatcher.summaryText(for: requestedReport)
        }.value
        guard !Task.isCancelled, workspaceInput == requestedInput, report != nil else { return nil }
        return summary
    }

    private var matchingResult: RegexExecutionSession.MatchOutput? {
        guard let result = execution.state.result,
              ExactUTF8Identity.isExactlyEqual(result.sourceText, workspace.text),
              ExactUTF8Identity.isExactlyEqual(result.report.pattern, workspace.pattern),
              result.report.flags == workspace.flags else {
            return nil
        }
        return result
    }

    private var report: RegexMatcher.Report? {
        matchingResult?.report
    }

    private var error: String? {
        execution.state.error
    }
}

/// Keep each capture's group identity beside its exact native range. Nested
/// captures may overlap; filtering ranges must never shift the palette index.
enum RegexHighlightProjection {
    static func make(
        report: RegexMatcher.Report,
        sourceText: String,
        selectedMatchIndex: Int?
    ) -> IndexTextAreaTemporaryHighlights {
        var styled: [IndexTextAreaStyledRange] = []
        for (index, match) in report.matches.enumerated() {
            if let range = range(exact: match.utf16Range, start: match.index, end: match.end, in: sourceText) {
                styled.append(.init(range: range, style: index == selectedMatchIndex ? .activeMatch : .match))
            }
        }
        for match in report.matches {
            for (groupIndex, capture) in match.captures.enumerated() {
                if let range = range(exact: capture.utf16Range, start: capture.start, end: capture.end, in: sourceText) {
                    styled.append(.init(range: range, style: .capture(groupIndex)))
                }
            }
        }
        return IndexTextAreaTemporaryHighlights(sourceText: sourceText, styledRanges: styled)
    }

    static func range(exact: NSRange?, start: Int, end: Int, in text: String) -> NSRange? {
        if let exact {
            return exact.location != NSNotFound && exact.length > 0 ? exact : nil
        }
        // Compatibility for reports built manually before exact ranges existed.
        return IndexTextAreaCharacterRangeProjection.utf16Ranges(
            in: text,
            characterRanges: [.init(start: start, end: end)]
        ).first
    }
}

private final class RegexPanePair: ToolSurface {
    private let leading: NSView
    private let trailing: NSView
    private let controls: RegexPatternPanel

    init(_ leading: NSView, _ trailing: NSView, controls: RegexPatternPanel) {
        self.controls = controls
        self.leading = leading
        self.trailing = trailing
        super.init(frame: .zero)
        addSubview(leading)
        addSubview(trailing)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let gap: CGFloat = 14
        if bounds.width >= 720 {
            let width = (bounds.width - gap) / 2
            leading.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
            trailing.frame = leading.frame.offsetBy(dx: width + gap, dy: 0)
        } else {
            let width = max(0, bounds.width - 2 * IndexPanelMetrics.contentPadding)
            let natural = ToolPanelView.height(forContent: controls.naturalHeight(width: width))
            let maximum = min(bounds.height * 0.55, bounds.height - 148 - gap)
            let height = max(132, min(natural, maximum))
            leading.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
            trailing.frame = NSRect(x: 0, y: height + gap, width: bounds.width, height: max(148, bounds.height - gap - height))
        }
    }
}
