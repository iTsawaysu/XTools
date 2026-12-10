import AppKit

/// 复用工作台的诊断摘要和复制内容。诊断有固定的内联位置，只通过读屏补充播报。
final class ToolInputDiagnostic: ToolSurface {
    static let height: CGFloat = 36
    private let icon = NSImageView()
    private let summary = NSTextField.toolLabel("", font: ToolFonts.label)
    private lazy var detail = ToolActionButton("详情", style: .secondary) { [weak self] in self?.showDetails() }
    private var popover: NSPopover?
    private lazy var copyButton = ToolActionButton("复制诊断", style: .secondary) { [weak self] in self?.copyDiagnostic() }
    private var payload = ""

    var owner: ToolPageController? {
        sequence(first: self as NSResponder, next: \.nextResponder).first { $0 is ToolPageController } as? ToolPageController
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.errorSoft
        stroke = ToolPalette.error.withAlphaComponent(0.30)
        radius = ToolMetrics.CornerRadius.field
        icon.image = NSImage(systemSymbolName: ToolFeedbackTone.error.systemImage, accessibilityDescription: nil)
        icon.contentTintColor = ToolPalette.error
        icon.setAccessibilityElement(false)
        detail.setActionLabel("查看诊断详情")
        detail.onPark = { [weak self] in self?.closeDetails() }
        addSubview(icon)
        addSubview(summary)
        addSubview(detail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ message: String) {
        let presentation = IndexDiagnosticPresentation(diagnostic: nil, message: message)
        payload = presentation.copyPayload
        summary.stringValue = presentation.summary
        summary.setAccessibilityLabel("错误：\(presentation.summary)")
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 12, y: 10, width: 16, height: 16)
        let size = detail.intrinsicContentSize
        detail.frame = NSRect(x: bounds.width - 12 - size.width, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        let height = summary.intrinsicContentSize.height
        summary.frame = NSRect(x: 36, y: bounds.midY - height / 2, width: max(0, detail.frame.minX - 44), height: height)
    }

    func closeDetails() {
        popover?.close()
        popover = nil
    }

    private func showDetails() {
        guard let owner, owner.entryGeneration > 0 else { return }
        if popover?.isShown == true { closeDetails(); return }
        let text = NSTextField(wrappingLabelWithString: payload)
        text.font = ToolFonts.label
        text.textColor = ToolPalette.textPrimary
        text.isSelectable = true
        text.preferredMaxLayoutWidth = 352
        text.frame.size.width = 352
        let height = max(132, min(360, ceil(text.intrinsicContentSize.height) + 66))
        let view = ToolSurface(frame: NSRect(x: 0, y: 0, width: 380, height: height))
        view.fill = ToolPalette.popoverBackground
        let scroll = NSScrollView(frame: NSRect(x: 14, y: 14, width: 352, height: height - 66))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        text.frame.size.height = ceil(text.intrinsicContentSize.height)
        scroll.documentView = text
        view.addSubview(scroll)
        copyButton.frame = NSRect(origin: NSPoint(x: 14, y: height - 42), size: copyButton.intrinsicContentSize)
        view.addSubview(copyButton)
        let content = NSViewController()
        content.view = view
        let popover = NSPopover()
        popover.contentViewController = content
        popover.behavior = .transient
        popover.animates = !owner.reduceMotion
        self.popover = popover
        popover.show(relativeTo: detail.bounds, of: detail, preferredEdge: .maxY)
    }

    private func copyDiagnostic() {
        guard popover?.isShown == true else { return }
        owner?.copyText(payload, from: copyButton)
    }
}

/// 在面板内统一显示输入错误，保留各编辑器自身的焦点环。
class ToolDiagnosticPanelContent: ToolSurface {
    private var diagnostic: ToolInputDiagnostic?
    private var error: String?
    var diagnosticHeight: CGFloat { diagnostic == nil ? 0 : ToolInputDiagnostic.height }

    func showError(_ message: String?) {
        guard error != message else { return }
        error = message
        diagnostic?.closeDetails()
        if let message, !message.isEmpty {
            let banner = diagnostic ?? ToolInputDiagnostic()
            if banner.superview == nil { addSubview(banner) }
            banner.display(message)
            if diagnostic == nil, let owner = banner.owner, owner.entryGeneration > 0 {
                owner.toastCenter?.announce(message)
            }
            diagnostic = banner
        } else {
            diagnostic?.removeFromSuperview()
            diagnostic = nil
        }
        if let panel = superview as? ToolPanelView {
            panel.stroke = diagnostic == nil ? .clear : ToolPalette.error.withAlphaComponent(0.55)
            panel.strokeWidth = diagnostic == nil ? 0.5 : 1
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        diagnostic?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: diagnosticHeight)
    }
}
