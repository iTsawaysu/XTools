import AppKit
import SwiftUI

enum ToolFeedbackTone: Equatable {
    case success
    case error
    case warning
    case info

    var systemImage: String {
        switch self {
        case .success:
            return "checkmark.circle.fill"
        case .error:
            return "xmark.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .info:
            return "info.circle.fill"
        }
    }

    var tint: Color { Color(nsColor: nativeTint) }
    var softFill: Color { Color(nsColor: nativeSoftFill) }

    var nativeTint: NSColor {
        switch self {
        case .success:
            return ToolPalette.success
        case .error:
            return ToolPalette.error
        case .warning:
            return ToolPalette.warning
        case .info:
            return ToolPalette.accent
        }
    }

    var nativeSoftFill: NSColor {
        switch self {
        case .success:
            return ToolPalette.successSoft
        case .error:
            return ToolPalette.errorSoft
        case .warning:
            return ToolPalette.warningSoft
        case .info:
            return ToolPalette.accentSoft
        }
    }

    var accessibilityPrefix: String {
        switch self {
        case .success:
            return "成功"
        case .error:
            return "错误"
        case .warning:
            return "警告"
        case .info:
            return "信息"
        }
    }

    var defaultToastDuration: TimeInterval {
        switch self {
        case .success, .info:
            return 2.0
        case .warning, .error:
            return 4.0
        }
    }

    var workspaceDiagnosticPriority: Int {
        switch self {
        case .success:
            return 0
        case .info:
            return 1
        case .warning:
            return 2
        case .error:
            return 3
        }
    }
}
