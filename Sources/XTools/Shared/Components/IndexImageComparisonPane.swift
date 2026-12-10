import AppKit

final class IndexImageComparisonPane: ToolSurface {
    private let preview = IndexImagePreviewStage()
    private let chip = ToolSurface()
    private let title = NSTextField.toolLabel("", font: ToolFonts.label)
    private let badge = NSTextField.toolLabel("", font: ToolFonts.caption())
    private let processing = ToolResultStatus()
    private let footer = ImageInspectorFactRow()
    private let spinner = NSProgressIndicator()
    private let divider = ToolSurface()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.editorBackground
        chip.fill = ToolPalette.panelBackground
        chip.radius = ToolMetrics.CornerRadius.nestedControl
        chip.stroke = ToolPalette.border
        chip.addSubview(title)
        chip.addSubview(badge)
        preview.maximumWidth = 640
        processing.fill = ToolPalette.panelBackground
        footer.fill = ToolPalette.panelBackground
        divider.fill = ToolPalette.border
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("正在更新水印预览")
        [preview, chip, processing, footer, spinner, divider].forEach { addSubview($0) }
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
        let stageHeight = max(0, bounds.height - 40)
        preview.maximumHeight = max(120, stageHeight - 16)
        preview.frame = CGRect(x: 8, y: 8, width: max(0, width - 16), height: max(0, stageHeight - 16))
        let titleWidth = title.intrinsicContentSize.width
        title.frame = CGRect(x: 8, y: 4, width: titleWidth, height: 16)
        badge.frame = CGRect(x: titleWidth + 14, y: 4, width: badge.intrinsicContentSize.width, height: 16)
        chip.frame = CGRect(x: 8, y: 8, width: badge.frame.maxX + 8, height: 24)
        processing.frame = CGRect(x: bounds.midX - 56, y: stageHeight / 2 - 14, width: 112, height: 28)
        let inset: CGFloat = spinner.isHidden ? 12 : 34
        footer.frame = CGRect(x: inset, y: stageHeight, width: max(0, width - inset - 12), height: 40)
        spinner.frame = CGRect(x: 12, y: stageHeight + 12, width: 16, height: 16)
        divider.frame = CGRect(x: 0, y: stageHeight, width: width, height: 0.5)
    }
}
