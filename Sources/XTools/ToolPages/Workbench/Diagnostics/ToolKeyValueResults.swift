import AppKit
import XToolsCore

/// 长文本工作区的输入和结果共用页面级滚动。宽度变化时重新测量换行后的高度。
extension ToolPageView {
    func addNaturalInput(_ editor: ToolTextEditor, minimum: CGFloat, accessory: NSView) {
        editor.onNaturalHeightChange = { [weak self] in self?.needsLayout = true }
        addSection(ToolPanelView("输入", content: editor, accessory: accessory)) { width in
            let contentWidth = width - 2 * IndexPanelMetrics.contentPadding
            return ToolPanelView.height(forContent: editor.naturalHeight(width: contentWidth, minimum: minimum))
        }
    }

    func addResults(_ title: String, _ results: ToolKeyValueResults, accessory: NSView? = nil) {
        results.onHeightChange = { [weak self] in self?.needsLayout = true }
        addSection(ToolPanelView(title, content: results, accessory: accessory)) { width in
            let contentWidth = width - 2 * IndexPanelMetrics.contentPadding
            return ToolPanelView.height(forContent: results.height(for: contentWidth))
        }
    }
}

final class ToolKeyValueResults: ToolSurface {
    enum Layout { case table, list, detailedTable }
    private let mode: Layout
    private let copyable: Bool
    private weak var controller: ToolPageController?
    private var rows: [ToolKeyValueRow] = []
    private let title = NSTextField.toolLabel("", font: ToolFonts.bodyMedium())
    private let message = NSTextField.toolLabel("", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let icon = NSImageView()
    fileprivate var onHeightChange: (() -> Void)?

    init(layout: Layout, controller: ToolPageController, copyable: Bool = true) {
        self.copyable = copyable
        mode = layout
        self.controller = controller
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        stroke = .clear
        strokeWidth = 0
        if layout == .table {
            title.font = ToolFonts.bodyPlain
            title.textColor = ToolPalette.textTertiary
        }
        icon.contentTintColor = ToolPalette.textTertiary
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.large, weight: .regular)
        icon.setAccessibilityElement(false)
        title.alignment = .center
        message.alignment = .center
        addSubview(icon)
        addSubview(title)
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ values: [(label: String, value: String)], empty: String = "",
                 explanation: String? = nil, symbol: String? = nil) {
        guard let controller else { return }
        if rows.isEmpty != values.isEmpty, controller.entryGeneration > 0, window != nil,
           !controller.reduceMotion, !ToolMotion.systemReduceMotionEnabled {
            let fade = CATransition()
            fade.duration = values.isEmpty ? ToolMotion.ResultPresence.exitDuration : ToolMotion.ResultPresence.appearanceDuration
            layer?.add(fade, forKey: "results")
        }
        while rows.count > values.count { rows.removeLast().removeFromSuperview() }
        for (index, pair) in values.enumerated() {
            if index == rows.count {
                let row = ToolKeyValueRow(controller: controller, copyable: copyable)
                rows.append(row)
                addSubview(row)
            }
            rows[index].display(pair.label, value: pair.value)
        }
        icon.isHidden = !values.isEmpty || symbol == nil
        icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        title.isHidden = !values.isEmpty
        title.stringValue = empty
        message.isHidden = !values.isEmpty || explanation == nil
        message.stringValue = explanation ?? ""
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    func height(for width: CGFloat) -> CGFloat {
        if rows.isEmpty { return mode == .table ? 70 : 102 }
        let padding: CGFloat = mode == .list ? ToolMetrics.Spacing.xs : 0
        let gap: CGFloat = mode == .list ? 12 : 4
        var y = padding
        for row in rows {
            let rowWidth = max(0, width - 2 * padding)
            let height = row.height(for: rowWidth)
            row.frame = NSRect(x: padding, y: y, width: rowWidth, height: height)
            y += height + gap
        }
        return y - gap + padding
    }

    override func layout() {
        super.layout()
        guard rows.isEmpty else { return }
        icon.frame = NSRect(x: bounds.midX - 16, y: 12, width: 32, height: 32)
        title.frame = NSRect(x: 0, y: mode == .table ? bounds.midY - 8 : 52, width: bounds.width, height: 16)
        message.frame = NSRect(x: 0, y: 72, width: bounds.width, height: 18)
    }
}

private final class ToolKeyValueRow: ToolSurface {
    private let key = NSTextField.toolLabel("", font: ToolFonts.monoLabel, color: ToolPalette.textSecondary)
    private let result = ToolResultLabel(wrappingLabelWithString: "")
    private weak var controller: ToolPageController?
    private var hover: NSTrackingArea?
    private lazy var copyButton: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        self.controller?.copyText(self.result.stringValue, from: self.copyButton)
    }
    private static let textX: CGFloat = 13 + 130 + 12
    private let copyable: Bool
    private var trailing: CGFloat { copyable ? 13 + 24 + 12 : 13 }

    init(controller: ToolPageController, copyable: Bool) {
        self.copyable = copyable
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        radius = ToolMetrics.CornerRadius.control
        result.font = ToolFonts.monoLabel
        result.textColor = ToolPalette.textPrimary
        result.maximumNumberOfLines = 0
        result.lineBreakMode = .byCharWrapping
        addSubview(key)
        addSubview(result)
        if copyable {
            copyButton.contentTintColor = ToolPalette.textSecondary
            addSubview(copyButton)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hover = area
    }

    override func mouseEntered(with event: NSEvent) {
        ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: false)
        fill = ToolPalette.hoverFill
    }

    override func mouseExited(with event: NSEvent) {
        ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: false)
        fill = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ name: String, value: String) {
        key.stringValue = name
        result.setAccessibilityLabel(name)
        if !ExactUTF8Identity.isExactlyEqual(result.stringValue, value) {
            result.stringValue = value
            needsLayout = true
        }
        guard copyable else { return }
        copyButton.setAccessibilityIdentifier("result.copy." + name)
        copyButton.isEnabled = !value.isEmpty
    }

    func height(for width: CGFloat) -> CGFloat {
        guard width > Self.textX + trailing else { return 42 }
        result.preferredMaxLayoutWidth = width - Self.textX - trailing
        return max(24, ceil(result.intrinsicContentSize.height)) + 18
    }

    override func layout() {
        super.layout()
        key.frame = NSRect(x: 11, y: 9, width: 134, height: key.intrinsicContentSize.height)
        result.frame = NSRect(x: Self.textX - 2, y: 9,
                              width: max(0, bounds.width - Self.textX - trailing + 4),
                              height: max(0, bounds.height - 18))
        if copyable { copyButton.frame = NSRect(x: bounds.width - 37, y: 9, width: 24, height: 24) }
    }
}

/// 保持页面上方的操作区固定，长结果只在面板内滚动。
final class ToolKeyValueScroll: NSScrollView {
    let values: ToolKeyValueResults
    private let document = ToolSurface()

    init(layout: ToolKeyValueResults.Layout, controller: ToolPageController) {
        values = ToolKeyValueResults(layout: layout, controller: controller)
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = document
        document.addSubview(values)
        values.onHeightChange = { [weak self] in self?.needsLayout = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = contentSize.width
        let height = values.height(for: width)
        document.setFrameSize(NSSize(width: width, height: height + ToolMetrics.Spacing.lg))
        values.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }
}
