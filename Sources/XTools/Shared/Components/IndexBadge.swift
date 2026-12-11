import AppKit

enum IndexBadgeTone: Sendable {
    case neutral
    case success
    case error

    var tint: NSColor {
        switch self {
        case .neutral: return ToolPalette.textSecondary
        case .success: return ToolPalette.success
        case .error: return ToolPalette.error
        }
    }
}
