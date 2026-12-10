import AppKit
import XToolsCore

/// 日期和时间字段共用诊断位置。面板负责外框，分段编辑器保留自身的焦点环。
class DatePanelContent: ToolSurface {
    private var diagnostic: ToolInputDiagnostic?
    private var error: String?
    var diagnosticHeight: CGFloat { diagnostic == nil ? 0 : ToolInputDiagnostic.height }

    func showError(_ message: String?) {
        guard error != message else { return }
        error = message
        diagnostic?.closeDetails()
        if let message, !message.isEmpty {
            let banner = diagnostic ?? ToolInputDiagnostic()
            if banner.superview == nil { addSubview(banner) }
            banner.display(message)
            if diagnostic == nil, let owner = banner.owner, owner.entryGeneration > 0 {
                owner.toastCenter?.announce(message)
            }
            diagnostic = banner
        } else {
            diagnostic?.removeFromSuperview()
            diagnostic = nil
        }
        if let panel = superview as? ToolPanelView {
            panel.stroke = diagnostic == nil ? .clear : ToolPalette.error.withAlphaComponent(0.55)
            panel.strokeWidth = diagnostic == nil ? 0.5 : 1
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        diagnostic?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: diagnosticHeight)
    }
}

final class ToolDateField: ToolSurface {
    private let heading: NSTextField
    private let weekday = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let input: IndexControlledSegmentInput<ControlledDateInput>
    private let today: ToolActionButton
    private let selectDate: (Date) -> Void
    private var date: Date
    private weak var owner: ToolPageController?
    private(set) var popover: NSPopover?
    private lazy var calendar = ToolActionButton("选择日期", symbol: "calendar", style: .icon) { [weak self] in
        self?.showCalendar()
    }

    init(
        _ title: String, owner: ToolPageController, date: Date,
        read: @escaping () -> ControlledDateInput,
        write: @escaping (ControlledDateInput) -> Void,
        onCommit: @escaping (Date) -> Void,
        onInvalidPaste: @escaping () -> Void,
        onSelectDate: @escaping (Date) -> Void,
        onToday: @escaping () -> Void
    ) {
        self.owner = owner
        self.date = date
        selectDate = onSelectDate
        heading = .toolLabel(title, font: ToolFonts.buttonSmall, color: ToolPalette.textSecondary)
        today = ToolActionButton("今天", style: .quiet, action: onToday)
        today.setActionLabel("设为今天")
        input = IndexControlledSegmentInput(
            placeholder: "2026-07-06", help: "支持输入 yyyy-MM-dd 或粘贴 yyyy/MM/dd", trailingInset: 82,
            read: read, write: write, onCommit: onCommit, onInvalidPaste: onInvalidPaste
        )
        super.init(frame: .zero)
        input.field.setAccessibilityLabel(title)
        calendar.onPark = { [weak self] in self?.closeCalendar() }
        addSubview(heading)
        addSubview(input)
        addSubview(today)
        addSubview(calendar)
        addSubview(weekday)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ source: ControlledDateInput, date: Date, weekday: String) {
        self.date = date
        input.display(source)
        self.weekday.stringValue = weekday
    }

    func setLive(_ live: Bool) {
        input.pasteboard = owner?.pasteboard
        input.setLive(live)
        if !live { closeCalendar() }
    }

    private func closeCalendar() {
        popover?.close()
        popover = nil
    }

    private func showCalendar() {
        guard let owner, owner.entryGeneration > 0, !isHiddenOrHasHiddenAncestor else { return }
        if popover?.isShown == true { closeCalendar(); return }
        let content = NSViewController()
        content.view = IndexCalendarView(selection: date, reduceMotion: owner.reduceMotion) { [weak self] choice in
            guard let self, self.popover?.isShown == true, self.owner?.entryGeneration != 0 else { return }
            self.selectDate(choice)
            self.closeCalendar()
        }
        let popup = NSPopover()
        popup.behavior = .transient
        popup.animates = !owner.reduceMotion && !ToolMotion.systemReduceMotionEnabled
        popup.contentViewController = content
        popover = popup
        popup.show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }

    override var intrinsicContentSize: NSSize {
        let labels = heading.intrinsicContentSize.height + weekday.intrinsicContentSize.height
        return NSSize(width: NSView.noIntrinsicMetric, height: labels + ToolMetrics.ControlHeight.field38 + 2 * ToolMetrics.Spacing.sm)
    }

    override func layout() {
        super.layout()
        let gap = ToolMetrics.Spacing.sm
        heading.frame = NSRect(x: -2, y: 0, width: bounds.width, height: heading.intrinsicContentSize.height)
        input.frame = NSRect(x: 0, y: heading.frame.maxY + gap, width: bounds.width, height: ToolMetrics.ControlHeight.field38)
        calendar.frame = NSRect(x: bounds.width - 30, y: input.frame.midY - 12, width: 24, height: 24)
        today.frame = NSRect(x: bounds.width - 78, y: input.frame.midY - 14, width: 46, height: 28)
        weekday.frame = NSRect(x: -2, y: input.frame.maxY + gap, width: bounds.width, height: weekday.intrinsicContentSize.height)
    }
}
