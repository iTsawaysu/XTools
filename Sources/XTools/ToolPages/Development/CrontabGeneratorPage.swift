import AppKit
import Combine
import XToolsCore

@MainActor
final class CrontabToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "crontab-generator"

    static let key = ToolWorkspaceKey<CrontabToolWorkspaceModel>(toolID: toolID) { _ in
        CrontabToolWorkspaceModel()
    }

    @Published var expression = "*/5 * * * *"
    @Published var error: String?
    @Published var nextRuns: [Date] = []
    /// 本次计算 nextRuns 的时间基准；相对时间（如「5 分钟后」）据此换算。
    @Published var generatedAt: Date?
    @Published var previewTimeZoneIdentifier: String?
    let debouncer = IndexDebouncer()

    var hasAnyContent: Bool {
        !expression.isEmpty || error != nil || !nextRuns.isEmpty
    }

    func clear() {
        debouncer.cancel()
        resetPreview()
        expression = ""
    }

    func resetPreview() {
        error = nil
        nextRuns = []
        generatedAt = nil
        previewTimeZoneIdentifier = nil
    }
}

final class CrontabPageController: ToolPageController {
    private let workspace: CrontabToolWorkspaceModel
    private let input: ToolInputView
    private let calculation = AsyncWorkGate()
    private let preview = CronPreview()
    private lazy var form = CronForm(input: input) { [weak self] preset in
        guard let self else { return }
        self.workspace.expression = preset
        self.refresh()
    }
    private lazy var clear = ToolActionButton("清空 Cron 表达式", symbol: IndexActionSymbol.clear, style: .icon) { [weak self] in
        self?.workspace.clear()
    }
    private lazy var copyButton: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        self.copyText(self.workspace.expression.trimmingCharacters(in: .whitespacesAndNewlines), from: self.copyButton)
    }
    override var initialFocus: NSView? { input.field }
    override func didFocusField() { input.setFocused(true) }

    init(workspace: CrontabToolWorkspaceModel) {
        self.workspace = workspace
        input = ToolInputView("*/5 * * * *", alignment: .center) { workspace.expression = $0 }
        input.field.font = ToolFonts.valueMedium
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("Crontab 生成", subtitle: "用预设拼出 cron 表达式并给出说明。", semantic: .naturalHeightShortResultPanel)
        let actions = CronPair(clear, copyButton, spacing: 8)
        page.addSection(ToolPanelView("Cron 表达式", content: form, accessory: actions)) { [form] width in
            ToolPanelView.height(forContent: form.arrange(width: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        let reload = ToolActionButton("刷新下次运行时间", symbol: "arrow.clockwise", style: .icon) { [weak self] in
            self?.refresh()
        }
        let zone = CronPair(preview.zone, reload, spacing: 10)
        page.addSection(ToolPanelView("解析结果", content: preview, accessory: zone)) { [preview] width in
            ToolPanelView.height(forContent: preview.arrange(width: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        view = page
        workspace.$expression.sink { [weak self] text in
            guard let self else { return }
            self.calculation.invalidate()
            self.workspace.debouncer.cancel()
            if text.isEmpty, self.workspace.generatedAt != nil || self.workspace.error != nil {
                self.workspace.resetPreview()
            }
            self.input.display(text)
            self.copyButton.resetCopyFeedback()
            self.copyButton.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            self.form.display(text)
            self.render(text)
            if !text.isEmpty && self.entryGeneration > 0 {
                self.workspace.debouncer.schedule { [weak self] in self?.refresh() }
            }
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        guard generation != entryGeneration else { return }
        super.setEntryGeneration(generation)
        calculation.invalidate()
        workspace.debouncer.cancel()
        if isViewLoaded {
            form.setLive(generation > 0)
            preview.setLive(generation > 0)
        }
        if generation > 0 { refresh() }
    }

    private func render(_ text: String) {
        input.error = workspace.error
        clear.isEnabled = !text.isEmpty || workspace.error != nil || !workspace.nextRuns.isEmpty
        preview.display(expression: text, workspace: workspace, reduceMotion: reduceMotion)
        view.needsLayout = true
    }

    private func refresh() {
        guard entryGeneration > 0 else { return }
        workspace.debouncer.cancel()
        calculation.invalidate()
        let expression = workspace.expression
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = CronScheduler.validationMessage(expression)
        guard !trimmed.isEmpty, trimmed.lowercased() != "@reboot", issue == nil else {
            workspace.resetPreview()
            if !trimmed.isEmpty { workspace.error = issue }
            render(expression)
            return
        }
        let reference = Date()
        var local = Calendar.current
        local.timeZone = TimeZone.current
        let calendar = local
        // 跨时区和稀疏排期可能扫描数年。停靠、刷新和修改均使旧请求失效。
        calculation.runDetached {
            CronScheduler.nextRuns(expression, count: 5, after: reference, calendar: calendar)
        } publish: { [weak self] runs in
            guard let self else { return }
            self.workspace.error = nil
            self.workspace.nextRuns = runs
            self.workspace.generatedAt = reference
            self.workspace.previewTimeZoneIdentifier = calendar.timeZone.identifier
            self.render(expression)
        }
    }
}

/// 两端对齐的面板操作或同一条运行记录的本地与 UTC 时间。
private final class CronPair: ToolSurface {
    let leading: NSView
    let trailing: NSView
    let spacing: CGFloat

    init(_ leading: NSView, _ trailing: NSView, spacing: CGFloat) {
        self.leading = leading
        self.trailing = trailing
        self.spacing = spacing
        super.init(frame: .zero)
        addSubview(leading)
        addSubview(trailing)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let left = leading.intrinsicContentSize
        let right = trailing.intrinsicContentSize
        return NSSize(width: right.width + (leading.isHidden ? 0 : left.width + spacing), height: max(left.height, right.height))
    }

    override func layout() {
        super.layout()
        let left = leading.intrinsicContentSize
        let right = trailing.intrinsicContentSize
        let x = max(0, bounds.width - right.width)
        leading.frame = NSRect(x: 0, y: bounds.midY - left.height / 2, width: max(0, x - spacing), height: left.height)
        trailing.frame = NSRect(x: x, y: bounds.midY - right.height / 2, width: right.width, height: right.height)
    }
}

private final class CronForm: ToolSurface {
    private let presets = [
        ("每分钟", "* * * * *"), ("每10分钟", "*/10 * * * *"), ("每小时", "0 * * * *"),
        ("每6小时", "0 */6 * * *"), ("每30分钟", "*/30 * * * *"), ("每天", "0 0 * * *"),
        ("每天两次", "0 0,12 * * *"), ("工作日9点", "0 9 * * 1-5"), ("周末午夜", "0 0 * * 6,0"),
        ("每周", "0 0 * * 0"), ("每周一8点", "0 8 * * 1"), ("每月1号", "0 0 1 * *"),
        ("每季度", "0 0 1 */3 *"), ("每年", "0 0 1 1 *")
    ]
    private let input: ToolInputView
    private let heading = NSTextField.toolLabel("预设", font: ToolFonts.micro, color: ToolPalette.textTertiary)
    private let fields = (0..<5).map { _ in CronField() }
    private var buttons: [ToolActionButton] = []

    init(input: ToolInputView, choose: @escaping (String) -> Void) {
        self.input = input
        super.init(frame: .zero)
        addSubview(input)
        for field in fields { addSubview(field) }
        addSubview(heading)
        for (name, value) in presets {
            let button = ToolActionButton(name, style: .badge) { choose(value) }
            button.setAccessibilityHelp(value)
            buttons.append(button)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        for field in fields { field.setLive(live) }
        for (button, preset) in zip(buttons, presets) { button.toolTip = live ? preset.1 : nil }
    }

    func display(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let explanations = CronScheduler.fieldExplanations(text)
        for (index, field) in fields.enumerated() {
            field.isHidden = explanations == nil
            if let explanations { field.display(explanations[index]) }
        }
        for (button, preset) in zip(buttons, presets) {
            let selected = preset.1 == trimmed
            button.state = selected ? .on : .off
            button.setAccessibilitySelected(selected)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, place: true)
    }

    func arrange(width: CGFloat, place: Bool = false) -> CGFloat {
        let inputHeight = input.height(forWidth: width)
        if place { input.frame = NSRect(x: 0, y: 0, width: width, height: inputHeight) }
        var y = inputHeight + 14
        if !fields[0].isHidden {
            let cellWidth = max(0, (width - 24) / 5)
            var height: CGFloat = 0
            for (index, field) in fields.enumerated() {
                let h = field.arrange(width: cellWidth)
                if place { field.frame = NSRect(x: CGFloat(index) * (cellWidth + 6), y: y, width: cellWidth, height: h) }
                height = max(height, h)
            }
            y += height + 14
        }
        if place { heading.frame = NSRect(origin: NSPoint(x: 0, y: y), size: heading.intrinsicContentSize) }
        y += heading.intrinsicContentSize.height + 14
        var x: CGFloat = 0
        for button in buttons {
            let size = button.intrinsicContentSize
            if x > 0 && x + size.width > width {
                x = 0
                y += size.height + 6
            }
            if place { button.frame = NSRect(origin: NSPoint(x: x, y: y), size: size) }
            x += size.width + 6
        }
        return y + ToolMetrics.ControlHeight.icon24
    }
}

private final class CronField: ToolSurface {
    private let name = NSTextField.toolLabel("", font: ToolFonts.micro, color: ToolPalette.textSecondary)
    private let token = NSTextField.toolLabel("", font: ToolFonts.monoLabel)
    private let detail = NSTextField.toolLabel("", font: ToolFonts.caption())

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = ToolMetrics.CornerRadius.field
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        for label in [name, token, detail] {
            label.alignment = .center
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        token.lineBreakMode = .byCharWrapping
        token.maximumNumberOfLines = 0
        detail.lineBreakMode = .byWordWrapping
        detail.maximumNumberOfLines = 2
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        token.isSelectable = live
        toolTip = live && !isHidden ? detail.stringValue : nil
    }

    func display(_ field: CronScheduler.CronFieldExplanation) {
        name.stringValue = field.label.components(separatedBy: " ").first ?? field.label
        token.stringValue = field.token
        token.textColor = field.isWildcard ? ToolPalette.textTertiary : ToolPalette.accentHover
        detail.stringValue = field.explanation
        detail.textColor = field.isWildcard ? ToolPalette.textTertiary : ToolPalette.textSecondary
        let tint = ToolPalette.accentSoft
        fill = field.isWildcard ? ToolPalette.editorBackground : tint.withAlphaComponent(tint.alphaComponent * 0.45)
        stroke = field.isWildcard ? .clear : ToolPalette.accent.withAlphaComponent(0.40)
        setAccessibilityLabel("\(field.label)：\(field.token)，\(field.explanation)")
        toolTip = token.isSelectable ? field.explanation : nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, place: true)
    }

    func arrange(width: CGFloat, place: Bool = false) -> CGFloat {
        var y: CGFloat = 9
        for label in [name, token, detail] {
            let size = label.cronSize(width: max(1, width - 12))
            if place { label.frame = NSRect(origin: NSPoint(x: 6, y: y), size: size) }
            y += size.height + 3
        }
        return y + 6
    }
}

private extension NSTextField {
    func cronSize(width: CGFloat) -> NSSize {
        let rect = NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
        let height = cell?.cellSize(forBounds: rect).height ?? intrinsicContentSize.height
        return NSSize(width: width, height: ceil(height))
    }
}

private final class CronPreview: ToolSurface {
    let zone = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
    private let clock = NSImageView()
    private let info = NSImageView()
    private let summary = NSTextField.toolLabel("", font: ToolFonts.sectionTitle, color: ToolPalette.accentHover)
    private let note = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let empty = NSTextField.toolLabel("", font: ToolFonts.compactBody, color: ToolPalette.textTertiary)
    private let upcoming = NSTextField.toolLabel("下次运行", font: ToolFonts.micro, color: ToolPalette.textSecondary)
    private let rows = (0..<5).map { index in
        let first = index == 0
        let local = NSTextField.toolLabel("", font: first ? ToolFonts.monoValueSmall : ToolFonts.monoLabel,
                                        color: first ? ToolPalette.accentHover : ToolPalette.textSecondary)
        let offset = NSTextField.toolLabel("", font: first ? ToolFonts.monoLabel : ToolFonts.monoCaption,
                                         color: first ? ToolPalette.accentHover : ToolPalette.textTertiary)
        local.setAccessibilityElement(false)
        offset.setAccessibilityElement(false)
        let row = CronPair(local, offset, spacing: 12)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        return row
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        summary.setAccessibilityRole(.init(rawValue: "AXHeading"))
        clock.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        clock.contentTintColor = ToolPalette.accentHover
        info.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        info.contentTintColor = ToolPalette.textSecondary
        for icon in [clock, info] {
            icon.setAccessibilityElement(false)
            addSubview(icon)
        }
        for label in [summary, note, empty, upcoming] {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            addSubview(label)
        }
        for row in rows { addSubview(row) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        summary.isSelectable = live
        for (index, row) in rows.enumerated() {
            (row.leading as? NSTextField)?.isSelectable = live
            (row.trailing as? NSTextField)?.isSelectable = live && index > 0
        }
    }

    func display(expression: String, workspace: CrontabToolWorkspaceModel, reduceMotion: Bool) {
        let identifier = workspace.previewTimeZoneIdentifier
        zone.isHidden = identifier == nil
        zone.stringValue = identifier.map { "时区 \($0)" } ?? ""
        zone.superview?.superview?.needsLayout = true
        summary.stringValue = CronScheduler.expressionSummary(expression) ?? ""
        summary.isHidden = summary.stringValue.isEmpty
        clock.isHidden = summary.isHidden
        note.stringValue = CronScheduler.dayMatchingExplanation(expression) ?? ""
        note.isHidden = note.stringValue.isEmpty
        info.isHidden = note.isHidden
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            empty.stringValue = "输入 cron 表达式后显示解析与下次运行。"
        } else if trimmed.lowercased() == "@reboot" {
            empty.stringValue = "@reboot 会在系统启动时执行，没有固定日历预览"
        } else {
            empty.stringValue = workspace.error == nil ? "" : "修正表达式后显示解析与下次运行。"
        }
        empty.isHidden = empty.stringValue.isEmpty
        let reveal = upcoming.isHidden && !workspace.nextRuns.isEmpty && !reduceMotion && window != nil
        upcoming.isHidden = workspace.nextRuns.isEmpty
        let local = Self.nextRunsDateFormatter
        local.timeZone = identifier.flatMap(TimeZone.init(identifier:)) ?? .current
        for (index, row) in rows.enumerated() {
            row.isHidden = !workspace.nextRuns.indices.contains(index)
            guard !row.isHidden else { continue }
            let date = workspace.nextRuns[index]
            let time = local.string(from: date)
            let right = index == 0 ? relativeLabel(for: date, reference: workspace.generatedAt ?? Date())
                                   : "UTC \(Self.utcRunFormatter.string(from: date))"
            (row.leading as? NSTextField)?.stringValue = time
            (row.trailing as? NSTextField)?.stringValue = right
            row.setAccessibilityLabel("\(time)，\(right)")
            row.needsLayout = true
        }
        if reveal {
            let visible: [NSView] = [upcoming] + rows.filter { !$0.isHidden }
            for label in visible { label.alphaValue = 0 }
            ToolMotion.AppKitPreset.toastEnter.animate {
                for label in visible { label.animator().alphaValue = 1 }
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, place: true)
    }

    func arrange(width: CGFloat, place: Bool = false) -> CGFloat {
        var y: CGFloat = 0
        func append(_ label: NSTextField, icon: NSImageView? = nil, gap: CGFloat = 0) {
            guard !label.isHidden else { return }
            if y > 0 { y += 12 }
            let imageSize = icon?.intrinsicContentSize ?? .zero
            let x = imageSize.width + gap
            let size = label.cronSize(width: max(0, width - x))
            if place {
                icon?.frame = NSRect(origin: NSPoint(x: 0, y: y), size: imageSize)
                label.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            }
            y += max(size.height, imageSize.height)
        }
        append(summary, icon: clock, gap: 8)
        append(note, icon: info, gap: 6)
        append(upcoming)
        for (index, row) in rows.enumerated() where !row.isHidden {
            y += index == 0 ? ToolMetrics.Spacing.sm : 6
            let height = row.intrinsicContentSize.height
            if place { row.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height
        }
        append(empty)
        return y
    }

    private func relativeLabel(for date: Date, reference: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(reference).rounded()))
        if seconds < 60 { return "\(seconds) 秒后" }
        let minutes = Int((Double(seconds) / 60).rounded())
        if minutes < 60 { return "\(minutes) 分钟后" }
        let hours = Int((Double(minutes) / 60).rounded())
        if hours < 48 { return "\(hours) 小时后" }
        let days = Int((Double(hours) / 24).rounded())
        return "\(days) 天后"
    }
    private static let nextRunsDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm (EEE)"
        return formatter
    }()

    private static let utcRunFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()
}
