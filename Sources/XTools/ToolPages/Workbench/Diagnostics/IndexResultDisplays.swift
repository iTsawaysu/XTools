import AppKit
import XToolsCore
import SwiftUI

enum IndexValueMotionPolicy: Equatable {
    case textSwap
    case immediate
}

func indexGeneratedResultValueMotion(index: Int, limit: Int) -> IndexValueMotionPolicy {
    index >= 0 && index < limit ? .textSwap : .immediate
}

private extension View {
    @ViewBuilder
    func indexValueMotion<ID: Hashable>(
        _ policy: IndexValueMotionPolicy,
        id: ID
    ) -> some View {
        switch policy {
        case .textSwap:
            toolMotionTextSwap(id: id)
        case .immediate:
            self
        }
    }
}

// MARK: - IndexKV

struct IndexKVRow: View {
    let key: String
    let value: String
    var keyWidth: CGFloat = 130
    var color: Color? = nil
    var copyable: Bool = false
    var valueLineBreakMode: NSLineBreakMode? = nil
    var valueMotion: IndexValueMotionPolicy = .immediate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(key)
                .font(ToolTypography.monoLabel)
                .foregroundStyle(color ?? ToolTheme.textSecondary)
                .frame(width: keyWidth, alignment: .leading)
            valueText
                .font(ToolTypography.monoLabel)
                .foregroundStyle(ToolTheme.textSecondary)
                .textSelection(.enabled)
                .arrowCursorOnHover()
                .frame(maxWidth: .infinity, alignment: .leading)
                .indexValueMotion(valueMotion, id: value)
            if copyable {
                ToolCopyButton(text: value, title: "")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(ToolTheme.panelBackground)
    }

    @ViewBuilder
    private var valueText: some View {
        if let valueLineBreakMode {
            Text(indexWrappingAttributedText(value, lineBreakMode: valueLineBreakMode))
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(value)
        }
    }
}

struct IndexKVSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(ToolTheme.border)
            .clipShape(RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                    .strokeBorder(ToolTheme.border, lineWidth: 0.5)
            }
    }
}

struct IndexKV: View {
    let rows: [(String, String, Color?)]
    var emptyText = IndexEmptyStateCopy.autoShow("文本")
    var copyable = true
    var valueLineBreakMode: NSLineBreakMode? = .byCharWrapping
    var valueMotion: IndexValueMotionPolicy = .textSwap

    var body: some View {
        IndexKVSurface {
            VStack(spacing: 1) {
                if rows.isEmpty {
                    Text(emptyText)
                        .font(ToolTypography.bodyPlain)
                        .foregroundStyle(ToolTheme.textTertiary)
                        .frame(maxWidth: .infinity, minHeight: 70, alignment: .center)
                        .background(ToolTheme.panelBackground)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        IndexKVRow(
                            key: row.0,
                            value: row.1,
                            color: row.2,
                            copyable: copyable,
                            valueLineBreakMode: valueLineBreakMode,
                            valueMotion: valueMotion
                        )
                    }
                }
            }
        }
    }
}

struct IndexScrollableKVRow: Identifiable {
    let id: String
    let key: String
    let value: String
    let color: Color?
}

struct IndexScrollableKV: View {
    let rows: [IndexScrollableKVRow]
    var emptyText = IndexEmptyStateCopy.autoShow("文本")
    var copyable = true
    var valueLineBreakMode: NSLineBreakMode? = .byCharWrapping
    var valueMotion: IndexValueMotionPolicy = .textSwap
    var emptyCentered = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presenceUpdateID: [String] {
        rows.flatMap { [$0.id, $0.key, $0.value, String(reflecting: $0.color)] }
    }

    var body: some View {
        IndexResultPresence(
            value: rows.isEmpty ? nil : rows,
            updateID: presenceUpdateID,
            scrollable: true
        ) { snapshot, animatesRowInsertion in
            resultSurface(snapshot, animatesRowInsertion: animatesRowInsertion)
        } empty: {
            if emptyCentered {
                Text(emptyText)
                    .font(ToolTypography.bodyPlain)
                    .foregroundStyle(ToolTheme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                IndexKV(
                    rows: [],
                    emptyText: emptyText,
                    copyable: copyable,
                    valueLineBreakMode: valueLineBreakMode,
                    valueMotion: valueMotion
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func resultSurface(
        _ snapshot: [IndexScrollableKVRow],
        animatesRowInsertion: Bool
    ) -> some View {
        let surface = IndexKVSurface {
            VStack(spacing: 1) {
                ForEach(snapshot) { row in
                    IndexKVRow(
                        key: row.key,
                        value: row.value,
                        color: row.color,
                        copyable: copyable,
                        valueLineBreakMode: valueLineBreakMode,
                        valueMotion: valueMotion
                    )
                    .toolTransition(
                        animatesRowInsertion ? ToolMotion.Transition.topRowInsertion : .identity,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .frame(minHeight: 70, alignment: .top)

        if animatesRowInsertion {
            surface
                .toolAnimation(ToolMotion.Preset.orderedContent, value: snapshot.map(\.id))
        } else {
            surface
        }
    }
}

struct IndexShortResultKV: View {
    let rows: [(String, String, Color?)]
    var emptyText = IndexEmptyStateCopy.autoShow("文本")
    var copyable = true
    var valueLineBreakMode: NSLineBreakMode = .byCharWrapping
    var workspaceSemantic: IndexWorkspaceSemantic = .naturalHeightShortResultPanel
    var valueMotion: IndexValueMotionPolicy = .textSwap

    private var presenceUpdateID: [String] {
        rows.flatMap { [$0.0, $0.1, String(reflecting: $0.2)] }
    }

    var body: some View {
        IndexWorkspaceResultSurface(workspaceSemantic: workspaceSemantic) {
            IndexResultPresence(
                value: rows.isEmpty ? nil : rows,
                updateID: presenceUpdateID
            ) { snapshot in
                IndexKV(
                    rows: snapshot,
                    emptyText: emptyText,
                    copyable: copyable,
                    valueLineBreakMode: valueLineBreakMode,
                    valueMotion: valueMotion
                )
            } empty: {
                IndexKV(
                    rows: [],
                    emptyText: emptyText,
                    copyable: copyable,
                    valueLineBreakMode: valueLineBreakMode,
                    valueMotion: valueMotion
                )
            }
        }
    }
}

// MARK: - IndexSurfaceRow

struct IndexSurfaceRow<Content: View>: View {
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 8
    /// 行表面底色。默认落在面板白底上；图片工作区把行放到 clay 画布
    /// 上时传 `panelBackground`，让卡片从画布里浮出来。
    var fill: Color = ToolTheme.editorBackground
    private let content: Content

    init(
        horizontalPadding: CGFloat = 12,
        verticalPadding: CGFloat = 8,
        fill: Color = ToolTheme.editorBackground,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.fill = fill
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(fill, in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                    .strokeBorder(ToolTheme.border, lineWidth: 0.5)
            }
    }
}

struct IndexResultCardItem: Identifiable {
    let id: String
    let label: String
    let value: String
    var badgeText: String?
    var copyHelp = "复制此项"
}

/// 卡片按可用宽度自然展开，结果只随页面滚动。
final class IndexShortResultCardList: ToolSurface {
    let workspaceSemantic = IndexWorkspaceSemantic.naturalHeightShortResultPanel
    private weak var owner: ToolPageController?
    private var rows: [IndexResultCard] = []
    private let empty = NSTextField.toolLabel("", font: ToolFonts.bodyPlain, color: ToolPalette.textTertiary)

    init(owner: ToolPageController, items: [IndexResultCardItem] = []) {
        self.owner = owner
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        empty.alignment = .center
        addSubview(empty)
        display(items)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var emptyText: String {
        get { empty.stringValue }
        set { empty.stringValue = newValue }
    }

    func display(_ items: [IndexResultCardItem]) {
        guard let owner else { return }
        let animate = owner.entryGeneration > 0 && window != nil && !owner.reduceMotion && !ToolMotion.systemReduceMotionEnabled
        if rows.isEmpty != items.isEmpty, animate {
            let fade = CATransition()
            fade.duration = items.isEmpty ? ToolMotion.ResultPresence.exitDuration : ToolMotion.ResultPresence.appearanceDuration
            layer?.add(fade, forKey: "presence")
        }
        while rows.count > items.count { rows.removeLast().removeFromSuperview() }
        for (index, item) in items.enumerated() {
            if index == rows.count {
                let row = IndexResultCard(owner: owner)
                addSubview(row)
                rows.append(row)
            }
            rows[index].display(item, animate: animate && indexGeneratedResultValueMotion(index: index, limit: 8) == .textSwap)
        }
        empty.isHidden = !items.isEmpty
        fill = items.isEmpty ? ToolPalette.editorBackground : .clear
        stroke = items.isEmpty ? ToolPalette.border : .clear
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        guard !rows.isEmpty else { return 70 }
        var y: CGFloat = 8
        let available = max(0, width - 16)
        for row in rows {
            row.frame = NSRect(x: 8, y: y, width: available, height: row.height(for: available))
            y = row.frame.maxY + 8
        }
        return y
    }

    override func layout() {
        super.layout()
        let h = empty.intrinsicContentSize.height
        empty.frame = NSRect(x: 12, y: bounds.midY - h / 2, width: max(0, bounds.width - 24), height: h)
    }
}

private final class IndexResultCard: ToolSurface {
    private let name = NSTextField.toolLabel("", font: ToolFonts.micro, color: ToolPalette.textTertiary)
    private let badge = ToolSurface()
    private let badgeText = NSTextField.toolLabel("", font: ToolFonts.monoValueSmall, color: ToolPalette.warning)
    private let value = ToolResultLabel(wrappingLabelWithString: "")
    private weak var owner: ToolPageController?
    private lazy var copy: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        self.owner?.copyText(self.value.stringValue, from: self.copy)
    }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.field
        badge.fill = ToolPalette.warningSoft
        badge.stroke = ToolPalette.warning.withAlphaComponent(0.26)
        badge.strokeWidth = 1
        badge.radius = ToolMetrics.CornerRadius.control
        badge.addSubview(badgeText)
        value.maximumNumberOfLines = 0
        value.lineBreakMode = .byCharWrapping
        value.wantsLayer = true
        addSubview(name)
        addSubview(badge)
        addSubview(value)
        addSubview(copy)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ item: IndexResultCardItem, animate: Bool) {
        name.stringValue = item.label
        badge.isHidden = item.badgeText == nil
        badgeText.stringValue = item.badgeText ?? ""
        copy.resetCopyFeedback()
        copy.setActionLabel(item.copyHelp)
        copy.setAccessibilityIdentifier("result.copy." + item.id)
        copy.isEnabled = !item.value.isEmpty
        if animate && !value.stringValue.isEmpty && value.stringValue != item.value {
            let fade = CATransition()
            fade.duration = ToolMotion.Duration.quick
            value.layer?.add(fade, forKey: "swap")
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.lineSpacing = 5
        value.attributedStringValue = NSAttributedString(string: item.value, attributes: [
            .font: ToolFonts.monoLabel, .foregroundColor: ToolPalette.textPrimary, .paragraphStyle: paragraph
        ])
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        value.preferredMaxLayoutWidth = max(1, width - 24)
        return 8 + 24 + 6 + ceil(value.intrinsicContentSize.height) + 8
    }

    override func layout() {
        super.layout()
        let size = name.intrinsicContentSize
        name.frame = NSRect(origin: NSPoint(x: 10, y: 20 - size.height / 2), size: size)
        let tag = badgeText.intrinsicContentSize
        badgeText.frame = NSRect(origin: NSPoint(x: 8, y: 3), size: tag)
        badge.frame = NSRect(x: name.frame.maxX + 8, y: 17 - tag.height / 2, width: tag.width + 16, height: tag.height + 6)
        copy.frame = NSRect(x: bounds.width - 36, y: 8, width: 24, height: 24)
        value.frame = NSRect(x: 10, y: 38, width: max(0, bounds.width - 20), height: max(0, bounds.height - 46))
    }
}

struct IndexDiagnosticStatusButton: View {
    let payload: IndexWorkspaceDiagnosticPayload
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsPopover = false

    var body: some View {
        Button {
            showsPopover.toggle()
        } label: {
            Image(systemName: payload.tone.systemImage)
                .font(.system(size: ToolMetrics.IconSize.medium, weight: .semibold))
                .foregroundStyle(payload.tone.tint)
                .frame(width: 24, height: 24)
                .background(payload.tone.softFill, in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.control, style: .continuous)
                        .strokeBorder(payload.tone.tint.opacity(0.45), lineWidth: 0.5)
                }
                .contentShape(RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(payload.tone.accessibilityPrefix)：\(payload.text)")
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: payload.tone.systemImage)
                    .font(.system(size: ToolMetrics.IconSize.large, weight: .semibold))
                    .foregroundStyle(payload.tone.tint)
                    .accessibilityHidden(true)

                Text(payload.text)
                    .font(ToolTypography.label)
                    .foregroundStyle(ToolTheme.textPrimary)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: min(payload.maxWidth, 360), alignment: .leading)
            .background(ToolTheme.popoverBackground)
            .preferredColorScheme(colorScheme)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(payload.tone.accessibilityPrefix)：\(payload.text)")
        }
    }
}

struct IndexWorkspaceDiagnosticRegion<Content: View>: View {
    let text: String?
    var tone: ToolFeedbackTone = .error
    var maxWidth: CGFloat = 460
    private let content: Content

    init(
        _ text: String?,
        tone: ToolFeedbackTone = .error,
        maxWidth: CGFloat = 460,
        @ViewBuilder content: () -> Content
    ) {
        self.text = text
        self.tone = tone
        self.maxWidth = maxWidth
        self.content = content()
    }

    private var visibleText: String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .preference(key: IndexWorkspaceDiagnosticPreferenceKey.self, value: diagnosticPayload)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .toolAnimation(ToolMotion.Preset.diagnostic, value: text)
    }

    private var diagnosticPayload: IndexWorkspaceDiagnosticPayload? {
        guard let visibleText else { return nil }
        return IndexWorkspaceDiagnosticPayload(text: visibleText, tone: tone, maxWidth: maxWidth)
    }
}

struct IndexWorkspaceDiagnosticPayload: Equatable {
    let text: String
    let tone: ToolFeedbackTone
    let maxWidth: CGFloat
}

struct IndexWorkspaceDiagnosticPresentationState: Equatable {
    private(set) var current: IndexWorkspaceDiagnosticPayload?

    mutating func update(
        to next: IndexWorkspaceDiagnosticPayload?
    ) -> IndexWorkspaceDiagnosticPayload? {
        let previous = current
        current = next

        guard let next else { return nil }
        guard let previous else { return next }
        guard next.tone.workspaceDiagnosticPriority > previous.tone.workspaceDiagnosticPriority else {
            return nil
        }
        return next
    }
}

struct IndexWorkspaceDiagnosticPreferenceKey: PreferenceKey {
    static let defaultValue: IndexWorkspaceDiagnosticPayload? = nil

    static func reduce(
        value: inout IndexWorkspaceDiagnosticPayload?,
        nextValue: () -> IndexWorkspaceDiagnosticPayload?
    ) {
        guard let candidate = nextValue() else { return }
        guard let current = value else {
            value = candidate
            return
        }

        if candidate.tone.workspaceDiagnosticPriority > current.tone.workspaceDiagnosticPriority {
            value = candidate
        }
    }
}

extension View {
    func indexWorkspaceDiagnostic(
        _ text: String?,
        tone: ToolFeedbackTone = .error,
        maxWidth: CGFloat = 460
    ) -> some View {
        IndexWorkspaceDiagnosticRegion(text, tone: tone, maxWidth: maxWidth) {
            self
        }
    }
}

// MARK: - IndexStatGrid

/// Statistics display grid
struct IndexStatGrid: View {
    let stats: [(String, String)]
    var valueMotion: IndexValueMotionPolicy = .textSwap

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                VStack(alignment: .leading, spacing: 3) {
                    Text(stat.1)
                        .font(ToolTypography.statValue)
                        .foregroundStyle(ToolTheme.accentHover)
                        .indexValueMotion(valueMotion, id: stat.1)
                    Text(stat.0)
                        .font(ToolTypography.caption)
                        .foregroundStyle(ToolTheme.textSecondary)
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ToolTheme.panelBackground)
            }
        }
        .background(ToolTheme.border)
        .clipShape(RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                .strokeBorder(ToolTheme.border, lineWidth: 0.5)
        }
    }
}
