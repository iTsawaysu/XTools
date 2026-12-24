import AppKit

@MainActor
enum AppKitKeycap {
    static func draw(_ label: String, in key: NSRect, onAccent: Bool = false) {
        let radius = ToolMetrics.CornerRadius.keycap
        (onAccent ? ToolPalette.onAccentSurface : ToolPalette.chipBed).setFill()
        NSBezierPath(roundedRect: key, xRadius: radius, yRadius: radius).fill()
        let text = spacedLabel(label) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: ToolFonts.keycap,
            .foregroundColor: onAccent ? ToolPalette.onAccentForeground : ToolPalette.textSecondary
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2), withAttributes: attributes)
    }

    static func spacedLabel(_ label: String) -> String {
        label.map(String.init).joined(separator: "\u{2009}")
    }
}
