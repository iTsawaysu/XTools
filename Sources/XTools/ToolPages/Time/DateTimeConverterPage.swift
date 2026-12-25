import AppKit
import XToolsCore

@MainActor
final class DateTimeToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "date-time-converter"

    static let key = ToolWorkspaceKey<DateTimeToolWorkspaceModel>(toolID: toolID) { _ in
        DateTimeToolWorkspaceModel()
    }

    @ObservedState var timestamp: String
    @ObservedState var humanTimeInput: ControlledHumanTimeInput
    @ObservedState var rows: [(label: String, value: String)]
    @ObservedState var timestampError: String?
    @ObservedState var humanError: String?
    @ObservedState var activeDate: Date?

    init(date: Date = Date()) {
        if let canonicalDate = TimestampInterpreter.canonicalWholeSecondDate(for: date) {
            timestamp = TimestampInterpreter.wholeSecondText(for: canonicalDate) ?? ""
            humanTimeInput = ControlledHumanTimeInput(date: canonicalDate, timeZone: TimeZone.current)
            rows = dateTimeResultRows(for: canonicalDate)
            activeDate = canonicalDate
        } else {
            timestamp = ""
            humanTimeInput = ControlledHumanTimeInput()
            rows = []
            timestampError = TimestampInterpreter.ValidationIssue.outOfRange.errorDescription
            activeDate = nil
        }
    }

    func parseTimestamp(_ text: String) {
        if timestamp != text { timestamp = text }
        switch TimestampInterpreter.evaluate(timestamp) {
        case .empty, .incomplete:
            timestampError = nil
        case .invalid(let issue):
            timestampError = issue.errorDescription
            rows = []
            activeDate = nil
        case .valid(let seconds):
            apply(Date(timeIntervalSince1970: seconds), timestampText: timestamp.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    var allRowsText: String {
        rows.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
    }

    func applyFromHumanTimeInput(_ date: Date) {
        apply(date, updateHumanInput: false)
    }

    func showHumanPasteError() {
        humanError = "无法识别时间。支持 ISO 8601 或 yyyy-MM-dd HH:mm:ss。"
    }

    func showNonexistentLocalTimeError() {
        humanError = "该本地时间因夏令时切换不存在，请改用跳变后的一小时（如 03:30）。"
    }

    func clearAll() {
        timestamp = ""
        humanTimeInput.clear()
        rows = []
        timestampError = nil
        humanError = nil
        activeDate = nil
    }

    func apply(_ date: Date, timestampText: String? = nil, updateHumanInput: Bool = true) {
        guard let canonicalDate = TimestampInterpreter.canonicalWholeSecondDate(for: date),
              let secondsText = TimestampInterpreter.wholeSecondText(for: canonicalDate),
              let millisecondsText = TimestampInterpreter.millisecondText(for: canonicalDate) else {
            timestampError = TimestampInterpreter.ValidationIssue.outOfRange.errorDescription
            return
        }

        timestampError = nil
        humanError = nil
        activeDate = canonicalDate

        let nextTimestamp = timestampText ?? secondsText
        if timestamp != nextTimestamp {
            timestamp = nextTimestamp
        }

        if updateHumanInput {
            humanTimeInput.replace(with: canonicalDate, timeZone: TimeZone.current)
        }

        rows = dateTimeResultRows(
            for: canonicalDate,
            secondsText: secondsText,
            millisecondsText: millisecondsText
        )
    }
}

final class DateTimePageController: ToolPageController {
    private let workspace: DateTimeToolWorkspaceModel
    private let timestamp: TimestampInput
    private let human: HumanTimePanel
    private lazy var copyAll: ToolActionButton = ToolActionButton("全部复制", symbol: IndexActionSymbol.copy, style: .secondary) { [weak self] in
        guard let self else { return }
        self.copyText(self.workspace.allRowsText, from: self.copyAll)
    }

    init(workspace: DateTimeToolWorkspaceModel) {
        self.workspace = workspace
        timestamp = TimestampInput("例如 1718900000", onChange: workspace.parseTimestamp)
        timestamp.submit = workspace.parseTimestamp
        human = HumanTimePanel(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("时间戳转换", subtitle: "Unix 时间戳与人类可读时间互转。", semantic: .naturalHeightShortResultPanel)
        view = page
        let now = ToolActionButton("现在", symbol: "clock", style: .secondary) { [weak self] in
            guard let self else { return }
            self.view.window?.makeFirstResponder(nil)
            self.workspace.apply(Date())
        }
        now.setActionLabel("使用当前时间")
        page.addSection(ToolPanelView("Unix 时间戳（秒）", content: timestamp, accessory: now)) { [timestamp] width in
            ToolPanelView.height(forContent: timestamp.height(forWidth: max(0, width - 2 * IndexPanelMetrics.contentPadding)))
        }
        page.addSection(ToolPanelView("人类可读时间（本地时区）", content: human)) { [human] _ in
            ToolPanelView.height(forContent: human.intrinsicContentSize.height)
        }
        let results = ToolKeyValueResults(layout: .table, controller: self)
        let clear = ToolActionButton("全部清空", symbol: IndexActionSymbol.clear, style: .quiet, action: workspace.clearAll)
        let actions = ToolButtonStrip()
        actions.addSubview(clear)
        actions.addSubview(copyAll)
        page.addResults("各格式", results, accessory: actions)
        workspace.$timestamp.sink { [weak timestamp] in timestamp?.display($0) }.store(in: &observations)
        workspace.$humanTimeInput.sink { [weak human] in human?.input.display($0) }.store(in: &observations)
        workspace.$timestampError.sink { [weak timestamp] in timestamp?.error = $0 }.store(in: &observations)
        workspace.$humanError.sink { [weak human, weak page] error in
            human?.showError(error)
            page?.needsLayout = true
        }.store(in: &observations)
        workspace.$rows.sink { [weak results, weak copyAll] rows in
            results?.display(rows, empty: IndexEmptyStateCopy.autoCalculate("时间戳或时间"))
            copyAll?.isEnabled = !rows.isEmpty
        }.store(in: &observations)
        let errors = workspace.$timestampError.combineLatest(workspace.$humanError)
        workspace.$timestamp.combineLatest(workspace.$humanTimeInput, workspace.$rows, errors)
            .sink { [weak clear] text, input, rows, errors in
                clear?.isEnabled = !text.isEmpty || !input.isEmpty || !rows.isEmpty || errors.0 != nil || errors.1 != nil
            }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        human.input.pasteboard = pasteboard
        human.input.setLive(generation > 0)
    }
}

private final class TimestampInput: ToolInputView {
    var submit: ((String) -> Void)?

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)), field.isEditable { submit?(field.stringValue) }
        return super.control(control, textView: textView, doCommandBy: selector)
    }
}

private final class HumanTimePanel: ToolDiagnosticPanelContent {
    private let heading = NSTextField.toolLabel("日期与时间", font: ToolFonts.buttonSmall, color: ToolPalette.textSecondary)
    let input: IndexControlledSegmentInput<ControlledHumanTimeInput>

    init(workspace: DateTimeToolWorkspaceModel) {
        input = IndexControlledSegmentInput(
            placeholder: "选择或粘贴时间", help: "支持粘贴 ISO 8601 或 yyyy-MM-dd HH:mm:ss",
            read: { workspace.humanTimeInput }, write: { workspace.humanTimeInput = $0 },
            onCommit: workspace.applyFromHumanTimeInput,
            onInvalidPaste: workspace.showHumanPasteError,
            onNonexistentLocalTime: workspace.showNonexistentLocalTimeError
        )
        super.init(frame: .zero)
        input.field.setAccessibilityLabel(heading.stringValue)
        addSubview(heading)
        addSubview(input)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let h = diagnosticHeight + heading.intrinsicContentSize.height + ToolMetrics.Spacing.sm + ToolMetrics.ControlHeight.field38
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }

    override func layout() {
        super.layout()
        heading.frame = NSRect(x: -2, y: diagnosticHeight, width: bounds.width, height: heading.intrinsicContentSize.height)
        input.frame = NSRect(x: 0, y: heading.frame.maxY + ToolMetrics.Spacing.sm, width: bounds.width, height: ToolMetrics.ControlHeight.field38)
    }
}

@MainActor
private enum DateTimeFormatters {
    static let iso8601: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.gregorianStartDate = HumanDateTimeConversion.gregorianStartDate
        formatter.dateFormat = "uuuu-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }()

    static let localMedium: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.gregorianStartDate = HumanDateTimeConversion.gregorianStartDate
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    static let utcRFC822: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.gregorianStartDate = HumanDateTimeConversion.gregorianStartDate
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter
    }()
}

@MainActor
private func dateTimeResultRows(for date: Date) -> [(label: String, value: String)] {
    guard let secondsText = TimestampInterpreter.wholeSecondText(for: date),
          let millisecondsText = TimestampInterpreter.millisecondText(for: date) else {
        return []
    }

    return dateTimeResultRows(for: date, secondsText: secondsText, millisecondsText: millisecondsText)
}

@MainActor
private func dateTimeResultRows(
    for date: Date,
    secondsText: String,
    millisecondsText: String
) -> [(label: String, value: String)] {
    let localHuman = HumanDateTimeConversion.string(from: date, timeZone: TimeZone.current)

    return [
        ("Unix 秒", secondsText),
        ("Unix 毫秒", millisecondsText),
        ("ISO 8601", DateTimeFormatters.iso8601.string(from: date)),
        ("人类时间（本地）", localHuman),
        ("本地时间（中文格式）", dateTimeLocalDisplayText(for: date)),
        ("UTC", dateTimeUTCDisplayText(for: date))
    ]
}

@MainActor
private func dateTimeLocalDisplayText(for date: Date) -> String {
    DateTimeFormatters.localMedium.string(from: date)
}

@MainActor
private func dateTimeUTCDisplayText(for date: Date) -> String {
    DateTimeFormatters.utcRFC822.string(from: date)
}
