import AppKit
import SwiftUI

enum IndexActionSymbol {
    static let clear = "xmark.circle"
    static let searchClear = "xmark.circle.fill"
    static let stop = "stop.fill"
    static let removeResource = "trash"
    static let reset = "arrow.counterclockwise"
    static let refresh = "arrow.clockwise"
    static let save = "square.and.arrow.down"
    static let copy = "doc.on.doc"
}

// MARK: - IndexButtonStyle

struct IndexButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, primary: primary)
    }

    /// Extracted into a `View` so we can hold `@State` for hover — `ButtonStyle.Configuration`
    /// exposes `isPressed` but not hover. `@Environment(\.isEnabled)` gates the hover visual
    /// so disabled buttons don't light up.
    private struct StyleBody: View {
        let configuration: Configuration
        let primary: Bool

        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var hovering: Bool { isHovering && isEnabled }

        private var background: Color {
            if primary {
                return (configuration.isPressed || hovering) ? ToolTheme.accentHover : ToolTheme.accent
            }
            if configuration.isPressed { return ToolTheme.activeFill }
            // Quiet controls stay on the page surface until interaction. This
            // keeps action rows closer to Linear/Craft's low-noise grammar and
            // avoids a sea of bordered system buttons.
            return hovering ? ToolTheme.hoverFill : Color.clear
        }

        var body: some View {
            configuration.label
                .font(ToolTypography.bodyMedium)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(primary ? ToolTheme.onAccent : ToolTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: ToolMetrics.ControlHeight.cta32)
                .background(background, in: RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous)
                        .strokeBorder(primary ? ToolTheme.accent : (hovering ? ToolTheme.strongBorder : Color.clear), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: ToolMetrics.CornerRadius.field, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(!reduceMotion && configuration.isPressed ? ToolMotion.Scale.modal : 1)
                .onHover { isHovering = $0 }
                .toolAnimation(ToolMotion.Preset.controlFeedback, value: hovering)
                .toolAnimation(ToolMotion.Preset.controlFeedback, value: configuration.isPressed)
        }
    }
}

// MARK: - IndexPasteboard

enum IndexPasteboard {
    @discardableResult
    @MainActor
    static func copyString(_ string: String, to pasteboard: NSPasteboard? = nil) -> Bool {
        let destination = pasteboard ?? .general
        destination.clearContents()
        return destination.setString(string, forType: .string)
    }
}

private enum ToolPasteboardKey: EnvironmentKey {
    static var defaultValue: NSPasteboard? { nil }
}

extension EnvironmentValues {
    var toolPasteboard: NSPasteboard? {
        get { self[ToolPasteboardKey.self] }
        set { self[ToolPasteboardKey.self] = newValue }
    }
}

// MARK: - IndexFieldHeader

/// Field/pane header row: small secondary label on the leading side, trailing
/// quick actions (copy, segmented options, menus). Single home for the
/// `HStack { Text(label); Spacer; actions }` pattern so every pane header in
/// the app shares one type scale and color.
struct IndexFieldHeader<Accessory: View>: View {
    let title: String
    let accessory: Accessory

    init(_ title: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(ToolTypography.label)
                .foregroundStyle(ToolTheme.textSecondary)
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 8)

            accessory
                .layoutPriority(2)
        }
        .frame(maxWidth: .infinity, minHeight: ToolMetrics.ControlHeight.compact28, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - IndexIconButton

struct IndexIconButton: View {
    let systemImage: String
    let help: String
    /// `nil` models a momentary action. Passing a Boolean opts the control
    /// into toggle semantics for both styling and assistive technologies.
    var isActive: Bool? = nil
    var activeTint: Color = ToolTheme.accent
    var tint: Color = ToolTheme.textSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .toolMotionIconSwap(id: systemImage)
        }
        .buttonStyle(ToolIconActionButtonStyle(
            isActive: isActive ?? false,
            activeTint: activeTint,
            tint: tint
        ))
        .indexTooltip(help)
        .accessibilityLabel(help)
        .modifier(IndexIconButtonActiveAccessibility(isActive: isActive))
    }
}

private struct IndexIconButtonActiveAccessibility: ViewModifier {
    let isActive: Bool?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let isActive {
            content
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .accessibilityValue(isActive ? "已开启" : "已关闭")
        } else {
            content
        }
    }
}
