import AppKit

/// 选中态随当前原生行同步绘制。行被过滤或重排时不会残留旧的高亮位置。
enum CommandPaletteSelectionHighlight {
    static func draw(in bounds: NSRect, keyboard: Bool) {
        _ = keyboard
        let radius = ToolMetrics.CornerRadius.control
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        ToolPalette.selectionFill.setFill()
        path.fill()
    }
}
