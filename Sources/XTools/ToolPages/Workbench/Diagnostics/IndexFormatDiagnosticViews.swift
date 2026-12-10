import AppKit
import XToolsCore

/// Summary and bounded safe details deliberately exclude source excerpts.
/// The same projection backs the visible detail view and its copy action.
struct IndexDiagnosticPresentation {
    // Docker supplies at most 256 facts plus one explicit omission notice.
    static let maximumDetails = 257
    static let maximumDetailCharacters = 512
    let summary: String
    let suggestion: String?
    let details: [String]
    let omittedCount: Int
    let location: String?

    init(diagnostic: FormatDiagnostic?, message: String) {
        summary = Self.bounded(message)
        suggestion = diagnostic?.suggestion.flatMap { $0.isEmpty ? nil : Self.bounded($0) }
        let sourceDetails = diagnostic?.details ?? []
        details = sourceDetails.prefix(Self.maximumDetails).map(Self.bounded)
        omittedCount = max(0, sourceDetails.count - details.count)
        location = diagnostic?.line.map { line in
            if let column = diagnostic?.column { return "第 \(line) 行，第 \(column) 列" }
            return "第 \(line) 行"
        }
    }

    var copyPayload: String {
        var lines = [summary]
        if let location { lines.append(location) }
        if let suggestion { lines.append(suggestion) }
        lines.append(contentsOf: details)
        if omittedCount > 0 { lines.append("另有 \(omittedCount) 项未展示。") }
        return lines.joined(separator: "\n")
    }

    private static func bounded(_ text: String) -> String {
        let prefix = text.prefix(maximumDetailCharacters)
        return prefix.endIndex == text.endIndex ? text : String(prefix) + "…"
    }
}

/// 固定高度的诊断摘要。详情与复制共享有界、去掉原文片段的投影。
final class IndexDiagnosticBanner: ToolSurface {
    private weak var owner: ToolPageController?
    private var presentation: IndexDiagnosticPresentation?
    private let icon = NSImageView()
    private let line = NSTextField.toolLabel("", font: ToolFonts.monoLabel)
    private let summary = NSTextField.toolLabel("", font: ToolFonts.label)
    private var onLocate: (() -> Void)?
    private var onDismiss: (() -> Void)?
    private lazy var locate = ToolActionButton("定位", style: .quiet) { [weak self] in self?.onLocate?() }
    private lazy var details = ToolActionButton("详情", style: .quiet) { [weak self] in self?.showDetails() }
    private lazy var dismiss = ToolActionButton("关闭导入提示", symbol: "xmark", style: .icon) { [weak self] in self?.onDismiss?() }
    private var popover: NSPopover?
    private var tone: ToolFeedbackTone = .error
    var increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
        didSet { updateBorder() }
    }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        isHidden = true
        radius = ToolMetrics.CornerRadius.field
        updateBorder()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        icon.setAccessibilityElement(false)
        // 静态文本可能只发布可见值，由诊断组统一朗读级别和摘要。
        summary.setAccessibilityElement(false)
        details.setActionLabel("查看诊断详情")
        for view in [icon, line, summary, locate, details, dismiss] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private func updateBorder() {
        strokeWidth = increasedContrast ? 1.5 : 0.5
        stroke = tone.nativeTint.withAlphaComponent(increasedContrast ? 0.9 : 0.3)
    }

    func display(diagnostic: FormatDiagnostic?, message: String?, tone: ToolFeedbackTone = .error,
                 onLocate: (() -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        guard let message else {
            isHidden = true
            setAccessibilityLabel(nil)
            presentation = nil
            self.onLocate = nil
            self.onDismiss = nil
            closeDetails()
            return
        }
        let content = IndexDiagnosticPresentation(diagnostic: diagnostic, message: message)
        if presentation?.copyPayload != content.copyPayload { closeDetails() }
        presentation = content
        self.onLocate = onLocate
        self.onDismiss = onDismiss
        let entering = isHidden
        isHidden = false
        fill = tone.nativeSoftFill
        self.tone = tone
        updateBorder()
        icon.image = NSImage(systemSymbolName: tone.systemImage, accessibilityDescription: nil)
        icon.contentTintColor = tone.nativeTint
        line.stringValue = diagnostic?.line.map { "行 \($0)" } ?? ""
        line.textColor = tone.nativeTint
        line.isHidden = line.stringValue.isEmpty
        summary.stringValue = content.summary
        let label = "\(tone.accessibilityPrefix)：\(content.summary)"
        summary.setAccessibilityLabel(label)
        setAccessibilityLabel(label)
        locate.isHidden = onLocate == nil
        locate.setActionLabel("定位问题，\(content.location ?? "当前输入")")
        dismiss.isHidden = onDismiss == nil
        needsLayout = true
        if entering { owner?.settleContent(self) }
    }

    func closeDetails() {
        popover?.close()
        popover = nil
    }

    private func showDetails() {
        guard let presentation, let owner, owner.entryGeneration > 0 else { return }
        if popover?.isShown == true { closeDetails(); return }
        let rows = 2 + presentation.details.count + (presentation.location == nil ? 0 : 1)
            + (presentation.suggestion == nil ? 0 : 1) + (presentation.omittedCount == 0 ? 0 : 1)
        let height = min(360, max(132, 44 + CGFloat(rows) * 20))
        let controller = NSViewController()
        let content = ToolSurface(frame: NSRect(x: 0, y: 0, width: 380, height: height))
        content.fill = ToolPalette.popoverBackground
        let text = IndexReadOnlyTextSurface(text: presentation.copyPayload, placeholder: "", fillsHeight: true)
        text.textView.font = ToolFonts.body
        text.textView.textColor = ToolPalette.textPrimary
        text.fill = .clear
        text.stroke = .clear
        text.frame = NSRect(x: 2, y: 2, width: 376, height: height - 46)
        weak var copyButton: ToolActionButton?
        let copy = ToolActionButton("复制诊断", style: .secondary) { [weak owner] in
            guard let copyButton else { return }
            owner?.copyText(presentation.copyPayload, from: copyButton)
        }
        copyButton = copy
        copy.frame = NSRect(origin: NSPoint(x: 14, y: height - 38), size: copy.intrinsicContentSize)
        content.addSubview(text)
        content.addSubview(copy)
        controller.view = content
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.animates = !owner.reduceMotion && !ToolMotion.systemReduceMotionEnabled
        self.popover = popover
        popover.show(relativeTo: details.bounds, of: details, preferredEdge: .maxY)
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 12, y: bounds.midY - 8, width: 16, height: 16)
        var right = bounds.width - 12
        for button in [dismiss, details, locate] where !button.isHidden {
            let size = button.intrinsicContentSize
            right -= size.width
            button.frame = NSRect(origin: NSPoint(x: right, y: bounds.midY - size.height / 2), size: size)
            right -= 8
        }
        var left = icon.frame.maxX + 8
        if !line.isHidden {
            let size = line.intrinsicContentSize
            line.frame = NSRect(origin: NSPoint(x: left, y: bounds.midY - size.height / 2), size: size)
            left = line.frame.maxX + 8
        }
        let height = summary.intrinsicContentSize.height
        summary.frame = NSRect(x: left, y: bounds.midY - height / 2, width: max(0, right - left), height: height)
    }
}
