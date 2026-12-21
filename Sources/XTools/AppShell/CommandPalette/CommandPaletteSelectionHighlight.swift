import AppKit

enum CommandPaletteSelectionHighlight {
    static func draw(in bounds: NSRect, keyboard: Bool) {
        _ = keyboard
        let radius = ToolMetrics.CornerRadius.control
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        ToolPalette.selectionFill.setFill()
        path.fill()
    }
}
