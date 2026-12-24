import AppKit
import Combine

@MainActor
final class TimezoneViewerDisclosureExpansionStore: PersistentDisclosureExpansionStore {
    static let storageKey = "tools.timezoneViewer.collapsedSections.v1"

    init(defaults: UserDefaults = .standard) {
        super.init(storageKey: Self.storageKey, defaults: defaults)
    }
}

@MainActor
final class TimezoneViewerFavoriteStore: ObservableObject {
    static let storageKey = "tools.timezoneViewer.favorites.v1"

    @Published private(set) var favoriteKeys: Set<String>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.array(forKey: Self.storageKey) as? [String] ?? []
        self.favoriteKeys = Set(raw)
    }

    @discardableResult
    func toggle(keys: Set<String>) -> Bool {
        if keys.isSubset(of: favoriteKeys) {
            favoriteKeys.subtract(keys)
            persist()
            return false
        }

        favoriteKeys.formUnion(keys)
        persist()
        return true
    }

    private func persist() {
        defaults.set(favoriteKeys.sorted(), forKey: Self.storageKey)
    }
}

final class TimezoneViewerPageController: ToolPageController {
    private let list: TimezoneList
    private var ticks: AnyCancellable?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        list = TimezoneList(defaults: defaults, now: now)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("时区查看器", subtitle: "显示精选全球城市的当前时间，按大洲折叠并按 UTC 偏移量分组。",
                                semantic: .queryListWorkspace)
        page.addSection(ToolPanelView("时区列表", content: list))
        view = page
    }

    override func setEntryGeneration(_ generation: Int) {
        guard entryGeneration != generation else { return }
        super.setEntryGeneration(generation)
        updateClock()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateClock()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        ticks = nil
    }

    private func updateClock() {
        list.reduceMotion = reduceMotion
        list.live = entryGeneration > 0
        guard list.live, list.window != nil else {
            ticks = nil
            return
        }
        list.refresh()
        guard ticks == nil else { return }
        ticks = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak list] _ in
            list?.refresh()
        }
    }

    private static let timeFormat: Date.FormatString = "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)"
    private static let dateFormat: Date.FormatString = "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(weekday: .wide)"
    private static let dateLocale = Locale(identifier: "zh_CN")
    private static let dateCalendar = Calendar(identifier: .gregorian)

    @MainActor static func clockText(at instant: Date, in timezone: TimeZone) -> (time: String, date: String) {
        // 按该时刻的实际偏移换算墙上时间，所有城市共享同一时区的格式化器。
        let local = instant.addingTimeInterval(TimeInterval(timezone.secondsFromGMT(for: instant)))
        let time = local.formatted(.verbatim(timeFormat, timeZone: .gmt, calendar: .current))
        let date = local.formatted(.verbatim(dateFormat, locale: dateLocale, timeZone: .gmt, calendar: dateCalendar))
        return (time, date)
    }
}


private final class TimezoneList: ToolSurface {
    private struct Section: Equatable {
        let id: String
        let title: String
        let groups: [TimezoneGroup]
    }

    private let favorites: TimezoneViewerFavoriteStore
    private let expansion: TimezoneViewerDisclosureExpansionStore
    private let now: () -> Date
    private let scroll = NSScrollView()
    private let document = ToolSurface()
    private var sections: [Section] = []
    private var rows: [(header: TimezoneHeader, body: ToolSurface, cards: [TimezoneCard])] = []
    var reduceMotion = false
    var live = false {
        didSet {
            for row in rows { row.header.isEnabled = live }
        }
    }

    init(defaults: UserDefaults, now: @escaping () -> Date) {
        favorites = TimezoneViewerFavoriteStore(defaults: defaults)
        expansion = TimezoneViewerDisclosureExpansionStore(defaults: defaults)
        self.now = now
        super.init(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = document
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 夏令时切换会合并或拆分偏移分组。目录不变时只改时钟，保留按钮焦点和滚动位置。
    func refresh() {
        guard live else { return }
        let instant = now()
        let projection = TimezoneViewerProjection(favoriteKeys: favorites.favoriteKeys, date: instant)
        var next = projection.visibleRegions.map { Section(id: "region.\($0.region)", title: $0.region, groups: $0.groups) }
        if !projection.favoriteGroups.isEmpty {
            next.insert(Section(id: "favorites", title: "收藏", groups: projection.favoriteGroups), at: 0)
        }
        let changed = next != sections
        if changed { rebuild(next) }
        for row in rows where row.header.expanded {
            for card in row.cards { card.updateTime(instant) }
        }
        if changed { layoutSections(animated: false) }
    }

    private func rebuild(_ next: [Section]) {
        for row in rows {
            row.header.removeFromSuperview()
            row.body.removeFromSuperview()
        }
        sections = next
        rows = next.map { section in
            let header = TimezoneHeader(title: section.title, id: section.id) { [weak self] in
                self?.toggleSection(section.id)
            }
            header.isEnabled = live
            header.setExpanded(expansion.isExpanded(section.id), animated: false)
            let body = ToolSurface()
            body.clipsToBounds = true
            document.addSubview(header)
            document.addSubview(body)
            let cards = section.groups.map { group in
                let keys = group.favoriteKeys
                let card = TimezoneCard(group, favorite: section.id == "favorites") { [weak self] in
                    guard let self, self.live else { return }
                    if self.favorites.toggle(keys: keys) { self.expansion.expand("favorites") }
                    self.refresh()
                }
                body.addSubview(card)
                return card
            }
            return (header, body, cards)
        }
    }

    private func toggleSection(_ id: String) {
        guard live, let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let animate = !reduceMotion && !ToolMotion.systemReduceMotionEnabled
        expansion.toggle(id)
        let row = rows[index]
        let expanded = expansion.isExpanded(id)
        row.header.setExpanded(expanded, animated: animate)
        if expanded {
            let instant = now()
            for card in row.cards { card.updateTime(instant) }
        }
        if animate {
            ToolMotion.AppKitPreset.accordion.animate {
                layoutSections(animated: true)
            } completion: { [weak body = row.body, weak header = row.header] in
                if header?.expanded == false { body?.isHidden = true }
            }
        } else {
            layoutSections(animated: false)
        }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        layoutSections(animated: false)
        if document.frame.width != scroll.contentSize.width { layoutSections(animated: false) }
    }

    private func layoutSections(animated: Bool) {
        let inset = ToolMetrics.Spacing.sm
        let gap = ToolMetrics.Spacing.lg
        let width = scroll.contentSize.width
        let sectionWidth = max(0, width - 2 * inset)
        let cardWidth = max(0, sectionWidth - 2 * inset)
        var y = inset
        for row in rows {
            let header = NSRect(x: inset, y: y, width: sectionWidth, height: ToolMetrics.ControlHeight.bar44)
            (animated ? row.header.animator() : row.header).frame = header
            let expanded = row.header.expanded
            var height = inset
            for card in row.cards {
                card.star.isEnabled = expanded
                card.frame = NSRect(x: inset, y: height, width: cardWidth, height: card.height(for: cardWidth))
                height += card.frame.height + inset
            }
            if expanded || !animated { row.body.isHidden = !expanded }
            row.body.setAccessibilityHidden(!expanded)
            let body = NSRect(x: inset, y: header.maxY, width: sectionWidth, height: expanded ? height : 0)
            (animated ? row.body.animator() : row.body).frame = body
            y = body.maxY + gap
        }
        document.setFrameSize(NSSize(width: width, height: y + inset))
    }
}

private final class TimezoneHeader: NSButton {
    private let arrow = NSImageView()
    private let toggle: () -> Void
    private(set) var expanded = false
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ToolMotion.AppKitPreset.applyPressScale(to: self, pressed: isHighlighted && isEnabled, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }
    override var isFlipped: Bool { true }

    init(title: String, id: String, toggle: @escaping () -> Void) {
        self.toggle = toggle
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("timezone." + id)
        target = self
        action = #selector(activate)
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        arrow.contentTintColor = ToolPalette.textTertiary
        arrow.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.micro, weight: .semibold)
        arrow.setAccessibilityElement(false)
        arrow.frame = NSRect(x: 0, y: (ToolMetrics.ControlHeight.bar44 - 16) / 2, width: 16, height: 16)
        addSubview(arrow)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setExpanded(_ value: Bool, animated: Bool) {
        expanded = value
        setAccessibilityLabel(value ? "折叠\(title)" : "展开\(title)")
        setAccessibilityValue(value ? "已展开" : "已收起")
        let angle: CGFloat = value ? 90 : 0
        if animated {
            ToolMotion.AppKitPreset.accordion.animate { arrow.animator().frameCenterRotation = angle }
        } else {
            arrow.frameCenterRotation = angle
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        return sendAction(action, to: target)
    }
    @objc private func activate() { if isEnabled { toggle() } }

    override func layout() {
        super.layout()
        arrow.setFrameOrigin(NSPoint(x: bounds.width - 24, y: bounds.midY - 8))
    }

    override func draw(_ dirtyRect: NSRect) {
        if (hovering || isHighlighted) && isEnabled {
            ToolPalette.hoverFill.setFill()
            let radius = ToolMetrics.CornerRadius.control
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.bodyMedium(), .foregroundColor: ToolPalette.textPrimary]
        let height = (title as NSString).size(withAttributes: attributes).height
        (title as NSString).draw(at: NSPoint(x: 8, y: bounds.midY - height / 2), withAttributes: attributes)
    }
}

private final class TimezoneCard: ToolSurface {
    let star: ToolActionButton
    private let zone: TimeZone
    private let offset: NSTextField
    private let cities: NSTextField
    private let time = NSTextField.toolLabel("", font: ToolFonts.statValue)
    private let date = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)

    init(_ group: TimezoneGroup, favorite: Bool, toggle: @escaping () -> Void) {
        zone = group.cities[0].timezone
        offset = .toolLabel(group.offsetString, font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
        cities = .toolLabel(group.cityNames, font: ToolFonts.bodyMedium())
        let help = "\(favorite ? "取消收藏" : "收藏") \(group.offsetString)"
        star = ToolActionButton(help, symbol: favorite ? "star.fill" : "star", style: .icon, action: toggle)
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.field
        cities.lineBreakMode = .byWordWrapping
        cities.maximumNumberOfLines = 0
        star.contentTintColor = favorite ? ToolPalette.accent : ToolPalette.textSecondary
        star.setAccessibilitySelected(favorite)
        star.setAccessibilityValue(favorite ? "已开启" : "已关闭")
        for label in [offset, cities, time, date] { addSubview(label) }
        addSubview(star)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateTime(_ instant: Date) {
        let clock = TimezoneViewerPageController.clockText(at: instant, in: zone)
        if time.stringValue != clock.time { time.stringValue = clock.time }
        if date.stringValue != clock.date { date.stringValue = clock.date }
    }

    private func citySize(_ width: CGFloat) -> NSSize {
        let available = max(1, width - 2 * ToolMetrics.Spacing.panelInset - star.intrinsicContentSize.width - 12
                            - offset.intrinsicContentSize.width - 6)
        let rect = NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
        let height = cities.cell?.cellSize(forBounds: rect).height ?? cities.intrinsicContentSize.height
        return NSSize(width: available, height: ceil(height))
    }

    func height(for width: CGFloat) -> CGFloat {
        let first = max(citySize(width).height, offset.intrinsicContentSize.height)
        return 2 * ToolMetrics.Spacing.md + first + 8 + time.intrinsicContentSize.height + date.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        let x = ToolMetrics.Spacing.panelInset
        let y = ToolMetrics.Spacing.md
        let size = citySize(bounds.width)
        let first = max(size.height, offset.intrinsicContentSize.height)
        let badge = offset.intrinsicContentSize
        offset.frame = NSRect(origin: NSPoint(x: x, y: y + (first - badge.height) / 2), size: badge)
        cities.frame = NSRect(origin: NSPoint(x: offset.frame.maxX + 6, y: y), size: size)
        let button = star.intrinsicContentSize
        star.frame = NSRect(origin: NSPoint(x: bounds.width - x - button.width, y: bounds.midY - button.height / 2), size: button)
        for label in [time, date] {
            let top = label == time ? y + first : time.frame.maxY
            label.frame = NSRect(x: x, y: top + 4, width: max(0, star.frame.minX - x - 12), height: label.intrinsicContentSize.height)
        }
    }
}
