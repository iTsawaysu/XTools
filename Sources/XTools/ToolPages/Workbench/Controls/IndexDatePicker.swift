import AppKit

/// 固定六周高度，切月时保持弹窗和导航按钮的位置。
final class IndexCalendarView: ToolSurface {
    private let calendar = Calendar.current
    private let selection: Date
    private let onSelect: (Date) -> Void
    private let reduceMotion: Bool
    private var navigation: IndexCalendarMonthNavigationState
    private let month = NSTextField.toolLabel("", font: ToolFonts.sectionTitle)
    private let grid = ToolSurface(frame: NSRect(x: 16, y: 80, width: 248, height: 212))
    private static let yearMonthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年 M月"
        return formatter
    }()

    init(selection: Date, reduceMotion: Bool, onSelect: @escaping (Date) -> Void) {
        self.selection = selection
        self.reduceMotion = reduceMotion
        self.onSelect = onSelect
        navigation = IndexCalendarMonthNavigationState(selection: selection, calendar: .current)
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 304))
        fill = ToolPalette.panelBackground
        let previous = ToolActionButton("上一个月", symbol: "chevron.left", style: .icon) { [weak self] in
            self?.navigate(-1)
        }
        let next = ToolActionButton("下一个月", symbol: "chevron.right", style: .icon) { [weak self] in
            self?.navigate(1)
        }
        previous.frame = NSRect(x: 16, y: 12, width: 28, height: 28)
        next.frame = NSRect(x: 236, y: 12, width: 28, height: 28)
        addSubview(previous)
        addSubview(next)
        month.alignment = .center
        month.wantsLayer = true
        let height = month.intrinsicContentSize.height
        month.frame = NSRect(x: 56, y: 26 - height / 2, width: 168, height: height)
        addSubview(month)
        for (column, title) in ["日", "一", "二", "三", "四", "五", "六"].enumerated() {
            let label = NSTextField.toolLabel(title, font: ToolFonts.buttonSmall, color: ToolPalette.textSecondary)
            label.alignment = .center
            let h = label.intrinsicContentSize.height
            label.frame = NSRect(x: 16 + CGFloat(column) * 248 / 7, y: 66 - h / 2, width: 248 / 7, height: h)
            addSubview(label)
        }
        grid.wantsLayer = true
        grid.layer?.masksToBounds = true
        addSubview(grid)
        populate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func navigate(_ offset: Int) {
        navigation.navigate(by: offset, calendar: calendar)
        if !reduceMotion && !ToolMotion.systemReduceMotionEnabled {
            let slide = CATransition()
            slide.type = .push
            slide.subtype = navigation.direction == .forward ? .fromRight : .fromLeft
            slide.duration = ToolMotion.Duration.base
            grid.layer?.add(slide, forKey: "days")
            month.layer?.add(slide, forKey: "month")
        }
        populate()
    }

    private func populate() {
        month.stringValue = Self.yearMonthFormatter.string(from: navigation.displayedMonth)
        grid.subviews.forEach { $0.removeFromSuperview() }
        for (index, day) in navigation.daySlots(calendar: calendar).enumerated() {
            guard let day else { continue }
            let button = CalendarDayButton(
                day: calendar.component(.day, from: day),
                selected: calendar.isDate(day, inSameDayAs: selection),
                today: calendar.isDateInToday(day)
            ) { [onSelect] in onSelect(day) }
            button.frame = NSRect(x: CGFloat(index % 7) * 248 / 7, y: CGFloat(index / 7) * 36,
                                  width: 248 / 7, height: 32)
            grid.addSubview(button)
        }
    }
}

private final class CalendarDayButton: NSButton {
    private let selectedDay: Bool
    private let today: Bool
    private let onSelect: () -> Void
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: false)
            needsDisplay = true
        }
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: false)
            needsDisplay = true
        }
    }

    init(day: Int, selected: Bool, today: Bool, onSelect: @escaping () -> Void) {
        selectedDay = selected
        self.today = today
        self.onSelect = onSelect
        super.init(frame: .zero)
        title = String(day)
        target = self
        action = #selector(choose)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        let base = ToolFonts.bodyLarge(weight: selected ? .semibold : .regular)
        font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: ToolMetrics.IconSize.medium) } ?? base
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(day) 日")
        setAccessibilitySelected(selected)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }

    @objc private func choose() {
        guard window != nil else { return }
        onSelect()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let radius = ToolMetrics.CornerRadius.control
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill: NSColor
        if selectedDay {
            fill = isHighlighted ? ToolPalette.accentPressed : hovering ? ToolPalette.accentHover : ToolPalette.accent
        } else if isHighlighted {
            fill = ToolPalette.activeFill
        } else if hovering {
            fill = ToolPalette.hoverFill
        } else if today {
            fill = ToolPalette.accentSoft
        } else {
            fill = .clear
        }
        fill.setFill()
        shape.fill()
        let color = selectedDay ? ToolPalette.onAccent : today ? ToolPalette.accent : ToolPalette.textPrimary
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? ToolFonts.bodyLarge, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                 withAttributes: attributes)
    }
}
