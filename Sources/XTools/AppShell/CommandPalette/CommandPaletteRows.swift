import AppKit

/// 同类结果保留按钮、辅助功能身份和滚动登记。文字高亮直接使用搜索引擎的索引。
final class CommandPaletteRow: NSButton {
    private struct SymbolCacheKey: Hashable {
        let name: String
        let active: Bool
        let appearance: NSAppearance.Name
        let highContrast: Bool
    }

    private struct DisplaySignature: Equatable {
        let text: String
        let subtitle: String?
        let systemImage: String
        let titleRanges: [NSRange]
        let subtitleRanges: [NSRange]
    }

    private static let truncatingParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }()

    private static let returnGlyphAttributes: [NSAttributedString.Key: Any] = [
        .font: ToolFonts.caption(), .foregroundColor: ToolPalette.textTertiary
    ]

    private static var configuredSymbolCache: [SymbolCacheKey: NSImage] = [:]

    let reveal = CommandPaletteRevealView()
    private weak var palette: CommandPaletteView?
    private(set) var item: CommandPaletteRowProjection
    private var heading = NSAttributedString(string: "")
    private var headingHeight: CGFloat = 0
    private var detail: NSAttributedString?
    private var detailHeight: CGFloat = 0
    private var systemImageName = ""
    private var displaySignature: DisplaySignature?
    private var active = false
    private var keyboard = false
    override var isFlipped: Bool { true }

    init(_ item: CommandPaletteRowProjection, palette: CommandPaletteView) {
        self.item = item
        self.palette = palette
        super.init(frame: .zero)
        isBordered = false
        title = ""
        focusRingType = .none
        target = self
        action = #selector(activate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("command-palette." + item.id)
        reveal.setAccessibilityElement(false)
        addSubview(reveal)
        CommandPaletteTrace.count(.revealMake, session: palette.session)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func activate() {
        guard let palette, reveal.lastConfiguredInputs?.session == palette.session else { return }
        palette.activate(item)
    }

    func configure(_ item: CommandPaletteRowProjection, in snapshot: CommandPaletteRowSnapshot) {
        guard let palette else { return }
        let annotation = snapshot.subtitleAnnotation(for: item)
        let text: String
        let subtitle: String?
        let systemImage: String
        switch item {
        case .tool(let entry):
            text = entry.title
            subtitle = annotation?.text ?? entry.categoryTitle
            systemImage = entry.systemImage
        case .command(let entry):
            text = entry.title
            subtitle = entry.subtitle
            systemImage = entry.systemImage
        case .sectionTitle, .empty:
            return
        }

        self.item = item
        let titleRanges = snapshot.titleHighlightRanges(for: item)
        let subtitleRanges = annotation?.highlightRanges ?? []
        let titleNSRanges = titleRanges.map { NSRange($0, in: text) }
        let subtitleNSRanges = subtitle.map { sub in subtitleRanges.map { NSRange($0, in: sub) } } ?? []
        let signature = DisplaySignature(
            text: text,
            subtitle: subtitle,
            systemImage: systemImage,
            titleRanges: titleNSRanges,
            subtitleRanges: subtitleNSRanges
        )
        if displaySignature != signature {
            displaySignature = signature
            systemImageName = systemImage
            heading = Self.highlighted(text, ranges: titleNSRanges,
                                       font: ToolFonts.bodyLarge, color: ToolPalette.textPrimary)
            headingHeight = heading.size().height
            if let subtitle {
                let attributedDetail = Self.highlighted(subtitle, ranges: subtitleNSRanges,
                                                        font: ToolFonts.caption(), color: ToolPalette.textTertiary)
                detail = attributedDetail
                detailHeight = attributedDetail.size().height
            } else {
                detail = nil
                detailHeight = 0
            }
            setAccessibilityLabel([text, subtitle].compactMap { $0 }.joined(separator: "、"))
            needsDisplay = true
        }

        let index = snapshot.selectableIndex(of: item)
        reveal.frame = bounds.insetBy(dx: 0, dy: 1)
        let inputs = CommandPaletteRowInputs(itemID: item.id, selectableIndex: index,
                                             session: palette.session, interactionEnabled: true)
        guard inputs != reveal.lastConfiguredInputs else { return }
        CommandPaletteTrace.count(.revealUpdate, session: palette.session)
        let lifecycle = palette.contentLifecycle
        reveal.configure(
            itemID: item.id, selectableIndex: index, registry: lifecycle.revealRegistry,
            session: palette.session, interactionEnabled: true,
            pointerMovementTracker: lifecycle.pointerMovementTracker
        ) { [weak self] in
            guard let self else { return }
            self.palette?.setActiveItem(self.item)
        }
    }

    func select(_ active: Bool, keyboard: Bool) {
        guard self.active != active || self.keyboard != keyboard else { return }
        self.active = active
        self.keyboard = keyboard
        setAccessibilitySelected(active)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if active {
            CommandPaletteSelectionHighlight.draw(in: bounds, keyboard: keyboard)
        }
        if isHighlighted {
            let radius = ToolMetrics.CornerRadius.field
            ToolPalette.hoverFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }

        let box = NSRect(x: 8, y: bounds.midY - 12, width: 24, height: 24)
        let radius = ToolMetrics.CornerRadius.nestedControl
        (active ? ToolPalette.accentSoft : ToolPalette.chipBed).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        if let image = Self.configuredSymbol(named: systemImageName, active: active, appearance: effectiveAppearance.name) {
            let scale = min(1, 21 / max(1, image.size.width), 21 / max(1, image.size.height))
            let width = image.size.width * scale
            let height = image.size.height * scale
            let target = NSRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let height = headingHeight
        let detailsHeight = detail != nil ? detailHeight + 1 : 0
        var line = NSRect(x: box.maxX + 10, y: bounds.midY - (height + detailsHeight) / 2,
                          width: max(0, bounds.width - (active ? 74 : 50)), height: height)
        heading.draw(in: line)
        if let detail {
            line.origin.y = line.maxY + 1
            line.size.height = detailHeight
            detail.draw(in: line)
        }
        if active {
            ("↩" as NSString).draw(at: CGPoint(x: bounds.maxX - 20, y: bounds.midY - 7),
                                   withAttributes: Self.returnGlyphAttributes)
        }
    }

    private static func configuredSymbol(
        named name: String,
        active: Bool,
        appearance: NSAppearance.Name
    ) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let key = SymbolCacheKey(
            name: name,
            active: active,
            appearance: appearance,
            highContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        if let cached = configuredSymbolCache[key] {
            return cached
        }
        let ink = active ? ToolPalette.accentHover : ToolPalette.textSecondary
        let config = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.tool, weight: .regular)
            .applying(.init(paletteColors: [ink]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return nil
        }
        if configuredSymbolCache.count > 256 {
            configuredSymbolCache.removeAll(keepingCapacity: true)
        }
        configuredSymbolCache[key] = image
        return image
    }

    private static func highlighted(
        _ text: String, ranges: [NSRange], font: NSFont, color: NSColor
    ) -> NSAttributedString {
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: truncatingParagraphStyle
        ]
        if ranges.isEmpty {
            return NSAttributedString(string: text, attributes: baseAttributes)
        }
        let value = NSMutableAttributedString(string: text, attributes: baseAttributes)
        for range in ranges {
            value.addAttribute(.foregroundColor, value: ToolPalette.accentHover, range: range)
        }
        return value
    }
}

final class CommandPaletteHintsBar: ToolSurface {
    var returnLabel = "跳转" {
        didSet {
            setAccessibilityLabel("↑↓ 浏览，↩ \(returnLabel)，esc 关闭")
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        ToolPalette.border.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 0.5).fill()
        let labels: [NSAttributedString.Key: Any] = [.font: ToolFonts.caption(), .foregroundColor: ToolPalette.textTertiary]
        var x: CGFloat = 14
        for (key, title) in [("↑↓", "浏览"), ("↩", returnLabel), ("esc", "关闭")] {
            let width = ceil((AppKitKeycap.spacedLabel(key) as NSString).size(withAttributes: [.font: ToolFonts.keycap]).width) + 14
            let size = (title as NSString).size(withAttributes: labels)
            if key == "esc" { x = bounds.maxX - 14 - width - 5 - size.width }
            AppKitKeycap.draw(key, in: NSRect(x: x, y: 7.5, width: width, height: 18))
            x += width + 5
            (title as NSString).draw(at: NSPoint(x: x, y: bounds.midY - size.height / 2), withAttributes: labels)
            x += size.width + 12
        }
    }
}
