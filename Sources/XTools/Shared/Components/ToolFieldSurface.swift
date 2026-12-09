import SwiftUI

enum ToolFieldHeight: Equatable {
    case field38
    case bar44

    var value: CGFloat {
        switch self {
        case .field38: return ToolMetrics.ControlHeight.field38
        case .bar44: return ToolMetrics.ControlHeight.bar44
        }
    }
}

enum ToolFieldSurfaceKind: Equatable {
    case editor
    case panel

    var fill: Color {
        switch self {
        case .editor: return ToolTheme.editorBackground
        case .panel: return ToolTheme.panelBackground
        }
    }
}

extension View {
    /// v9 field surface: one fill, one hairline, one focus width. No field
    /// shadow. Pages pass the height role instead of writing frame(height:).
    func toolFieldSurface(
        focused: Bool = false,
        height: ToolFieldHeight? = .field38,
        surface: ToolFieldSurfaceKind = .editor
    ) -> some View {
        Group {
            if let height {
                self.frame(height: height.value)
            } else {
                self
            }
        }
            .background(
                surface.fill,
                in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                    .strokeBorder(
                        focused ? ToolTheme.focusRing : ToolTheme.border,
                        lineWidth: focused ? ToolMetrics.BorderWidth.focus : ToolMetrics.BorderWidth.hairline
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
    }
}
