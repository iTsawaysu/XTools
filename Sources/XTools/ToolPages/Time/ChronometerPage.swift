import AppKit
import Combine
import XToolsCore

@MainActor
final class ChronometerToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "chronometer"

    static let key = ToolWorkspaceKey<ChronometerToolWorkspaceModel>(toolID: toolID) { _ in
        ChronometerToolWorkspaceModel()
    }

    @Published var chronometer = ChronometerState()
}

final class ChronometerPageController: ToolPageController {
    private let workspace: ChronometerToolWorkspaceModel
    private let now: () -> TimeInterval
    private let face: ChronometerFace
    private let records = ChronometerRecords()
    private var ticks: AnyCancellable?

    init(workspace: ChronometerToolWorkspaceModel, now: @escaping () -> TimeInterval = ChronometerContinuousTime.now) {
        self.workspace = workspace
        self.now = now
        face = ChronometerFace(workspace: workspace, now: now)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("计时器", subtitle: "秒表计时，支持计次与暂停。", semantic: .naturalHeightShortResultPanel)
        page.addSection(ToolPanelView("秒表", content: face), height: ToolPanelView.height(forContent: face.height))
        page.addSection(ToolPanelView("计次记录", content: records))
        view = page
        workspace.$chronometer.sink { [weak self] state in
            guard let self else { return }
            self.face.configure(state, live: self.entryGeneration > 0)
            self.records.display(state.laps, animated: self.entryGeneration > 0 && !self.reduceMotion)
            self.updateTimer(state)
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        guard entryGeneration != generation else { return }
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        face.configure(workspace.chronometer, live: generation > 0)
        updateTimer(workspace.chronometer)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateTimer(workspace.chronometer)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        ticks = nil
    }

    /// 切页只停止重绘。计时基准归工作区，返回时仍包含睡眠和后台经过的时间。
    private func updateTimer(_ state: ChronometerState) {
        face.display(state.elapsed(at: now()))
        guard entryGeneration > 0, state.isRunning, view.window != nil else {
            ticks = nil
            return
        }
        guard ticks == nil else { return }
        ticks = Timer.publish(every: 0.02, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            self.face.display(self.workspace.chronometer.elapsed(at: self.now()))
        }
    }
}

private final class ChronometerFace: ToolSurface {
    private let elapsed = NSTextField.toolLabel(ChronometerFormatter.format(0), font: ToolFonts.giantValueRounded, color: ToolPalette.accentHover)
    private let toggle: ToolActionButton
    private let lap: ToolActionButton
    private let reset: ToolActionButton

    init(workspace: ChronometerToolWorkspaceModel, now: @escaping () -> TimeInterval) {
        toggle = ToolActionButton("开始", symbol: "play.fill", style: .primary) { workspace.chronometer.toggle(at: now()) }
        lap = ToolActionButton("计次", symbol: "flag", style: .secondary) { workspace.chronometer.recordLap(at: now()) }
        reset = ToolActionButton("重置", symbol: IndexActionSymbol.reset, style: .secondary) { workspace.chronometer.reset() }
        super.init(frame: .zero)
        elapsed.alignment = .center
        elapsed.setAccessibilityLabel("已用时间")
        addSubview(elapsed)
        for button in [toggle, lap, reset] { addSubview(button) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { elapsed.intrinsicContentSize.height + 8 + ToolMetrics.ControlHeight.cta32 }

    func configure(_ state: ChronometerState, live: Bool) {
        let title = state.isRunning ? "暂停" : (state.hasElapsed ? "继续" : "开始")
        let help = state.isRunning ? "暂停计时" : (state.hasElapsed ? "继续计时" : "开始计时")
        toggle.title = title
        toggle.image = NSImage(systemSymbolName: state.isRunning ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        toggle.setActionLabel(title)
        toggle.setAccessibilityHelp(help)
        toggle.toolTip = live ? help : nil
        lap.isEnabled = state.canRecordLap
        reset.isEnabled = state.canReset
        needsLayout = true
    }

    func display(_ interval: TimeInterval) {
        let text = ChronometerFormatter.format(interval)
        guard elapsed.stringValue != text else { return }
        elapsed.stringValue = text
        elapsed.setAccessibilityValue(text)
    }

    override func layout() {
        super.layout()
        elapsed.frame = NSRect(x: 0, y: 0, width: bounds.width, height: elapsed.intrinsicContentSize.height)
        let buttons = [toggle, lap, reset]
        let width = buttons.reduce(CGFloat(16)) { $0 + $1.intrinsicContentSize.width }
        var x = (bounds.width - width) / 2
        let y = elapsed.frame.maxY + 8 + ToolMetrics.ControlHeight.cta32 / 2
        for button in buttons {
            let size = button.intrinsicContentSize
            button.frame = NSRect(origin: NSPoint(x: x, y: y - size.height / 2), size: size)
            x += size.width + 8
        }
    }
}

/// 表格只为可见记录生成行。页面占满视口，长列表在计次面板内滚动。
private final class ChronometerRecords: ToolSurface, NSTableViewDataSource, NSTableViewDelegate {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let outline = ToolSurface()
    private let empty = NSTextField.toolLabel(IndexEmptyStateCopy.noRecords, font: ToolFonts.bodyPlain, color: ToolPalette.textTertiary)
    private var laps: [ChronometerLap] = []
    private var rowWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("lap"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("计次记录")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        scroll.isHidden = true
        outline.radius = ToolMetrics.CornerRadius.field
        outline.stroke = ToolPalette.border
        outline.setAccessibilityElement(false)
        outline.isHidden = true
        addSubview(outline)
        addSubview(scroll)
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ values: [ChronometerLap], animated: Bool) {
        guard values != laps else { return }
        let insert = !laps.isEmpty && values.count == laps.count + 1 && values.dropFirst().elementsEqual(laps)
        laps = values
        let animate = animated && window != nil && !ToolMotion.systemReduceMotionEnabled
        empty.isHidden = !values.isEmpty
        scroll.isHidden = values.isEmpty
        outline.isHidden = values.isEmpty
        if insert {
            table.insertRows(at: IndexSet(integer: 0), withAnimation: animate ? [.slideDown, .effectFade] : [])
        } else {
            if animate {
                let fade = CATransition()
                fade.duration = values.isEmpty ? ToolMotion.ResultPresence.exitDuration : ToolMotion.ResultPresence.appearanceDuration
                layer?.add(fade, forKey: "laps")
            }
            table.reloadData()
            scroll.contentView.scroll(to: .zero)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = empty.intrinsicContentSize
        empty.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        scroll.frame = bounds
        let width = scroll.contentSize.width
        if let column = table.tableColumns.first, rowWidth != width, width > 0 {
            rowWidth = width
            column.width = width
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: laps.indices))
        }
        let end = laps.isEmpty ? 0 : table.rect(ofRow: laps.count - 1).maxY
        outline.frame = NSRect(x: 0, y: 0, width: width, height: min(bounds.height, end))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { laps.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rowWidth > 0 else { return tableView.rowHeight }
        return ChronometerRecordRow.height(for: laps[row], width: rowWidth)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("chronometer-lap")
        let view = tableView.makeView(withIdentifier: identifier, owner: self) as? ChronometerRecordRow ?? ChronometerRecordRow()
        view.identifier = identifier
        view.configure(laps[row], number: laps.count - row)
        return view
    }
}

private final class ChronometerRecordRow: ToolSurface {
    private let key = NSTextField.toolLabel("", font: ToolFonts.monoLabel, color: ToolPalette.textSecondary)
    private let value = ToolResultLabel(wrappingLabelWithString: "")
    private static let valueX: CGFloat = 13 + 130 + 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        value.font = ToolFonts.monoLabel
        value.textColor = ToolPalette.textSecondary
        value.lineBreakMode = .byCharWrapping
        value.maximumNumberOfLines = 0
        addSubview(key)
        addSubview(value)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func text(_ lap: ChronometerLap) -> String {
        "本次 \(ChronometerFormatter.format(lap.interval)) · 累计 \(ChronometerFormatter.format(lap.split))"
    }

    func configure(_ lap: ChronometerLap, number: Int) {
        key.stringValue = "#\(number)"
        value.stringValue = Self.text(lap)
    }

    static func height(for lap: ChronometerLap, width: CGFloat) -> CGFloat {
        let available = max(1, width - valueX - 13)
        let size = NSSize(width: available, height: .greatestFiniteMagnitude)
        let rect = (text(lap) as NSString).boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                        attributes: [.font: ToolFonts.monoLabel])
        return ceil(rect.height) + 19
    }

    override func layout() {
        super.layout()
        key.frame = NSRect(x: 11, y: 9, width: 134, height: key.intrinsicContentSize.height)
        value.frame = NSRect(x: Self.valueX - 2, y: 9, width: max(0, bounds.width - Self.valueX - 9), height: max(0, bounds.height - 19))
    }

    override func draw(_ dirtyRect: NSRect) {
        ToolPalette.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

private enum ChronometerContinuousTime {
    private static let clock = ContinuousClock()
    private static let origin = clock.now

    static func now() -> TimeInterval {
        let duration = origin.duration(to: clock.now)
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
