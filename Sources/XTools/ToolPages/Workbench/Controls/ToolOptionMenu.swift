import AppKit

/// 下拉菜单的键盘选择、勾选状态和焦点由 NSPopUpButton 管理。
final class ToolOptionMenu: ToolSurface {
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let title: String
    private let items: [(String, String)]
    private let onSelect: (String) -> Void
    private let width: CGFloat

    init(title: String, items: [(String, String)], onSelect: @escaping (String) -> Void) {
        self.title = title
        self.items = items
        self.onSelect = onSelect
        let font = ToolFonts.groupHeader
        let widest = items.map { ($0.1 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        width = max(116, ceil(widest) + 40)
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        strokeWidth = 1
        radius = ToolMetrics.CornerRadius.field
        popup.font = font
        popup.isBordered = false
        popup.alignment = .left
        (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        popup.addItems(withTitles: items.map { $0.1 })
        popup.target = self
        popup.action = #selector(changed)
        popup.setAccessibilityLabel(title)
        addSubview(popup)
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: ToolMetrics.ControlHeight.field38)
    }

    override func layout() {
        super.layout()
        popup.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let config = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.micro, weight: .semibold)
            .applying(.init(paletteColors: [ToolPalette.textSecondary]))
        NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(config)?
            .draw(in: NSRect(x: bounds.width - 20, y: bounds.midY - 4, width: 11, height: 8),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func display(_ id: String, warning: Bool = false) {
        let index = items.firstIndex { $0.0 == id }
        if let index, index != popup.indexOfSelectedItem { popup.selectItem(at: index) }
        let name = index.map { items[$0].1 } ?? title
        popup.setAccessibilityLabel("\(title)：\(name)")
        popup.contentTintColor = warning ? ToolPalette.warning : ToolPalette.accentHover
        stroke = warning ? ToolPalette.warning.withAlphaComponent(0.7) : ToolPalette.border
    }

    func setLive(_ live: Bool) {
        if !live { popup.menu?.cancelTracking() }
        popup.isEnabled = live
    }

    @objc private func changed() {
        let index = popup.indexOfSelectedItem
        guard popup.isEnabled, window != nil, !isHiddenOrHasHiddenAncestor, items.indices.contains(index) else { return }
        onSelect(items[index].0)
    }
}
