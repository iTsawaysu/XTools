import AppKit

final class IndexImageComparisonPane: ToolSurface {
    private let preview = IndexImagePreviewStage()
    private let title = NSTextField.toolLabel("", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private let badge = NSTextField.toolLabel("", font: ToolFonts.caption())
    private let processing = ToolResultStatus()
    private let footer = ImageInspectorFactRow()
    private let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.editorBackground
        radius = ToolMetrics.CornerRadius.field
        preview.maximumWidth = 640
        processing.fill = ToolPalette.panelBackground
        footer.fill = .clear
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("正在更新水印预览")
        [title, badge, preview, processing, footer, spinner].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(title: String, image: NSImage?, label: String, value: String, placeholder: String,
                 busy: Bool = false, badge: String? = nil, footer: String, detail: String, tone: NSColor = ToolPalette.textPrimary,
                 summaryTone: NSColor = ToolPalette.textSecondary, updating: Bool = false,
                 motion: IndexImagePreviewReplacementMotion = .animated) {
        preview.display(image, label: label, value: value, placeholder: busy ? "" : placeholder, motion: motion)
        self.title.stringValue = title
        self.badge.stringValue = badge ?? ""
        self.badge.textColor = tone
        processing.display(busy ? "处理中…" : "", busy: busy)
        processing.isHidden = !busy
        self.footer.display(footer, detail, tone: tone)
        self.footer.label.textColor = summaryTone
        spinner.isHidden = !updating
        if updating { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let headerHeight: CGFloat = 28
        let footerHeight: CGFloat = 36
        let titleSize = title.toolFittingSize
        title.frame = CGRect(x: 12, y: (headerHeight - titleSize.height) / 2, width: titleSize.width, height: titleSize.height)
        let badgeSize = badge.toolFittingSize
        badge.frame = CGRect(x: width - 12 - badgeSize.width, y: (headerHeight - badgeSize.height) / 2,
                             width: badgeSize.width, height: badgeSize.height)
        let stageHeight = max(0, bounds.height - headerHeight - footerHeight)
        preview.maximumHeight = max(120, stageHeight - 12)
        preview.frame = CGRect(x: 8, y: headerHeight + 4, width: max(0, width - 16), height: max(0, stageHeight - 8))
        processing.frame = CGRect(x: bounds.midX - 56, y: headerHeight + stageHeight / 2 - 14, width: 112, height: 28)
        let inset: CGFloat = spinner.isHidden ? 12 : 34
        footer.frame = CGRect(x: inset, y: headerHeight + stageHeight, width: max(0, width - inset - 12), height: footerHeight)
        spinner.frame = CGRect(x: 12, y: headerHeight + stageHeight + 10, width: 16, height: 16)
    }
}
