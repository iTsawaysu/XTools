import AppKit

@MainActor
enum AppKitKeycap {
    static func draw(_ label: String, in key: NSRect, onAccent: Bool = false) {
        let radius = ToolMetrics.CornerRadius.keycap
        (onAccent ? ToolPalette.onAccentWall : ToolPalette.keycapWall).setFill()
        NSBezierPath(roundedRect: key, xRadius: radius, yRadius: radius).fill()
        (onAccent ? ToolPalette.onAccentSurface : ToolPalette.keycapSurface).setFill()
        let surface = key.insetBy(dx: 0, dy: 0.75).offsetBy(dx: 0, dy: -0.75)
        NSBezierPath(roundedRect: surface, xRadius: radius, yRadius: radius).fill()
        let text = spacedLabel(label) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.keycap, .foregroundColor: (onAccent ? ToolPalette.onAccentForeground : ToolPalette.textPrimary)]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2 - 1), withAttributes: attributes)
    }

    static func spacedLabel(_ label: String) -> String {
        label.map(String.init).joined(separator: "\u{2009}")
    }
}
