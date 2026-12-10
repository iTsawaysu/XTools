import AppKit
import XToolsCore

extension ToolPageController {
    /// 准备期间可能切换页面或更新输入，仅允许仍在场的请求写入剪贴板。
    @discardableResult
    func copyPreparedText(
        from button: ToolActionButton, prepareText: @escaping @MainActor () async -> String?
    ) -> Task<Void, Never>? {
        let generation = entryGeneration
        guard generation > 0, button.isLive else { return nil }
        return Task { @MainActor [weak self, weak button] in
            guard !Task.isCancelled, let value = await prepareText(), !Task.isCancelled,
                  let self, entryGeneration == generation, let button else { return }
            copyText(value, from: button)
        }
    }
}

final class RegexOptionsMenu: NSPopUpButton {
    private let choose: (String) -> Void
    private let options: [(String, String)]

    init(title: String, options: [(String, String)], choose: @escaping (String) -> Void) {
        self.choose = choose
        self.options = options
        super.init(frame: .zero, pullsDown: true)
        font = ToolFonts.buttonSmall
        addItem(withTitle: title)
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(title: option.1, action: #selector(selectOption(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            menu?.addItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let text = item(at: 0)?.title ?? ""
        let width = ceil((text as NSString).size(withAttributes: [.font: font ?? ToolFonts.buttonSmall]).width)
        return NSSize(width: max(52, width + 36), height: ToolMetrics.ControlHeight.compact28)
    }

    func display(title: String, label: String, selected: (String) -> Bool) {
        item(at: 0)?.title = title
        setAccessibilityLabel(label)
        for item in itemArray.dropFirst() {
            item.state = selected(options[item.tag].0) ? .on : .off
        }
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }

    @objc private func selectOption(_ sender: NSMenuItem) {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor, options.indices.contains(sender.tag) else { return }
        choose(options[sender.tag].0)
    }
}

/// 选项、状态和统计随左栏宽度换行，列表保留自己的滚动视口。
final class RegexPatternPanel: ToolSurface {
    let matches = RegexMatchList()
    private let input: ToolInputView
    private let flags: RegexOptionsMenu
    private let leadingSlash = NSTextField.toolLabel("/", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let trailingSlash = NSTextField.toolLabel("/", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let dot = ToolSurface()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let metrics = ToolSurface()
    private let banner: IndexDiagnosticBanner

    init(owner: ToolPageController, input: ToolInputView, flags: RegexOptionsMenu) {
        self.input = input
        self.flags = flags
        banner = IndexDiagnosticBanner(owner: owner)
        super.init(frame: .zero)
        dot.radius = 3
        status.font = ToolFonts.compactBody
        for item in [input, flags, leadingSlash, trailingSlash, dot, status, metrics, banner, matches] as [NSView] {
            addSubview(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(error: String?, message: String, tint: NSColor, stats: [(String, String)]) {
        banner.display(diagnostic: nil, message: error)
        status.stringValue = message
        status.textColor = tint
        dot.fill = tint
        metrics.subviews = stats.map { name, value in
            let label = NSTextField.toolLabel("", font: ToolFonts.caption())
            let text = NSMutableAttributedString(string: value, attributes: [
                .font: ToolFonts.monoLabel, .foregroundColor: ToolPalette.accentHover
            ])
            text.append(NSAttributedString(string: "  " + name, attributes: [
                .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textSecondary
            ]))
            label.attributedStringValue = text
            label.setAccessibilityLabel("\(name)：\(value)")
            return label
        }
        needsLayout = true
    }

    func setLive(_ live: Bool) {
        flags.isEnabled = live
        if !live {
            banner.closeDetails()
            flags.menu?.cancelTracking()
        }
        matches.setLive(live)
    }

    /// 窄窗口按实际状态行与诊断高度分配上栏，空列表把余量留给正文。
    func naturalHeight(width: CGFloat) -> CGFloat {
        let statusWidth = max(1, width - 13)
        let messageHeight = ceil(status.cell?.cellSize(forBounds: NSRect(
            x: 0, y: 0, width: statusWidth, height: .greatestFiniteMagnitude
        )).height ?? 16)
        let statWidth = metrics.subviews.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + 16 }
        let textWidth = (status.stringValue as NSString).size(withAttributes: [.font: ToolFonts.compactBody]).width
        let secondLine: CGFloat = statWidth > 0 && statWidth + textWidth > statusWidth ? 26 : 0
        return ToolMetrics.ControlHeight.field38 + (banner.isHidden ? 0 : 36)
            + 10 + messageHeight + secondLine + (matches.hasResults ? 144 : 0)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = ToolMetrics.ControlHeight.field38
        let flagSize = flags.intrinsicContentSize
        let flagsWidth = max(52, flagSize.width)
        flags.frame = NSRect(x: width - flagsWidth, y: (height - flagSize.height) / 2,
                             width: flagsWidth, height: flagSize.height)
        leadingSlash.frame = NSRect(x: 0, y: 10, width: 7, height: 18)
        trailingSlash.frame = NSRect(x: flags.frame.minX - 15, y: 10, width: 7, height: 18)
        input.frame = NSRect(x: 15, y: 0, width: max(0, trailingSlash.frame.minX - 23), height: height)
        banner.frame = NSRect(x: 0, y: height, width: width, height: banner.isHidden ? 0 : 36)
        let y = banner.frame.maxY + 10
        let metricsWidth = metrics.subviews.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + 16 } - 16
        let lineWidth = max(1, width - 13)
        status.preferredMaxLayoutWidth = lineWidth
        let statusSize = status.intrinsicContentSize
        let sameLine = statusSize.width + 16 + metricsWidth <= lineWidth
        dot.frame = NSRect(x: 0, y: y + 5, width: 6, height: 6)
        status.frame = NSRect(x: 13, y: y, width: min(lineWidth, statusSize.width + 1), height: statusSize.height)
        var x: CGFloat = 0
        var row: CGFloat = 0
        for item in metrics.subviews {
            let size = item.intrinsicContentSize
            if x + size.width > width, x > 0 {
                x = 0
                row += 24
            }
            item.frame = NSRect(origin: NSPoint(x: x, y: row), size: size)
            x += size.width + 16
        }
        metrics.frame = NSRect(x: sameLine ? max(0, width - metricsWidth) : 0,
                               y: sameLine ? y : status.frame.maxY + 10,
                               width: sameLine ? max(0, metricsWidth) : width,
                               height: metrics.subviews.isEmpty ? 0 : row + 16)
        let top = max(status.frame.maxY, metrics.frame.maxY) + 10
        matches.frame = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
    }
}

/// 结果可能包含一万条匹配。列表仅实例化可见行，并按列宽刷新换行高度。
final class RegexMatchList: ToolSurface, NSTableViewDataSource, NSTableViewDelegate {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let column = NSTableColumn(identifier: .init("matches"))
    private var matches: [RegexMatcher.Match] = []
    var hasResults: Bool { !matches.isEmpty }
    private var selected: Int?
    private var live = false
    var onSelect: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        table.autoresizingMask = [.width]
        scroll.documentView = table
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 8)
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        column.minWidth = 1
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("匹配详情")
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = floor(scroll.contentSize.width)
        guard width > 0, abs(column.width - width) > 0.5 else { return }
        column.width = width
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: matches.indices))
    }

    func setLive(_ active: Bool) {
        live = active
        table.isEnabled = active
    }

    func display(_ values: [RegexMatcher.Match], selected: Int?) {
        self.selected = selected
        matches = values
        scroll.isHidden = values.isEmpty
        table.reloadData()
        if values.isEmpty { scroll.contentView.scroll(to: .zero) }
        needsLayout = true
    }

    func select(_ index: Int?) {
        let previous = selected
        selected = index
        for row in [previous, selected].compactMap({ $0 }) where matches.indices.contains(row) {
            (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RegexMatchRow)?.highlight(row == selected)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        RegexMatchRow.height(matches[row], ordinal: row + 1, width: column.width)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("RegexMatch")
        let card = table.makeView(withIdentifier: id, owner: nil) as? RegexMatchRow ?? RegexMatchRow()
        card.identifier = id
        card.display(matches[row], ordinal: row + 1, selected: row == selected)
        card.onSelect = { [weak self] in
            guard let self, live, matches.indices.contains(row) else { return }
            onSelect?(row)
        }
        return card
    }
}

private final class RegexMatchRow: ToolSurface {
    private let number = NSTextField.toolLabel("", font: ToolFonts.monoLabel)
    private let value = ToolResultLabel(labelWithString: "")
    private let range = ToolResultLabel(labelWithString: "")
    private let captures = ToolResultLabel(labelWithString: "")
    private var selected = false
    private var hover: NSTrackingArea?
    private var hovered = false
    var onSelect: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = ToolMetrics.CornerRadius.field
        strokeWidth = 1
        value.font = ToolFonts.monoLabel
        range.font = ToolFonts.monoCaption
        range.textColor = ToolPalette.textSecondary
        for field in [value, captures] {
            field.lineBreakMode = .byCharWrapping
            field.maximumNumberOfLines = 0
            field.cell?.wraps = true
        }
        for item in [number, value, range, captures] { addSubview(item) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(choose)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var live: Bool {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return (enclosingScrollView?.documentView as? NSTableView)?.isEnabled == true
    }

    override var acceptsFirstResponder: Bool { live }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            choose()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard live else { return false }
        choose()
        return true
    }

    @objc private func choose() { if live { onSelect?() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        hover = tracking
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; highlight(selected) }
    override func mouseExited(with event: NSEvent) { hovered = false; highlight(selected) }

    func highlight(_ active: Bool) {
        selected = active
        setAccessibilitySelected(active)
        number.textColor = active ? ToolPalette.accentHover : ToolPalette.textSecondary
        fill = active ? ToolPalette.selectionFill : hovered ? ToolPalette.hoverFill : .clear
        stroke = active ? ToolPalette.accent.withAlphaComponent(0.55) : .clear
    }

    func display(_ match: RegexMatcher.Match, ordinal: Int, selected: Bool) {
        number.stringValue = "#\(ordinal)"
        value.stringValue = match.value
        range.stringValue = match.displayRange.label
        captures.attributedStringValue = Self.details(match)
        let span = match.displayRange
        setAccessibilityLabel("匹配 \(ordinal)，范围 \(span.start) 到 \(span.end)\(span.unitSuffix)")
        setAccessibilityValue(([match.value, range.stringValue, captures.stringValue]).joined(separator: "\n"))
        highlight(selected)
        needsLayout = true
    }

    private static func details(_ match: RegexMatcher.Match) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (title, group) in [("捕获", match.captures), ("命名组", match.groups)] where !group.isEmpty {
            result.append(NSAttributedString(string: (result.length == 0 ? "" : "\n") + title, attributes: [
                .font: ToolFonts.micro, .foregroundColor: ToolPalette.textTertiary
            ]))
            for (index, capture) in group.enumerated() {
                let tint = IndexTextAreaHighlightPalette.captureForeground(index)
                result.append(NSAttributedString(string: "\n│ \(capture.name)   ", attributes: [
                    .font: ToolFonts.monoLabel, .foregroundColor: tint
                ]))
                result.append(NSAttributedString(string: capture.displayRange.label, attributes: [
                    .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textSecondary
                ]))
                result.append(NSAttributedString(string: "\n  \(capture.value)", attributes: [
                    .font: ToolFonts.monoLabel, .foregroundColor: tint
                ]))
            }
        }
        if result.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.lineBreakMode = .byCharWrapping
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 3
    }

    private static func height(_ value: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(value.boundingRect(with: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude),
                                options: [.usesFontLeading, .usesLineFragmentOrigin]).height) + 2
    }

    static func height(_ match: RegexMatcher.Match, ordinal: Int, width: CGFloat) -> CGFloat {
        let contentWidth = max(1, width - 20)
        let numberWidth = Self.width("#\(ordinal)", font: ToolFonts.monoLabel)
        let rangeWidth = Self.width(match.displayRange.label, font: ToolFonts.monoCaption)
        let valueWidth = contentWidth - numberWidth - rangeWidth - 16
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.monoLabel, .paragraphStyle: paragraph]
        let rowHeight = max(16, height(NSAttributedString(string: match.value, attributes: attributes), width: valueWidth))
        if match.captures.isEmpty && match.groups.isEmpty { return 16 + rowHeight }
        return 24 + rowHeight + height(details(match), width: contentWidth)
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 20)
        let leading = Self.width(number.stringValue, font: ToolFonts.monoLabel)
        let trailing = Self.width(range.stringValue, font: ToolFonts.monoCaption)
        let detailsHeight = captures.stringValue.isEmpty ? 0 : Self.height(captures.attributedStringValue, width: width)
        let topHeight = max(16, bounds.height - 16 - (detailsHeight > 0 ? 8 + detailsHeight : 0))
        number.frame = NSRect(x: 10, y: 8, width: leading, height: 16)
        value.frame = NSRect(x: leading + 18, y: 8, width: max(0, width - leading - trailing - 16), height: topHeight)
        range.frame = NSRect(x: bounds.width - trailing - 10, y: 8, width: trailing, height: 16)
        captures.frame = NSRect(x: 10, y: value.frame.maxY + 8, width: width, height: detailsHeight)
        captures.isHidden = detailsHeight == 0
    }
}
