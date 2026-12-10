import AppKit

extension ToolSurface {
    func installSidebarBackground() {
        strokeWidth = 0
        if #available(macOS 26, *) {
            let effect = NSVisualEffectView(frame: bounds)
            effect.material = .sidebar
            effect.blendingMode = .withinWindow
            effect.autoresizingMask = [.width, .height]
            addSubview(effect)
            let tint = ToolSurface(frame: bounds)
            tint.fill = ToolPalette.sidebarBackground.withAlphaComponent(0.42)
            tint.strokeWidth = 0
            tint.autoresizingMask = [.width, .height]
            addSubview(tint)
        } else {
            fill = ToolPalette.sidebarBackground
        }
    }
}
