import AppKit

@MainActor
enum AppKitKeycap {
    static func draw(_ label: String, in key: NSRect, onAccent: Bool = false) {
        let radius = ToolMetrics.CornerRadius.keycap
        let path = NSBezierPath(roundedRect: key.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        (onAccent ? ToolPalette.onAccentSurface : ToolPalette.chipBed).setFill()
        path.fill()
        (onAccent ? ToolPalette.onAccentWall : ToolPalette.keycapWall).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        let text = spacedLabel(label) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: ToolFonts.keycap,
            .foregroundColor: onAccent ? ToolPalette.onAccentForeground : ToolPalette.textSecondary
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2), withAttributes: attributes)
    }

    /// Only add subtle hairline spacing between modifier glyphs (e.g. `⌘` + `K`), NEVER split words like `ESC` or `Tab`.
    static func spacedLabel(_ label: String) -> String {
        let lower = label.lowercased()
        if lower == "esc" { return "ESC" }
        if lower == "tab" { return "Tab" }
        if label.count > 1, label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            return label
        }
        return label.map(String.init).joined(separator: "\u{2009}")
    }
}

/// Pure `CALayer` keycap pill (zero `draw(_:)` backing store).
final class AppKitKeycapView: ToolSurface {
    private let label = NSTextField.toolLabel("", font: ToolFonts.keycap, color: ToolPalette.textSecondary)

    var keyText: String = "" {
        didSet {
            label.stringValue = AppKitKeycap.spacedLabel(keyText)
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    var onAccent: Bool = false {
        didSet { applyColors() }
    }

    init(_ text: String = "", onAccent: Bool = false) {
        self.onAccent = onAccent
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.keycap
        strokeWidth = 0.5
        label.alignment = .center
        addSubview(label)
        keyText = text
        label.stringValue = AppKitKeycap.spacedLabel(text)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func applyColors() {
        fill = onAccent ? ToolPalette.onAccentSurface : ToolPalette.chipBed
        stroke = onAccent ? ToolPalette.onAccentWall : ToolPalette.keycapWall
        label.textColor = onAccent ? ToolPalette.onAccentForeground : ToolPalette.textSecondary
    }

    override var intrinsicContentSize: NSSize {
        let s = label.toolFittingSize
        return NSSize(width: max(22, ceil(s.width) + 10), height: 18)
    }

    override func layout() {
        super.layout()
        let s = label.toolFittingSize
        label.frame = NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }
}
