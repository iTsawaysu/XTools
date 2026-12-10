import AppKit

enum IndexBadgeTone: Sendable {
    case neutral
    case success
    case warning
    case error
    case accent

    var tint: NSColor {
        switch self {
        case .neutral: return ToolPalette.textSecondary
        case .success: return ToolPalette.success
        case .warning: return ToolPalette.warning
        case .error: return ToolPalette.error
        case .accent: return ToolPalette.accentHover
        }
    }

    var softFill: NSColor {
        switch self {
        case .neutral: return ToolPalette.editorBackground
        case .success: return ToolPalette.successSoft
        case .warning: return ToolPalette.warningSoft
        case .error: return ToolPalette.errorSoft
        case .accent: return ToolPalette.accentSoft
        }
    }
}
