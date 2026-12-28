import AppKit

private final class PaletteLayerButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class CommandPaletteRow: NSButton {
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

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override class var cellClass: AnyClass? {
        get { PaletteLayerButtonCell.self }
        set {}
    }

    let reveal = CommandPaletteRevealView()
    private weak var palette: CommandPaletteView?
    private(set) var item: CommandPaletteRowProjection
    private var displaySignature: DisplaySignature?
    private var active = false
    private var keyboard = false

    private let iconView = LucideIconView(size: ToolMetrics.IconSize.tool)
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let railLayer = CALayer()

    init(_ item: CommandPaletteRowProjection, palette: CommandPaletteView) {
        self.item = item
        self.palette = palette
        super.init(frame: .zero)
        isBordered = false
        title = ""
        focusRingType = .none
        wantsLayer = true
        target = self
        action = #selector(activate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("command-palette." + item.id)

        reveal.setAccessibilityElement(false)
        iconView.setAccessibilityElement(false)
        titleLabel.setAccessibilityElement(false)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        detailLabel.setAccessibilityElement(false)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        railLayer.cornerRadius = 1.5
        railLayer.isHidden = true
        layer?.addSublayer(railLayer)

        addSubview(reveal)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(detailLabel)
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
            iconView.symbolName = systemImage
            titleLabel.attributedStringValue = Self.highlighted(
                text, ranges: titleNSRanges,
                font: ToolFonts.bodyLarge, color: ToolPalette.textPrimary
            )
            if let subtitle {
                detailLabel.attributedStringValue = Self.highlighted(
                    subtitle, ranges: subtitleNSRanges,
                    font: ToolFonts.caption(), color: ToolPalette.textTertiary
                )
                detailLabel.isHidden = false
            } else {
                detailLabel.stringValue = ""
                detailLabel.isHidden = true
            }
            setAccessibilityLabel([text, subtitle].compactMap { $0 }.joined(separator: "、"))
            needsLayout = true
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

    override func layout() {
        super.layout()
        reveal.frame = bounds.insetBy(dx: 0, dy: 1)
        let side: CGFloat = 16
        iconView.frame = NSRect(x: 12, y: bounds.midY - side / 2, width: side, height: side)
        let th = ceil(titleLabel.toolFittingSize.height)
        let dh = detailLabel.isHidden ? 0 : ceil(detailLabel.toolFittingSize.height)
        let totalH = th + (dh > 0 ? dh + 1 : 0)
        let textX: CGFloat = 38
        let textW = max(0, bounds.width - textX - 14)
        titleLabel.frame = NSRect(x: textX, y: bounds.midY - totalH / 2, width: textW, height: th)
        if !detailLabel.isHidden {
            detailLabel.frame = NSRect(x: textX, y: titleLabel.frame.maxY + 1, width: textW, height: dh)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        railLayer.frame = CGRect(x: 2, y: bounds.midY - 8, width: 2.5, height: 16)
        CATransaction.commit()
    }

    override func updateLayer() {
        guard let layer else { return }
        var bg: CGColor?
        var rail: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isHighlighted {
                bg = ToolPalette.activeFill.cgColor
            } else if active {
                bg = ToolPalette.selectionFill.cgColor
            }
            rail = ToolPalette.accent.cgColor
        }
        layer.backgroundColor = bg
        layer.cornerRadius = ToolMetrics.CornerRadius.field
        layer.cornerCurve = .continuous
        railLayer.isHidden = !active
        railLayer.backgroundColor = rail
        iconView.tintColor = active ? ToolPalette.accent : ToolPalette.textSecondary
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
    private let browseKey = AppKitKeycapView("↑↓")
    private let browseLabel = NSTextField.toolLabel("浏览", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let returnKey = AppKitKeycapView("↩")
    private let returnText = NSTextField.toolLabel("跳转", font: ToolFonts.caption(), color: ToolPalette.textTertiary)
    private let escKey = AppKitKeycapView("ESC")
    private let escLabel = NSTextField.toolLabel("关闭", font: ToolFonts.caption(), color: ToolPalette.textTertiary)

    var returnLabel = "跳转" {
        didSet {
            returnText.stringValue = returnLabel
            setAccessibilityLabel("↑↓ 浏览，↩ \(returnLabel)，esc 关闭")
            needsLayout = true
        }
    }

    private let topBorder = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.addSublayer(topBorder)
        for view in [browseKey as NSView, browseLabel, returnKey, returnText, escKey, escLabel] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityLabel("↑↓ 浏览，↩ \(returnLabel)，esc 关闭")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        super.updateLayer()
        var borderCG: CGColor = ToolPalette.border.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            borderCG = ToolPalette.border.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topBorder.backgroundColor = borderCG
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topBorder.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 0.5)
        CATransaction.commit()
        var x: CGFloat = 14
        let mid = bounds.midY
        for (key, lbl) in [(browseKey, browseLabel), (returnKey, returnText)] {
            let ks = key.intrinsicContentSize
            key.frame = NSRect(x: x, y: mid - ks.height / 2, width: ks.width, height: ks.height)
            x = key.frame.maxX + 6
            let ls = lbl.toolFittingSize
            lbl.frame = NSRect(x: x, y: mid - ls.height / 2, width: ls.width, height: ls.height)
            x = lbl.frame.maxX + 14
        }
        let escLabelSize = escLabel.toolFittingSize
        let escKeySize = escKey.intrinsicContentSize
        escLabel.frame = NSRect(x: bounds.maxX - 14 - escLabelSize.width, y: mid - escLabelSize.height / 2,
                                width: escLabelSize.width, height: escLabelSize.height)
        escKey.frame = NSRect(x: escLabel.frame.minX - 6 - escKeySize.width, y: mid - escKeySize.height / 2,
                              width: escKeySize.width, height: escKeySize.height)
    }
}
