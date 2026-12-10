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

import SwiftUI

/// One stable summary row; longer guidance lives in a popover so it cannot
/// resize the editors or move their primary actions.
struct HostedDiagnosticBanner: View {
    let diagnostic: FormatDiagnostic?
    let message: String
    var tone: ToolFeedbackTone = .error
    var onLocate: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsDetails = false

    private var presentation: IndexDiagnosticPresentation {
        IndexDiagnosticPresentation(diagnostic: diagnostic, message: message)
    }

    private var detailPopoverHeight: CGFloat {
        var rows = 1 // summary
        if presentation.location != nil { rows += 1 }
        if presentation.suggestion != nil { rows += 1 }
        rows += presentation.details.count
        if presentation.omittedCount > 0 { rows += 1 }
        rows += 1 // copy button
        return min(360, max(132, 44 + CGFloat(rows) * 20))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: tone.systemImage)
                .font(.system(size: ToolMetrics.IconSize.medium, weight: .semibold))
                .foregroundStyle(tone.tint)
                .accessibilityHidden(true)
            if let line = diagnostic?.line {
                Text("行 \(line)")
                    .font(ToolTypography.monoLabel)
                    .foregroundStyle(tone.tint)
                    .fixedSize()
            }
            Text(presentation.summary)
                .font(ToolTypography.label)
                .foregroundStyle(ToolTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityLabel("\(tone.accessibilityPrefix)：\(presentation.summary)")
            Spacer(minLength: 0)
            if let onLocate {
                Button("定位", action: onLocate)
                    .buttonStyle(ToolSmallButtonStyle())
                    .accessibilityLabel("定位问题，\(presentation.location ?? "当前输入")")
            }
            Button("详情") { showsDetails.toggle() }
                .buttonStyle(ToolSmallButtonStyle())
                .accessibilityLabel("查看诊断详情")
                .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(presentation.summary).font(ToolTypography.label)
                            if let location = presentation.location {
                                Text(location).font(ToolTypography.monoLabel).foregroundStyle(tone.tint)
                            }
                            if let suggestion = presentation.suggestion {
                                Text(suggestion).font(ToolTypography.caption)
                            }
                            ForEach(Array(presentation.details.enumerated()), id: \.offset) { _, detail in
                                Text(detail).font(ToolTypography.caption)
                            }
                            if presentation.omittedCount > 0 {
                                Text("另有 \(presentation.omittedCount) 项未展示。")
                                    .font(ToolTypography.caption).foregroundStyle(ToolTheme.textSecondary)
                            }
                            ToolCopyButton(text: presentation.copyPayload, title: "复制诊断", showsIcon: false, framed: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .arrowCursorOnHover()
                        .padding(14)
                    }
                    .frame(width: 380, height: detailPopoverHeight)
                    .background(ToolTheme.popoverBackground)
                    .preferredColorScheme(colorScheme)
                }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .leading)
        // 内嵌卡片：左右与面板内容对齐、整体圆角描边。整行铺底会贴到面板
        // 两侧边缘，读起来像一条横贯面板的色带而不是一条提示。
        .background(tone.softFill, in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                .strokeBorder(tone.tint.opacity(0.30), lineWidth: 0.5)
        }
        // 状态槽总高固定 36pt：卡片占满该行，靠左右留白离开面板边缘。
        .padding(.horizontal, ToolMetrics.Spacing.panelInset)
        .frame(height: 36)
        .onChange(of: message) { _, _ in showsDetails = false }
    }
}

/// The one sanctioned container for a workbench diagnostic status row.
/// Call sites declare whether a row is currently needed and what it shows;
/// this component owns the structural decisions that regressed three times
/// when each workbench reimplemented them: conditional presence (an inactive
/// slot reserves no blank space), the bounded 36pt row, and the shared
/// diagnostic motion. Presence rides one always-mounted clipped height track
/// (the `IndexResultPresence` pattern): an `.animation(value:)` that lives
/// inside the appearing branch cannot animate its own insertion, so the
/// track itself observes the flip and reveals/collapses the row through the
/// shared diagnostic transition even when nothing upstream animates.
/// Pair it with `HostedDiagnosticBanner`.
struct IndexDiagnosticStatusSlot<Content: View>: View {
    private let isActive: Bool
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isActive: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isActive = isActive
        self.content = content
    }

    var body: some View {
        ZStack(alignment: .top) {
            if isActive {
                content()
                    .toolTransition(ToolMotion.Transition.diagnostic, reduceMotion: reduceMotion)
            }
        }
        // One bounded status row: the banner self-bounds to 36pt and the card
        // inset lives inside that row, so the reserved height stays exactly 36.
        .frame(height: isActive ? 36 : 0, alignment: .top)
        .frame(maxWidth: .infinity)
        .clipped()
        .toolAnimation(ToolMotion.Preset.diagnostic, value: isActive)
    }
}
