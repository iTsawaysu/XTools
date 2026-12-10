import AppKit

/// 槽位按序号复用，内容和辅助功能标签始终取当前值。仅新生成时播放入场动画。
final class IndexGeneratedValueRowList: ToolSurface {
    private weak var owner: ToolPageController?
    private let wrapsValues: Bool
    private let copyHelp: String
    private let scroll = NSScrollView()
    private let document = ToolSurface()
    private let empty = NSTextField.toolLabel("", font: ToolFonts.bodyPlain, color: ToolPalette.textTertiary)
    private var rows: [GeneratedValueRow] = []

    init(owner: ToolPageController, copyHelp: String, wrapsValues: Bool) {
        self.owner = owner
        self.copyHelp = copyHelp
        self.wrapsValues = wrapsValues
        super.init(frame: .zero)
        empty.alignment = .center
        empty.lineBreakMode = .byWordWrapping
        empty.maximumNumberOfLines = 0
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.documentView = document
        addSubview(scroll)
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ values: [String], emptyText: String = IndexEmptyStateCopy.noResults, animate: Bool) {
        guard let owner else { return }
        empty.stringValue = emptyText
        empty.isHidden = !values.isEmpty
        scroll.isHidden = values.isEmpty
        while rows.count > values.count { rows.removeLast().removeFromSuperview() }
        for (index, value) in values.enumerated() {
            if index == rows.count {
                let row = GeneratedValueRow(index: index, owner: owner, copyHelp: copyHelp, wraps: wrapsValues)
                rows.append(row)
                document.addSubview(row)
            }
            rows[index].display(value, animate: animate && !owner.reduceMotion)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let height = empty.intrinsicContentSize.height
        empty.frame = NSRect(x: 12, y: (70 - height) / 2, width: max(0, bounds.width - 24), height: height)
        let width = scroll.contentSize.width
        layoutRows(width: width)
        if scroll.contentSize.width != width { layoutRows(width: scroll.contentSize.width) }
    }

    private func layoutRows(width: CGFloat) {
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: width, height: row.height(for: width))
            y = row.frame.maxY
        }
        document.setFrameSize(NSSize(width: width, height: y))
    }
}

private final class GeneratedValueRow: ToolSurface {
    private let index: Int
    private let number: NSTextField
    private let value = ToolResultLabel(labelWithString: "")
    private let copyHelp: String
    private weak var owner: ToolPageController?
    private var hover: NSTrackingArea?
    private var feedback: Task<Void, Never>?
    private var hovered = false
    private lazy var copy: ToolActionButton = ToolActionButton(copyHelp, symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self else { return }
        self.owner?.copyText(self.value.stringValue, from: self.copy)
    }

    init(index: Int, owner: ToolPageController, copyHelp: String, wraps: Bool) {
        self.index = index
        self.owner = owner
        self.copyHelp = copyHelp
        number = .toolLabel(String(index + 1), font: ToolFonts.monoCaption, color: ToolPalette.textTertiary)
        super.init(frame: .zero)
        wantsLayer = true
        number.alignment = .right
        value.font = ToolFonts.codeBody
        value.textColor = ToolPalette.textPrimary
        value.lineBreakMode = wraps ? .byCharWrapping : .byTruncatingMiddle
        value.maximumNumberOfLines = wraps ? 0 : 1
        value.cell?.wraps = wraps
        copy.onPark = { [weak self] in self?.resetFeedback() }
        addSubview(number)
        addSubview(value)
        addSubview(copy)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(copyHelp)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String, animate: Bool) {
        resetFeedback()
        value.stringValue = text
        setAccessibilityLabel("\(index + 1) \(text)")
        layer?.removeAnimation(forKey: "arrival")
        guard animate else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.96
        scale.toValue = 1
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 2
        rise.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [fade, scale, rise]
        group.duration = ToolMotion.Duration.base
        group.timingFunction = ToolMotion.AppKitPreset.segmentedCursor.timingFunction
        group.beginTime = CACurrentMediaTime() + 0.03 * Double(min(index, 8))
        group.fillMode = .backwards
        layer?.add(group, forKey: "arrival")
    }

    private func textSize(for width: CGFloat) -> NSSize {
        let available = max(1, width - 2 * 14 - 18 - 2 * 12 - 24)
        let rect = NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
        let height = value.cell?.cellSize(forBounds: rect).height ?? value.intrinsicContentSize.height
        return NSSize(width: available, height: ceil(height))
    }

    func height(for width: CGFloat) -> CGFloat { max(44, textSize(for: width).height) }

    override func layout() {
        super.layout()
        let h = number.intrinsicContentSize.height
        number.frame = NSRect(x: 14, y: bounds.midY - h / 2, width: 18, height: h)
        let size = textSize(for: bounds.width)
        value.frame = NSRect(x: 44, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        copy.frame = NSRect(x: bounds.width - 38, y: bounds.midY - 12, width: 24, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ToolPalette.border.setFill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hover = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = copy.isLive; updateAppearance() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateAppearance() }
    override func mouseDown(with event: NSEvent) { _ = accessibilityPerformPress() }

    override func accessibilityPerformPress() -> Bool {
        guard copy.isLive, !isHiddenOrHasHiddenAncestor, let owner, owner.entryGeneration > 0 else { return false }
        // 整行沿用系统剪贴板，独立复制按钮使用页面注入的剪贴板。
        guard IndexPasteboard.copyString(value.stringValue) else {
            owner.toastCenter?.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            return false
        }
        owner.toastCenter?.show(ToolFeedbackCopy.copied, tone: .success)
        feedback?.cancel()
        feedback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ToolMotion.CopyTick.hold))
            guard !Task.isCancelled else { return }
            self?.feedback = nil
            self?.updateAppearance()
        }
        updateAppearance()
        return true
    }

    private func resetFeedback() {
        feedback?.cancel()
        feedback = nil
        copy.resetCopyFeedback()
        if !copy.isLive { hovered = false }
        updateAppearance()
    }

    private func updateAppearance() {
        fill = hovered ? ToolPalette.hoverFill : .clear
        copy.alphaValue = hovered || feedback != nil ? 1 : 0
    }
}
