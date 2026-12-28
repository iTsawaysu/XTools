import AppKit
import XToolsCore

extension ToolPageController {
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
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }

    init(title: String, options: [(String, String)], choose: @escaping (String) -> Void) {
        self.choose = choose
        self.options = options
        super.init(frame: .zero, pullsDown: true)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        font = ToolFonts.buttonSmall
        contentTintColor = ToolPalette.textPrimary
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        addItem(withTitle: title)
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(title: option.1, action: #selector(selectOption(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            menu?.addItem(item)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: ToolMetrics.CornerRadius.control,
                                 yRadius: ToolMetrics.CornerRadius.control)
        ((isHighlighted || hovering) && isEnabled ? ToolPalette.activeFill : ToolPalette.utilityBackground).setFill()
        shape.fill()
        ToolPalette.border.setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let title = item(at: 0)?.title ?? ""
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? ToolFonts.buttonSmall, .foregroundColor: isEnabled ? ToolPalette.textPrimary : ToolPalette.textTertiary
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: 10, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        LucideIconRenderer.draw(
            symbol: "chevron.down",
            in: NSRect(x: bounds.width - 18, y: bounds.midY - 5, width: 10, height: 10),
            color: ToolPalette.textSecondary
        )
    }

    override var intrinsicContentSize: NSSize {
        let text = item(at: 0)?.title ?? ""
        let width = ceil((text as NSString).size(withAttributes: [.font: font ?? ToolFonts.buttonSmall]).width)
        return NSSize(width: max(52, width + 32), height: ToolMetrics.ControlHeight.compact28)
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

final class RegexPatternPanel: ToolSurface {
    let matches = RegexMatchList()
    var onSelectPreset: ((RegexMatcher.Preset) -> Void)?
    private let input: ToolInputView
    private let flags: RegexOptionsMenu
    private let leadingSlash = NSTextField.toolLabel("/", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let trailingSlash = NSTextField.toolLabel("/", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let metrics = ToolSurface()
    private let banner: IndexDiagnosticBanner
    private let guideCard = ToolSurface()
    private let guideTitle = NSTextField.toolLabel("常用模板与语法速查", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private var quickButtons: [ToolActionButton] = []
    private let syntaxRows: [(token: NSTextField, desc: NSTextField)] = [
        ("\\d / \\w / \\s", "数字 / 单词字符 / 空白"),
        ("^ / $ / \\b", "行首 / 行尾 / 词边界"),
        ("(?<name>...)", "命名捕获组"),
        ("a+? / a*?", "非贪婪量词"),
        ("(?=...) / (?!...)", "正/负向前瞻（自动切换 ICU）")
    ].map {
        (NSTextField.toolLabel($0.0, font: ToolFonts.monoCaption, color: ToolPalette.accent),
         NSTextField.toolLabel($0.1, font: ToolFonts.caption(), color: ToolPalette.textSecondary))
    }

    init(owner: ToolPageController, input: ToolInputView, flags: RegexOptionsMenu) {
        self.input = input
        self.flags = flags
        banner = IndexDiagnosticBanner(owner: owner)
        super.init(frame: .zero)
        status.font = ToolFonts.compactBody
        guideCard.fill = ToolPalette.editorBackground
        guideCard.stroke = ToolPalette.border
        guideCard.strokeWidth = ToolMetrics.BorderWidth.hairline
        guideCard.radius = ToolMetrics.CornerRadius.field
        guideCard.addSubview(guideTitle)
        for preset in RegexMatcher.presets.prefix(6) {
            let btn = ToolActionButton(preset.title, style: .snippet) { [weak self] in
                self?.onSelectPreset?(preset)
            }
            quickButtons.append(btn)
            guideCard.addSubview(btn)
        }
        for row in syntaxRows {
            guideCard.addSubview(row.token)
            guideCard.addSubview(row.desc)
        }
        for item in [input, flags, leadingSlash, trailingSlash, status, metrics, banner, guideCard, matches] as [NSView] {
            addSubview(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(error: String?, message: String, tint: NSColor, stats: [(String, String)]) {
        banner.display(diagnostic: nil, message: error)
        status.stringValue = message
        status.textColor = tint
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
        let lineWidth = max(1, width)
        status.preferredMaxLayoutWidth = lineWidth
        let statusSize = status.intrinsicContentSize
        let sameLine = statusSize.width + 16 + metricsWidth <= lineWidth
        status.frame = NSRect(x: 0, y: y, width: min(lineWidth, statusSize.width + 1), height: statusSize.height)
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
        let top = max(status.frame.maxY, metrics.frame.maxY) + 12
        let remaining = max(0, bounds.height - top)
        matches.frame = NSRect(x: 0, y: top, width: width, height: remaining)
        let showGuide = !matches.hasResults && remaining >= 140
        guideCard.isHidden = !showGuide
        if showGuide {
            let pad: CGFloat = 12
            let innerW = max(1, width - pad * 2)
            let th = guideTitle.toolFittingSize.height
            guideTitle.frame = NSRect(x: pad, y: pad, width: innerW, height: th)
            var cx = pad
            var cy = guideTitle.frame.maxY + 8
            for btn in quickButtons {
                let s = btn.intrinsicContentSize
                if cx + s.width > width - pad, cx > pad {
                    cx = pad
                    cy += s.height + 6
                }
                btn.frame = NSRect(x: cx, y: cy, width: min(innerW, s.width), height: s.height)
                cx += s.width + 6
            }
            var ry = cy + ToolMetrics.ControlHeight.icon24 + 14
            for row in syntaxRows {
                let rh = max(row.token.toolFittingSize.height, row.desc.toolFittingSize.height)
                let tokW: CGFloat = min(130, innerW * 0.45)
                row.token.frame = NSRect(x: pad, y: ry, width: tokW, height: rh)
                row.desc.frame = NSRect(x: pad + tokW + 8, y: ry, width: max(0, innerW - tokW - 8), height: rh)
                ry += rh + 7
            }
            guideCard.frame = NSRect(x: 0, y: top, width: width, height: min(remaining, ry + pad - 4))
        }
    }
}

final class RegexMatchList: ToolSurface, NSTableViewDataSource, NSTableViewDelegate {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let column = NSTableColumn(identifier: .init("matches"))
    private var matches: [RegexMatcher.Match] = []
    private var cachedRowHeights: [CGFloat] = []
    private var cachedHeightWidth: CGFloat = 0
    var hasResults: Bool { !matches.isEmpty }
    private var selected: Int?
    private var live = false
    var onSelect: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.isHidden = true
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
        invalidateRowHeights(forWidth: width)
        if !matches.isEmpty {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: matches.indices))
        }
    }

    func setLive(_ active: Bool) {
        live = active
        table.isEnabled = active
    }

    func display(_ values: [RegexMatcher.Match], selected: Int?) {
        if matches == values {
            select(selected)
            return
        }
        self.selected = selected
        matches = values
        invalidateRowHeights(forWidth: column.width)
        scroll.isHidden = values.isEmpty
        table.reloadData()
        if values.isEmpty { scroll.contentView.scroll(to: .zero) }
        needsLayout = true
    }

    private func invalidateRowHeights(forWidth width: CGFloat) {
        cachedHeightWidth = width
        cachedRowHeights = Array(repeating: -1, count: matches.count)
    }

    func select(_ index: Int?) {
        let previous = selected
        guard previous != index else { return }
        selected = index
        for row in [previous, selected].compactMap({ $0 }) where matches.indices.contains(row) {
            (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RegexMatchRow)?.highlight(row == selected)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let width = column.width
        if abs(cachedHeightWidth - width) > 0.5 || cachedRowHeights.count != matches.count {
            invalidateRowHeights(forWidth: width)
        }
        let cached = cachedRowHeights[row]
        if cached > 0 { return cached }
        let computed = RegexMatchRow.height(matches[row], ordinal: row + 1, width: width)
        cachedRowHeights[row] = computed
        return computed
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
        wantsLayer = true
        focusRingType = .exterior
        radius = ToolMetrics.CornerRadius.field
        strokeWidth = 0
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
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.field, yRadius: ToolMetrics.CornerRadius.field).fill()
    }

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

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !live)
        highlight(selected)
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !live)
        highlight(selected)
    }

    func highlight(_ active: Bool) {
        selected = active
        setAccessibilitySelected(active)
        number.textColor = active ? ToolPalette.accent : ToolPalette.textSecondary
        fill = active ? ToolPalette.selectionFill : hovered ? ToolPalette.hoverFill : .clear
        stroke = .clear
        strokeWidth = 0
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
                result.append(NSAttributedString(string: "\n  \(capture.name)   ", attributes: [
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

    private struct FontMetrics {
        let monoLabelAdvance: CGFloat
        let monoLabelLineHeight: CGFloat
        let monoCaptionAdvance: CGFloat
        let microLineHeight: CGFloat
    }

    private static let cachedMetrics: FontMetrics = {
        let monoLabelSize = ("0" as NSString).size(withAttributes: [.font: ToolFonts.monoLabel])
        let monoCaptionSize = ("0" as NSString).size(withAttributes: [.font: ToolFonts.monoCaption])
        let microSize = ("Ag" as NSString).size(withAttributes: [.font: ToolFonts.micro])
        return FontMetrics(
            monoLabelAdvance: max(1, monoLabelSize.width),
            monoLabelLineHeight: ceil(monoLabelSize.height),
            monoCaptionAdvance: max(1, monoCaptionSize.width),
            microLineHeight: ceil(microSize.height)
        )
    }()

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 3
    }

    private static func height(_ value: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(value.boundingRect(with: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude),
                                options: [.usesFontLeading, .usesLineFragmentOrigin]).height) + 2
    }

    private static func digitCount(_ value: Int) -> Int {
        var n = value
        var digits = 1
        while n >= 10 {
            n /= 10
            digits += 1
        }
        return digits
    }

    private static func estimatedVisualColumns(_ text: String) -> Int {
        var columns = 0
        for byte in text.utf8 {
            if byte < 0x80 {
                columns += 1
            } else if byte >= 0xC0 {
                columns += 2
            }
        }
        return columns
    }

    private static func estimatedWrappedLineCount(_ text: String, maxColumnsPerLine: Int) -> Int {
        let limit = max(1, maxColumnsPerLine)
        var lines = 1
        var currentLineColumns = 0
        var mutable = text
        mutable.withUTF8 { bytes in
            let count = bytes.count
            var i = 0
            while i < count {
                let byte = bytes[i]
                if byte == 0x0A {
                    lines += 1
                    currentLineColumns = 0
                    i += 1
                } else if byte == 0x0D {
                    lines += 1
                    currentLineColumns = 0
                    i += (i + 1 < count && bytes[i + 1] == 0x0A) ? 2 : 1
                } else if byte == 0x09 {
                    let tabColumns = 4 - (currentLineColumns % 4)
                    if currentLineColumns + tabColumns > limit, currentLineColumns > 0 {
                        lines += 1
                        currentLineColumns = tabColumns
                    } else {
                        currentLineColumns += tabColumns
                    }
                    i += 1
                } else if byte < 0x80 {
                    if currentLineColumns + 1 > limit, currentLineColumns > 0 {
                        lines += 1
                        currentLineColumns = 1
                    } else {
                        currentLineColumns += 1
                    }
                    i += 1
                } else if byte == 0xC2, i + 1 < count, bytes[i + 1] == 0x85 {
                    lines += 1
                    currentLineColumns = 0
                    i += 2
                } else if byte == 0xE2, i + 2 < count, bytes[i + 1] == 0x80,
                          (bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9) {
                    lines += 1
                    currentLineColumns = 0
                    i += 3
                } else if byte >= 0xC0 {
                    if currentLineColumns + 2 > limit, currentLineColumns > 0 {
                        lines += 1
                        currentLineColumns = 2
                    } else {
                        currentLineColumns += 2
                    }
                    i += 1
                } else {
                    i += 1
                }
            }
        }
        return lines
    }

    static func height(_ match: RegexMatcher.Match, ordinal: Int, width: CGFloat) -> CGFloat {
        let metrics = cachedMetrics
        let contentWidth = max(1, width - 20)
        let numberWidth = ceil(CGFloat(digitCount(ordinal) + 1) * metrics.monoLabelAdvance) + 3
        let rangeCols = estimatedVisualColumns(match.displayRange.label)
        let rangeWidth = ceil(CGFloat(rangeCols) * metrics.monoCaptionAdvance) + 3
        let valueWidth = max(1, contentWidth - numberWidth - rangeWidth - 16)
        let valueMaxCols = max(1, Int(floor(max(1, valueWidth - 4) / metrics.monoLabelAdvance)))
        let valueLines = estimatedWrappedLineCount(match.value, maxColumnsPerLine: valueMaxCols)
        let rowHeight = max(16, ceil(CGFloat(valueLines) * metrics.monoLabelLineHeight) + 2)
        if match.captures.isEmpty && match.groups.isEmpty { return 16 + rowHeight }

        let detailsMaxCols = max(1, Int(floor(max(1, contentWidth - 4) / metrics.monoLabelAdvance)))
        let lineSpacing: CGFloat = 4
        var totalHeight: CGFloat = 0
        var totalLines = 0

        func addSection(group: [RegexMatcher.Capture]) {
            guard !group.isEmpty else { return }
            totalHeight += metrics.microLineHeight
            totalLines += 1
            for capture in group {
                let headerCols = 5 + estimatedVisualColumns(capture.name) + estimatedVisualColumns(capture.displayRange.label)
                let headerLines = max(1, (headerCols + detailsMaxCols - 1) / detailsMaxCols)
                let valueLines = estimatedWrappedLineCount("  " + capture.value, maxColumnsPerLine: detailsMaxCols)
                totalHeight += CGFloat(headerLines + valueLines) * metrics.monoLabelLineHeight
                totalLines += headerLines + valueLines
            }
        }

        addSection(group: match.captures)
        addSection(group: match.groups)
        if totalLines > 1 {
            totalHeight += CGFloat(totalLines - 1) * lineSpacing
        }
        return 24 + rowHeight + ceil(totalHeight) + 2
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
