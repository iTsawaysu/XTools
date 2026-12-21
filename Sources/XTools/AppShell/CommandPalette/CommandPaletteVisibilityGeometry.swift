import AppKit

struct CommandPaletteVisibilityGeometry: Equatable {
    let opacity: Double
    let offsetY: CGFloat

    static func resolve(
        progress: CGFloat,
        reduceMotion: Bool
    ) -> Self {
        let progress = min(max(progress, 0), 1)
        return Self(
            opacity: Double(progress),
            offsetY: reduceMotion
                ? 0
                : ToolMotion.PaletteMotion.riseDistance * (1 - progress)
        )
    }
}
