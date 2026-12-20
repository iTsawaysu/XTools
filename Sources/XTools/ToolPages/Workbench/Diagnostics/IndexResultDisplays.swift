import AppKit
import XToolsCore

enum IndexValueMotionPolicy: Equatable {
    case textSwap
    case immediate
}

func indexGeneratedResultValueMotion(index: Int, limit: Int) -> IndexValueMotionPolicy {
    index >= 0 && index < limit ? .textSwap : .immediate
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
        fill = .clear
        stroke = .clear
        strokeWidth = 0
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        guard !rows.isEmpty else { return 70 }
        var y: CGFloat = 4
        let available = max(0, width)
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: available, height: row.height(for: available))
            y = row.frame.maxY + 10
        }
        return max(0, y - 6)
    }

    override func layout() {
        super.layout()
        let h = empty.intrinsicContentSize.height
        empty.frame = NSRect(x: 12, y: bounds.midY - h / 2, width: max(0, bounds.width - 24), height: h)
    }
}

private final class IndexResultCard: ToolSurface {
    private let name = NSTextField.toolLabel("", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private let badgeText = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.warning)
    private let value = ToolResultLabel(wrappingLabelWithString: "")
    private weak var owner: ToolPageController?
    private var hover: NSTrackingArea?
    private lazy var copy: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        self.owner?.copyText(self.value.stringValue, from: self.copy)
    }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        wantsLayer = true
        fill = .clear
        stroke = .clear
        strokeWidth = 0
        radius = ToolMetrics.CornerRadius.control
        value.maximumNumberOfLines = 0
        value.lineBreakMode = .byCharWrapping
        value.wantsLayer = true
        addSubview(name)
        addSubview(badgeText)
        addSubview(value)
        addSubview(copy)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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

    func display(_ item: IndexResultCardItem, animate: Bool) {
        name.stringValue = item.label
        badgeText.isHidden = item.badgeText == nil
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
        value.preferredMaxLayoutWidth = max(1, width - 20)
        return 8 + 22 + 4 + ceil(value.intrinsicContentSize.height) + 8
    }

    override func layout() {
        super.layout()
        let size = name.intrinsicContentSize
        name.frame = NSRect(origin: NSPoint(x: 10, y: 19 - size.height / 2), size: size)
        let tag = badgeText.intrinsicContentSize
        badgeText.frame = NSRect(x: name.frame.maxX + 8, y: 19 - tag.height / 2, width: tag.width, height: tag.height)
        copy.frame = NSRect(x: bounds.width - 34, y: 7, width: 24, height: 24)
        value.frame = NSRect(x: 10, y: 34, width: max(0, bounds.width - 20), height: max(0, bounds.height - 42))
    }
}
