import AppKit

final class NumberConversionOptions: ToolSurface {
    private let tray = ToolSurface()
    private let cursor = ToolSurface()
    private let compact: Bool
    private let action: (String) -> Void
    private var trayOriginX: CGFloat = 2
    private var segments: [(id: String, button: ToolActionButton)] = []
    private var selected: String?

    init(label: String? = nil, items: [(String, String)], compact: Bool = false,
         accessibilityLabel: String? = nil, action: @escaping (String) -> Void) {
        self.compact = compact
        self.action = action
        super.init(frame: .zero)
        var x: CGFloat = 2
        if let label {
            let title = NSTextField.toolLabel(label, font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
            let size = title.intrinsicContentSize
            title.frame = NSRect(x: x - 2, y: 17 - size.height / 2, width: size.width, height: size.height)
            addSubview(title)
            x = title.frame.maxX + ToolMetrics.Spacing.sm
        }
        trayOriginX = x
        tray.fill = ToolPalette.segmentedTray
        tray.stroke = ToolPalette.border
        tray.strokeWidth = ToolMetrics.BorderWidth.hairline
        tray.radius = ToolMetrics.CornerRadius.field
        tray.setAccessibilityRole(.group)
        tray.setAccessibilityElement(true)
        tray.setAccessibilityLabel(accessibilityLabel ?? label)
        addSubview(tray)
        cursor.radius = ToolMetrics.CornerRadius.nestedControl
        cursor.fill = ToolPalette.elevatedBackground
        cursor.stroke = ToolPalette.border
        cursor.strokeWidth = ToolMetrics.BorderWidth.hairline
        cursor.setAccessibilityElement(false)
        cursor.wantsLayer = true
        tray.addSubview(cursor)
        updateItems(items)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateItems(_ items: [(String, String)]) {
        for (_, button) in segments { button.removeFromSuperview() }
        segments.removeAll(keepingCapacity: true)
        let itemHeight = compact ? ToolMetrics.ControlHeight.icon24 : ToolMetrics.ControlHeight.compact28
        var offset: CGFloat = 2
        for (id, title) in items {
            let button = ToolActionButton(title, style: .segment) { [action] in action(id) }
            button.setAccessibilityRole(.button)
            let size = button.intrinsicContentSize
            let widthAdjustment: CGFloat = compact ? (title.count <= 1 ? 8 : 4) : 0
            button.frame = NSRect(x: offset, y: 2, width: max(28, size.width - widthAdjustment), height: itemHeight)
            offset = button.frame.maxX + 2
            tray.addSubview(button)
            segments.append((id, button))
        }
        tray.frame = NSRect(x: trayOriginX, y: 1, width: max(4, offset), height: itemHeight + 4)
        selected = nil
        cursor.isHidden = true
        invalidateIntrinsicContentSize()
    }

    func setEnabled(_ enabled: Bool) {
        for (_, button) in segments { button.isEnabled = enabled }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: tray.frame.maxX + 2, height: tray.frame.height + 2) }

    func select(_ id: String, reduceMotion: Bool) {
        guard selected != id else { return }
        let previous = selected
        let animate = selected != nil && !reduceMotion && !ToolMotion.systemReduceMotionEnabled && window != nil
        selected = id
        cursor.isHidden = !segments.contains { $0.id == id }
        for (key, button) in segments {
            let active = id == key
            if animate && (key == previous || active) {
                let fade = CATransition()
                fade.duration = ToolMotion.Duration.labelXfade
                button.layer?.add(fade, forKey: "selection")
            }
            button.state = active ? .on : .off
            button.setAccessibilitySelected(active)
            guard active else { continue }
            if animate {
                let stretch = CAKeyframeAnimation(keyPath: "transform.scale.x")
                stretch.duration = ToolMotion.Duration.base
                stretch.values = [1, ToolMotion.SegmentedCursor.stretchPeak, 1]
                stretch.calculationMode = .cubic
                cursor.layer?.add(stretch, forKey: "stretch")
                ToolMotion.AppKitPreset.segmentedCursor.animate { cursor.animator().frame = button.frame }
            } else { cursor.frame = button.frame }
        }
    }
}

final class NumberConversionValue: ToolSurface {
    let value = ToolResultLabel(labelWithString: "")
    private let key: NSTextField?
    private weak var owner: ToolPageController?
    private lazy var copyButton: ToolActionButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        guard let self, !self.isHiddenOrHasHiddenAncestor, !self.value.stringValue.isEmpty else { return }
        self.owner?.copyText(self.value.stringValue, from: self.copyButton)
    }

    init(key: String? = nil, owner: ToolPageController) {
        let mono = ToolFonts.monoLabel
        self.key = key.map { NSTextField.toolLabel($0, font: mono, color: ToolPalette.textSecondary) }
        self.owner = owner
        super.init(frame: .zero)
        if let label = self.key {
            addSubview(label)
            value.font = mono
            value.textColor = ToolPalette.textSecondary
            value.maximumNumberOfLines = 0
            value.lineBreakMode = .byCharWrapping
            value.cell?.wraps = true
        } else {
            value.font = ToolFonts.heroValue
            value.maximumNumberOfLines = 1
            value.lineBreakMode = .byTruncatingTail
            value.textColor = ToolPalette.accentHover
            value.wantsLayer = true
        }
        value.isEditable = false
        addSubview(value)
        addSubview(copyButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String) {
        guard value.stringValue != text else { return }
        if key == nil, !text.isEmpty, !value.stringValue.isEmpty,
           owner?.entryGeneration != 0, owner?.reduceMotion == false, !isHiddenOrHasHiddenAncestor {
            animateValue()
        }
        value.stringValue = text
        needsLayout = true
    }

    private func animateValue() {
        let previous = NSTextField.toolLabel(value.stringValue, font: value.font ?? ToolFonts.statValue, color: ToolPalette.accentHover)
        previous.frame = value.frame
        previous.setAccessibilityElement(false)
        addSubview(previous, positioned: .below, relativeTo: value)
        ToolMotion.AppKitPreset.controlFeedback.animate {
            previous.animator().alphaValue = 0
            previous.animator().setFrameOrigin(previous.frame.origin.applying(.init(translationX: 0, y: -ToolMotion.Distance.valueSwapRise)))
        } completion: { [weak previous] in previous?.removeFromSuperview() }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = ToolMotion.Distance.valueSwapRise
        rise.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let incoming = CAAnimationGroup()
        incoming.animations = [rise, fade]
        incoming.duration = ToolMotion.Duration.quick
        incoming.beginTime = CACurrentMediaTime() + ToolMotion.Duration.valueSwapDelay
        incoming.fillMode = .backwards
        value.layer?.add(incoming, forKey: "heroArrival")
    }

    private func valueWidth(_ width: CGFloat) -> CGFloat {
        max(1, width - 26 - 130 - 24 - copyButton.intrinsicContentSize.width)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard key != nil else { return 92 + ceil(ToolFonts.heroValue.boundingRectForFont.height) }
        let size = NSSize(width: valueWidth(width), height: CGFloat.greatestFiniteMagnitude)
        let height = value.cell?.cellSize(forBounds: NSRect(origin: .zero, size: size)).height ?? 0
        return 18 + max(copyButton.intrinsicContentSize.height, ceil(height))
    }

    override func layout() {
        super.layout()
        let buttonSize = copyButton.intrinsicContentSize
        if let key {
            key.frame = NSRect(x: 11, y: 9, width: 130, height: key.intrinsicContentSize.height)
            value.frame = NSRect(x: 153, y: 9, width: valueWidth(bounds.width), height: max(0, bounds.height - 18))
            copyButton.frame = NSRect(x: bounds.width - buttonSize.width - 13, y: 9, width: buttonSize.width, height: buttonSize.height)
        } else {
            let available = max(0, bounds.width - 60 - buttonSize.width)
            let original = ToolFonts.heroValue
            let fullWidth = (value.stringValue as NSString).size(withAttributes: [.font: original]).width
            let scale = min(1, max(0.5, (available - 4) / max(1, fullWidth)))
            let sizeInPoints = original.pointSize * scale
            if value.font?.pointSize != sizeInPoints {
                value.font = .monospacedSystemFont(ofSize: sizeInPoints, weight: .semibold)
            }
            let size = value.intrinsicContentSize
            let width = min(size.width, available)
            let x = (bounds.width - width - 12 - buttonSize.width) / 2
            value.frame = NSRect(x: x, y: bounds.midY - size.height / 2, width: width, height: size.height)
            copyButton.frame = NSRect(origin: NSPoint(x: value.frame.maxX + 12, y: bounds.midY - buttonSize.height / 2), size: buttonSize)
        }
    }
}
