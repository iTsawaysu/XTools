import AppKit

final class ToolOptionMenu: ToolSurface {
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let chevron = LucideIconView(symbol: "chevron.down", size: 10, color: ToolPalette.textSecondary)
    private let title: String
    private let items: [(String, String)]
    private let onSelect: (String) -> Void
    private let width: CGFloat
    private let controlHeight: CGFloat
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !popup.isEnabled)
            fill = hovering && popup.isEnabled ? ToolPalette.activeFill : ToolPalette.utilityBackground
        }
    }

    init(title: String, items: [(String, String)], compact: Bool = false, onSelect: @escaping (String) -> Void) {
        self.title = title
        self.items = items
        self.onSelect = onSelect
        controlHeight = compact ? ToolMetrics.ControlHeight.compact28 : ToolMetrics.ControlHeight.field38
        let font = compact ? ToolFonts.buttonSmall : ToolFonts.label
        let widest = items.map { ($0.1 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        width = max(compact ? 84 : 116, ceil(widest) + 38)
        super.init(frame: .zero)
        wantsLayer = true
        fill = ToolPalette.utilityBackground
        stroke = ToolPalette.border
        strokeWidth = ToolMetrics.BorderWidth.hairline
        radius = compact ? ToolMetrics.CornerRadius.control : ToolMetrics.CornerRadius.field
        popup.font = font
        popup.isBordered = false
        popup.focusRingType = .exterior
        popup.alignment = .left
        popup.contentTintColor = ToolPalette.textPrimary
        (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        popup.addItems(withTitles: items.map { $0.1 })
        popup.target = self
        popup.action = #selector(changed)
        popup.setAccessibilityLabel(title)
        chevron.setAccessibilityElement(false)
        addSubview(popup)
        addSubview(chevron)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: controlHeight)
    }

    override func layout() {
        super.layout()
        popup.frame = bounds
        chevron.frame = NSRect(x: bounds.width - 18, y: bounds.midY - 5, width: 10, height: 10)
    }

    override func mouseEntered(with event: NSEvent) { hovering = popup.isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    func display(_ id: String, warning: Bool = false) {
        let index = items.firstIndex { $0.0 == id }
        if let index, index != popup.indexOfSelectedItem { popup.selectItem(at: index) }
        let name = index.map { items[$0].1 } ?? title
        popup.setAccessibilityLabel("\(title)：\(name)")
        popup.contentTintColor = warning ? ToolPalette.warning : ToolPalette.textPrimary
    }

    func setLive(_ live: Bool) {
        if !live {
            popup.menu?.cancelTracking()
            hovering = false
        }
        popup.isEnabled = live
    }

    @objc private func changed() {
        let index = popup.indexOfSelectedItem
        guard popup.isEnabled, window != nil, !isHiddenOrHasHiddenAncestor, items.indices.contains(index) else { return }
        onSelect(items[index].0)
    }
}
