import AppKit

enum IndexSliderTrack {
    case fill
    case gradient([NSColor])
    case alpha(color: NSColor)

    static func checkerboard(in rect: CGRect) {
        let side: CGFloat = 4
        let lightTile = ToolTheme.dynamicNSColor(light: 0xFFFFFF, dark: 0x2C2C34)
        let darkTile = ToolTheme.dynamicNSColor(light: 0xD4D4DC, dark: 0x1A1A20)
        lightTile.setFill()
        rect.fill()
        darkTile.setFill()
        for row in 0..<Int(ceil(rect.height / side)) {
            let start = rect.minX + (row.isMultiple(of: 2) ? 0 : side)
            for x in stride(from: start, to: rect.maxX, by: side * 2) {
                CGRect(x: x, y: rect.minY + CGFloat(row) * side, width: side, height: side).fill()
            }
        }
    }
}

final class IndexSlider: ToolSurface {
    private let range: ClosedRange<Double>
    private let step: Double
    private var value: Double
    private let onChange: (Double) -> Void
    private let knob: CGFloat = 16
    var track = IndexSliderTrack.fill { didSet { needsDisplay = true } }
    var isLive = false { didSet { setAccessibilityEnabled(isLive) } }

    init(_ label: String, range: ClosedRange<Double>, step: Double, onChange: @escaping (Double) -> Void) {
        self.range = range
        self.step = step
        self.onChange = onChange
        value = range.lowerBound
        super.init(frame: .zero)
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(label)
        setAccessibilityMinValue(range.lowerBound)
        setAccessibilityMaxValue(range.upperBound)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ value: Double, text: String) {
        self.value = value
        setAccessibilityValue(value)
        setAccessibilityValueDescription(text)
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { isLive }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 2),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }
    override func mouseDown(with event: NSEvent) { mouseDragged(with: event) }
    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = min(1, max(0, (x - knob / 2) / max(1, bounds.width - knob)))
        setValue(range.lowerBound + fraction * span)
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow, .rightArrow: _ = accessibilityPerformIncrement()
        case .downArrow, .leftArrow: _ = accessibilityPerformDecrement()
        default: super.keyDown(with: event)
        }
    }

    private var span: Double { range.upperBound - range.lowerBound }
    private var increment: Double { step > 0 ? step : span / 10 }
    override func accessibilityPerformIncrement() -> Bool { setValue(value + increment) }
    override func accessibilityPerformDecrement() -> Bool { setValue(value - increment) }

    @discardableResult
    private func setValue(_ raw: Double) -> Bool {
        guard isLive, !isHiddenOrHasHiddenAncestor else { return false }
        let stepped = step > 0 ? (raw / step).rounded() * step : raw
        let next = min(range.upperBound, max(range.lowerBound, stepped))
        if next != value {
            value = next
            onChange(next)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
        return true
    }

    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let rect = CGRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        let x = max(0, bounds.width - knob) * min(1, max(0, (value - range.lowerBound) / span))
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        switch track {
        case .fill:
            ToolPalette.editorBackground.setFill()
            rect.fill()
            ToolPalette.accent.setFill()
            CGRect(x: 0, y: rect.minY, width: x + knob / 2, height: rect.height).fill()
        case .gradient(let colors):
            NSGradient(colors: colors)?.draw(in: rect, angle: 0)
        case .alpha(let color):
            IndexSliderTrack.checkerboard(in: rect)
            NSGradient(starting: color.withAlphaComponent(0), ending: color)?.draw(in: rect, angle: 0)
        }
        NSGraphicsContext.restoreGraphicsState()
        ToolPalette.border.setStroke()
        path.lineWidth = 0.5
        path.stroke()

        // Studio-neutral circular thumb with crisp contrast border (never clashes with preview color!)
        let thumbRect = CGRect(x: x, y: bounds.midY - knob / 2, width: knob, height: knob).insetBy(dx: 1, dy: 1)
        let thumb = NSBezierPath(ovalIn: thumbRect)
        NSColor.white.setFill()
        thumb.fill()
        ToolTheme.dynamicNSColor(light: 0x000000, dark: 0x000000, alpha: 0.24, darkAlpha: 0.55).setStroke()
        thumb.lineWidth = 1
        thumb.stroke()
    }
}
