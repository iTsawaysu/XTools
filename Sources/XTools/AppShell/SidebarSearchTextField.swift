import AppKit

final class SidebarSearchTextField: ToolSurface {
    static let configuration = AppKitSearchFieldConfiguration(
        placeholder: "筛选工具…", font: ToolFonts.body,
        contentInsets: IndexTextFieldContentInsets(
            leading: SidebarMetrics.searchLeadingContentInset, trailing: SidebarMetrics.searchTrailingContentInset
        )
    )

    let field = IndexPaddedTextField()
    var clearSearch: (() -> Void)?
    private let icon = NSImageView()
    private let clear = TitlebarButton(symbol: "xmark.circle.fill", size: ToolMetrics.IconSize.medium)
    private var isShowingClear = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.panelBackground
        radius = ToolMetrics.CornerRadius.field
        setFocused(false)
        field.setAccessibilityIdentifier("sidebar.search")
        field.setAccessibilityLabel("筛选工具…")
        addSubview(field)
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.small, weight: .medium)
        icon.contentTintColor = ToolPalette.textSecondary
        icon.setAccessibilityElement(false)
        addSubview(icon)
        clear.target = self
        clear.action = #selector(clearText)
        clear.setAccessibilityIdentifier("sidebar.search.clear")
        clear.setAccessibilityLabel("清除搜索")
        clear.setAccessibilityHidden(true)
        clear.isEnabled = false
        clear.alphaValue = 0
        addSubview(clear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        field.frame = bounds
        icon.frame = NSRect(x: SidebarMetrics.searchLeadingPadding, y: 0,
                            width: SidebarMetrics.searchIconWidth, height: bounds.height)
        let side = SidebarMetrics.searchClearButtonSize
        clear.frame = NSRect(x: bounds.width - SidebarMetrics.searchTrailingPadding - side,
                             y: bounds.midY - side / 2, width: side, height: side)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === icon || (hit === clear && !isShowingClear) { return field }
        return hit
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(icon.frame, cursor: .arrow)
        if isShowingClear { addCursorRect(clear.frame, cursor: .arrow) }
    }

    func setFocused(_ focused: Bool) {
        stroke = focused ? ToolPalette.focusRing : .clear
        strokeWidth = focused ? ToolMetrics.BorderWidth.focus : 0
    }

    func setEnabled(_ enabled: Bool) {
        field.isEnabled = enabled
        clear.isEnabled = enabled && isShowingClear
    }

    func updateClearButton(hasText: Bool, reduceMotion: Bool) {
        guard isShowingClear != hasText else { return }
        isShowingClear = hasText
        clear.isEnabled = field.isEnabled && hasText
        clear.setAccessibilityHidden(!hasText)
        clear.toolTip = hasText ? "清除搜索" : nil
        window?.invalidateCursorRects(for: self)
        if !reduceMotion && window != nil {
            ToolMotion.AppKitPreset.controlFeedback.animate { clear.animator().alphaValue = hasText ? 1 : 0 }
        } else { clear.alphaValue = hasText ? 1 : 0 }
    }

    @objc private func clearText() { if field.isEnabled && isShowingClear { clearSearch?() } }
}
