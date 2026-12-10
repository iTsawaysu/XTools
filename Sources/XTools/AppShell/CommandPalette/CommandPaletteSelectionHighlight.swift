import AppKit

/// 选中态随当前原生行同步绘制。行被过滤或重排时不会残留旧的高亮位置。
enum CommandPaletteSelectionHighlight {
    static func draw(in bounds: NSRect, keyboard: Bool) {
        let radius = ToolMetrics.CornerRadius.field
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        ToolPalette.selectionFill.setFill()
        path.fill()
        ToolPalette.selectionStroke.setStroke()
        path.lineWidth = 1
        path.stroke()
        guard keyboard else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 1.75), xRadius: radius, yRadius: radius)
        ToolPalette.focusRing.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
    }
}
