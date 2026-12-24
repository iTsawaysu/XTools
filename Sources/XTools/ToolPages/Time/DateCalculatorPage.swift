import XToolsCore
import AppKit
import Combine

@MainActor
final class DateCalcToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "date-calculator"

    static let key = ToolWorkspaceKey<DateCalcToolWorkspaceModel>(toolID: toolID) { preferences in
        DateCalcToolWorkspaceModel(preferences: preferences)
    }

    private static let modePreference = ToolPreferenceKey<Mode>.rawRepresentable(
        "tools.dateCalc.mode.v1",
        default: .interval
    )

    enum Mode: String, CaseIterable, Sendable {
        case interval
        case offset

        var title: String {
            switch self {
            case .interval: return "日期间隔"
            case .offset: return "日期加减"
            }
        }

        var panelTitle: String {
            switch self {
            case .interval: return "两日期间隔"
            case .offset: return "日期加减"
            }
        }
    }

    /// 当前模式；切换即写入偏好，重启后回到上次使用的模式（全新用户默认间隔）。
    @Published var mode: Mode {
        didSet {
            guard mode != oldValue else { return }
            preferences.set(mode, for: Self.modePreference)
        }
    }

    @Published var session = DateCalcWorkspace()

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        mode = preferences.value(for: Self.modePreference)
    }
}

final class DateCalcPageController: ToolPageController {
    private typealias Mode = DateCalcToolWorkspaceModel.Mode
    private let workspace: DateCalcToolWorkspaceModel
    private let panelHost = ToolSurface()
    private var content: (ToolDiagnosticPanelContent & DateCalculationContent)?
    private lazy var copyDays: ToolActionButton = ToolActionButton("复制总天数", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        guard let self else { return }
        self.copyText(self.workspace.session.totalDaysText, from: self.copyDays)
    }
    private lazy var copyResult: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        guard let self else { return }
        self.copyText(self.workspace.session.resultCopyText, from: self.copyResult)
    }

    init(workspace: DateCalcToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("日期计算", subtitle: "计算两个日期之间的间隔，或在某个日期上加减时间。",
                                semantic: .naturalHeightShortResultPanel)
        view = page
        let modes = NumberConversionOptions(items: Mode.allCases.map { ($0.rawValue, $0.title) }) { [weak self] id in
            guard let self, let mode = Mode(rawValue: id), mode != self.workspace.mode else { return }
            self.view.window?.makeFirstResponder(nil)
            self.workspace.mode = mode
        }
        page.addSection(modes, height: modes.intrinsicContentSize.height)
        panelHost.wantsLayer = true
        page.addSection(panelHost) { [weak self] width in
            let inner = max(0, width - 2 * IndexPanelMetrics.contentPadding)
            return ToolPanelView.height(forContent: self?.content?.height(for: inner) ?? 0)
        }
        workspace.$mode.removeDuplicates().sink { [weak self, weak modes] mode in
            guard let self else { return }
            modes?.select(mode.rawValue, reduceMotion: self.reduceMotion)
            self.present(mode)
        }.store(in: &observations)
        workspace.$session.dropFirst().sink { [weak self] session in
            guard let self else { return }
            self.content?.display(session, animated: self.canAnimate)
            self.view.needsLayout = true
        }.store(in: &observations)
    }

    private var canAnimate: Bool {
        entryGeneration > 0 && !reduceMotion && !ToolMotion.systemReduceMotionEnabled
    }

    private func present(_ mode: Mode) {
        let replacing = content != nil
        content?.setLive(false)
        panelHost.subviews.forEach { $0.removeFromSuperview() }
        let body: ToolDiagnosticPanelContent & DateCalculationContent
        switch mode {
        case .interval: body = DateIntervalPanel(workspace: workspace, owner: self)
        case .offset: body = DateOffsetPanel(workspace: workspace, owner: self)
        }
        content = body
        let panel = ToolPanelView(mode.panelTitle, content: body, accessory: mode == .interval ? copyDays : copyResult)
        panel.frame = panelHost.bounds
        panel.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        panelHost.addSubview(panel)
        body.display(workspace.session, animated: false)
        body.setLive(entryGeneration > 0)
        if replacing { settleContent(panel) }
        view.needsLayout = true
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        content?.setLive(generation > 0)
    }
}

@MainActor
private protocol DateCalculationContent {
    func display(_ session: DateCalcWorkspace, animated: Bool)
    func setLive(_ live: Bool)
    func height(for width: CGFloat) -> CGFloat
}

private final class DateIntervalPanel: ToolDiagnosticPanelContent, DateCalculationContent {
    private let heading = NSTextField.toolLabel("常用范围", font: ToolFonts.buttonSmall, color: ToolPalette.textSecondary)
    private let presets = ToolButtonStrip()
    private let start: ToolDateField
    private let end: ToolDateField
    private let inclusive = DateEndCheckbox(checkboxWithTitle: "包含结束日", target: nil, action: nil)
    private let hero = DateCalculationResult()
    private let grid: ToolStatGrid
    private let details: ToolKeyValueResults
    private let workspace: DateCalcToolWorkspaceModel

    init(workspace: DateCalcToolWorkspaceModel, owner: ToolPageController) {
        self.workspace = workspace
        start = ToolDateField(
            "开始日期", owner: owner, date: workspace.session.start,
            read: { workspace.session.startInput }, write: { workspace.session.startInput = $0 },
            onCommit: { workspace.session.commitStartInputDate($0) },
            onInvalidPaste: { workspace.session.markStartInvalidPaste() },
            onSelectDate: { workspace.session.applyStartDate($0) }, onToday: { workspace.session.setStartToday() }
        )
        end = ToolDateField(
            "结束日期", owner: owner, date: workspace.session.end,
            read: { workspace.session.endInput }, write: { workspace.session.endInput = $0 },
            onCommit: { workspace.session.commitEndInputDate($0) },
            onInvalidPaste: { workspace.session.markEndInvalidPaste() },
            onSelectDate: { workspace.session.applyEndDate($0) }, onToday: { workspace.session.setEndToday() }
        )
        grid = ToolStatGrid(labels: workspace.session.breakdownStats.map { $0.0 })
        details = ToolKeyValueResults(layout: .table, controller: owner, copyable: false)
        super.init(frame: .zero)
        for preset in DateCalcWorkspace.DiffPreset.allCases {
            presets.addSubview(ToolActionButton(preset.title, style: .badge) {
                workspace.session.applyPreset(preset)
            })
        }
        inclusive.font = ToolFonts.bodyPlain
        inclusive.setAccessibilityHelp("把结束日期当天也计入结果（+1 天）")
        inclusive.setAccessibilityLabel(inclusive.title)
        inclusive.target = self
        inclusive.action = #selector(changeInclusive)
        for child in [heading as NSView, presets, start, end, inclusive, hero, grid, details] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeInclusive() {
        guard inclusive.isEnabled, window != nil else { return }
        workspace.session.includeEndDate = inclusive.state == .on
    }

    func setLive(_ live: Bool) {
        start.setLive(live)
        end.setLive(live)
        inclusive.isEnabled = live
    }

    func display(_ session: DateCalcWorkspace, animated: Bool) {
        start.display(session.startInput, date: session.start, weekday: session.startWeekdayText)
        end.display(session.endInput, date: session.end, weekday: session.endWeekdayText)
        inclusive.state = session.includeEndDate ? .on : .off
        hero.display(session.totalDaysText, subtitle: session.direction, animated: animated)
        grid.display(session.breakdownStats.map { $0.1 })
        let totals = session.totals
        details.display([
            ("周数+天数", session.weeksDaysText),
            ("总小时", "\(abs(totals.hours)) 小时"),
            ("总分钟", "\(abs(totals.minutes)) 分钟")
        ])
        showError(session.diffError)
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        let fieldHeight = start.intrinsicContentSize.height
        let fieldsHeight = width >= 412 ? fieldHeight : fieldHeight * 2 + 12
        let header = diagnosticHeight + heading.intrinsicContentSize.height + 8 + 24
        let results = hero.intrinsicContentSize.height + grid.intrinsicContentSize.height + details.height(for: width)
        return header + fieldsHeight + 24 + results + 5 * 14
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        heading.frame = NSRect(x: -2, y: diagnosticHeight, width: width, height: heading.intrinsicContentSize.height)
        presets.frame = NSRect(x: 0, y: heading.frame.maxY + 8, width: width, height: 24)
        let fieldWidth = width >= 412 ? min(320, (width - 12) / 2) : width
        start.frame = NSRect(x: 0, y: presets.frame.maxY + 14, width: fieldWidth, height: start.intrinsicContentSize.height)
        end.frame = width >= 412 ? start.frame.offsetBy(dx: fieldWidth + 12, dy: 0)
            : start.frame.offsetBy(dx: 0, dy: start.frame.height + 12)
        inclusive.frame = NSRect(x: 0, y: end.frame.maxY + 14, width: inclusive.intrinsicContentSize.width, height: 24)
        hero.frame = NSRect(x: 0, y: inclusive.frame.maxY + 14, width: width, height: hero.intrinsicContentSize.height)
        grid.frame = NSRect(x: 0, y: hero.frame.maxY + 14, width: width, height: grid.intrinsicContentSize.height)
        details.frame = NSRect(x: 0, y: grid.frame.maxY + 14, width: width, height: details.height(for: width))
    }
}

private final class DateEndCheckbox: NSButton {
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .exterior
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { NSRect(x: 0, y: bounds.midY - 8, width: 16, height: 16) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: ToolMetrics.CornerRadius.keycap,
                     yRadius: ToolMetrics.CornerRadius.keycap).fill()
    }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        state = state == .on ? .off : .on
        return sendAction(action, to: target)
    }

    override var intrinsicContentSize: NSSize {
        let width = (title as NSString).size(withAttributes: [.font: ToolFonts.bodyPlain]).width
        return NSSize(width: 22 + ceil(width), height: ToolMetrics.ControlHeight.icon24)
    }

    override func draw(_ dirtyRect: NSRect) {
        let checked = state == .on
        let box = NSRect(x: 0, y: bounds.midY - 7, width: 14, height: 14)
        let shape = NSBezierPath(roundedRect: box, xRadius: ToolMetrics.CornerRadius.keycap,
                                 yRadius: ToolMetrics.CornerRadius.keycap)
        let fill: NSColor
        if checked {
            fill = hovering ? ToolPalette.accentHover : ToolPalette.accent
        } else {
            fill = hovering ? ToolPalette.activeFill : ToolPalette.utilityBackground
        }
        fill.setFill()
        shape.fill()
        if checked {
            let config = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.micro, weight: .bold)
                .applying(.init(paletteColors: [ToolPalette.onAccent]))
            NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)?.draw(in: box.insetBy(dx: 2, dy: 2))
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.bodyPlain, .foregroundColor: ToolPalette.textSecondary]
        let height = (title as NSString).size(withAttributes: attributes).height
        (title as NSString).draw(at: NSPoint(x: 22, y: bounds.midY - height / 2), withAttributes: attributes)
    }
}

private final class DateOffsetPanel: ToolDiagnosticPanelContent, DateCalculationContent {
    private let base: ToolDateField
    private let operation: NumberConversionOptions
    private let amount: DateOffsetAmount
    private let unit: NumberConversionOptions
    private let hero = DateCalculationResult()

    init(workspace: DateCalcToolWorkspaceModel, owner: ToolPageController) {
        base = ToolDateField(
            "基准日期", owner: owner, date: workspace.session.base,
            read: { workspace.session.baseInput }, write: { workspace.session.baseInput = $0 },
            onCommit: { workspace.session.commitBaseInputDate($0) },
            onInvalidPaste: { workspace.session.markBaseInvalidPaste() },
            onSelectDate: { workspace.session.applyBaseDate($0) }, onToday: { workspace.session.setBaseToday() }
        )
        operation = NumberConversionOptions(items: DateCalcWorkspace.Op.allCases.map { ($0.rawValue, $0.label) }) { id in
            if let op = DateCalcWorkspace.Op(rawValue: id) { workspace.session.op = op }
        }
        amount = DateOffsetAmount(workspace: workspace)
        unit = NumberConversionOptions(items: DateCalcEngine.Unit.allCases.map { ($0.rawValue, $0.label) }) { id in
            if let unit = DateCalcEngine.Unit(rawValue: id) { workspace.session.unit = unit }
        }
        super.init(frame: .zero)
        for child in [base as NSView, operation, amount, unit, hero] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        base.setLive(live)
        amount.setLive(live)
    }

    func display(_ session: DateCalcWorkspace, animated: Bool) {
        base.display(session.baseInput, date: session.base, weekday: session.baseWeekdayText)
        operation.select(session.op.rawValue, reduceMotion: !animated)
        amount.display(session.amount)
        unit.select(session.unit.rawValue, reduceMotion: !animated)
        hero.display(session.resultDateText, subtitle: session.resultWeekdayText,
                     footnote: session.resultRelativeToTodayText(), animated: animated)
        showError(session.baseInputError)
        needsLayout = true
    }

    private var controlsWidth: CGFloat {
        operation.intrinsicContentSize.width + amount.intrinsicContentSize.width + unit.intrinsicContentSize.width + 16
    }

    func height(for width: CGFloat) -> CGFloat {
        let controls = operation.intrinsicContentSize.height
        let h = width >= controlsWidth ? controls : 2 * controls + amount.intrinsicContentSize.height + 24
        return diagnosticHeight + base.intrinsicContentSize.height + h + hero.intrinsicContentSize.height + 28
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        base.frame = NSRect(x: 0, y: diagnosticHeight, width: min(width, 420), height: base.intrinsicContentSize.height)
        operation.frame = NSRect(origin: NSPoint(x: 0, y: base.frame.maxY + 14), size: operation.intrinsicContentSize)
        let horizontal = width >= controlsWidth
        let inputOrigin = horizontal
            ? NSPoint(x: operation.frame.maxX + 8, y: operation.frame.midY - amount.intrinsicContentSize.height / 2)
            : NSPoint(x: 0, y: operation.frame.maxY + 12)
        amount.frame = NSRect(origin: inputOrigin, size: amount.intrinsicContentSize)
        let unitOrigin = horizontal
            ? NSPoint(x: amount.frame.maxX + 8, y: operation.frame.minY)
            : NSPoint(x: 0, y: amount.frame.maxY + 12)
        unit.frame = NSRect(origin: unitOrigin, size: unit.intrinsicContentSize)
        hero.frame = NSRect(x: 0, y: unit.frame.maxY + 14, width: width, height: hero.intrinsicContentSize.height)
    }
}

/// 编辑中允许空串，失焦或回车再提交；超出上限时立即收敛。
private final class DateOffsetAmount: ToolSurface, NSTextFieldDelegate {
    private let field = IndexCaretTextField(frame: .zero)
    private let workspace: DateCalcToolWorkspaceModel
    private let limit = 100_000

    init(workspace: DateCalcToolWorkspaceModel) {
        self.workspace = workspace
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: "0", alignment: .center, contentInsets: .init(leading: 4, trailing: 4)
        )
        field.setAccessibilityLabel("日期加减")
        field.delegate = self
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 56, height: ToolMetrics.ControlHeight.compact28)
    }

    override func layout() {
        super.layout()
        field.frame = bounds
    }

    func setLive(_ live: Bool) {
        if !live, let editor = field.currentEditor(), field.window?.firstResponder === editor {
            field.window?.makeFirstResponder(nil)
        }
        field.isEditable = live
        field.isSelectable = live
    }

    func display(_ amount: Int) {
        guard field.currentEditor() == nil, field.stringValue != String(amount) else { return }
        field.setStringFromExternalBinding(String(amount))
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        stroke = ToolPalette.focusRing
        strokeWidth = 1.5
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        field.currentEditor()?.selectAll(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard field.isEditable, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let digits = field.stringValue.filter(\.isNumber)
        if let number = Int(digits), number > limit {
            field.setStringFromExternalBinding(String(limit))
            workspace.session.amount = limit
        } else if field.stringValue != digits {
            field.setStringFromExternalBinding(digits)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        stroke = .clear
        strokeWidth = 0
        let number = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? workspace.session.amount
        let normalized = min(limit, max(0, number))
        if workspace.session.amount != normalized { workspace.session.amount = normalized }
        if field.stringValue != String(normalized) { field.setStringFromExternalBinding(String(normalized)) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        control.window?.makeFirstResponder(nil)
        return true
    }
}

private final class DateCalculationResult: ToolSurface {
    private let value = ToolResultLabel(labelWithString: "")
    private let subtitle = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let footnote = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textTertiary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        value.font = ToolFonts.heroValue
        value.textColor = ToolPalette.accentHover
        value.wantsLayer = true
        for label in [value, subtitle, footnote] {
            label.alignment = .center
            addSubview(label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String, subtitle: String, footnote: String? = nil, animated: Bool) {
        if animated, value.stringValue != text {
            let transition = CATransition()
            transition.duration = ToolMotion.Duration.quick
            value.layer?.add(transition, forKey: "value")
        }
        value.stringValue = text
        self.subtitle.stringValue = subtitle
        self.footnote.isHidden = footnote == nil
        self.footnote.stringValue = footnote ?? ""
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        let height = value.intrinsicContentSize.height + 46 + subtitle.intrinsicContentSize.height
        return NSSize(width: NSView.noIntrinsicMetric, height: height + (footnote.isHidden ? 0 : 6 + footnote.intrinsicContentSize.height))
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 20
        for label in [value, subtitle, footnote] where !label.isHidden {
            label.frame = NSRect(x: 0, y: y, width: bounds.width, height: label.intrinsicContentSize.height)
            y = label.frame.maxY + 6
        }
    }
}
