import AppKit

/// Single source of truth for the app's visual language.
///
/// Neutral slate/off-white (light) and neutral graphite (dark) surface ladders
/// with a restrained terracotta clay accent reserved for primary CTAs, focus
/// rings, active toggles, and favorite stars.
///
/// Existing semantic token *names* are kept so all 33 tools restyle by value.
enum ToolTheme {
    enum Palette {
        static let chipBed = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.055, darkAlpha: 0.09)
        static let subtleShadow = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.12, darkAlpha: 0.36)
        static let cardShadow = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.08, darkAlpha: 0.36)
        static let paneHoverShadowResting = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.05, darkAlpha: 0.18)
        static let paneHoverShadowLifted = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.12, darkAlpha: 0.34)
        static let panelShadow = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.05, darkAlpha: 0.32)
        static let scrim = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.16, darkAlpha: 0.44)
        static let popoverBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x232328)
        static let elevatedBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x2D2D34)
        static let segmentedTray = dynamicNSColor(light: 0xECEEF1, dark: 0x131316)
        static let onAccent = dynamicNSColor(light: 0xFFFFFF, dark: 0x141416)
        static let accentBorder = dynamicNSColor(light: 0xC85A32, dark: 0xE07856, alpha: 0.32, darkAlpha: 0.36)
        static let keycapWall = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.06, darkAlpha: 0.09)
        static let keycapSurface = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.055, darkAlpha: 0.09)
        static let commandTriggerChip = dynamicNSColor(light: 0xECEEF1, dark: 0x25252B)
        static let onAccentSurface = dynamicNSColor(light: 0xFFFFFF, dark: 0x141416, alpha: 0.20, darkAlpha: 0.22)
        static let onAccentForeground = dynamicNSColor(light: 0xFFFFFF, dark: 0x141416)
        static let onAccentWall = dynamicNSColor(light: 0xFFFFFF, dark: 0x141416, alpha: 0.20, darkAlpha: 0.22)
        static let accent = dynamicNSColor(light: 0xC85A32, dark: 0xE07856)
        static let accentHover = dynamicNSColor(light: 0xB34B25, dark: 0xE98B6B)
        static let accentPressed = dynamicNSColor(light: 0x9C3F1D, dark: 0xC96747)
        static let accentSoft = dynamicNSColor(light: 0xC85A32, dark: 0xE07856, alpha: 0.10, darkAlpha: 0.14)
        static let textPrimary = dynamicNSColor(light: 0x18181B, dark: 0xF4F4F5)
        static let textSecondary = dynamicNSColor(light: 0x52525B, dark: 0xA1A1AA)
        static let textTertiary = dynamicNSColor(light: 0x8A8A93, dark: 0x71717A)
        static let editorBackground = dynamicNSColor(light: 0xF2F3F5, dark: 0x131316)
        static let workspaceBackground = dynamicNSColor(light: 0xF7F7F8, dark: 0x18181B)
        static let panelBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x202024)
        static let utilityBackground = dynamicNSColor(light: 0xECEEF1, dark: 0x28282E)
        static let selectionFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.065, darkAlpha: 0.085)
        static let selectionStroke = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.12, darkAlpha: 0.16)
        static let border = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08, darkAlpha: 0.07)
        static let strongBorder = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.13, darkAlpha: 0.12)
        static let hoverFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.04, darkAlpha: 0.05)
        static let focusRing = dynamicNSColor(light: 0xC85A32, dark: 0xE07856, alpha: 0.42, darkAlpha: 0.55)
        static let activeFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08, darkAlpha: 0.095)
        static let success = dynamicNSColor(light: 0x2E7D4F, dark: 0x7BC496)
        static let successSoft = dynamicNSColor(light: 0x2E7D4F, dark: 0x7BC496, alpha: 0.11, darkAlpha: 0.14)
        static let warning = dynamicNSColor(light: 0xB47B0A, dark: 0xE0B44C)
        static let warningSoft = dynamicNSColor(light: 0xB47B0A, dark: 0xE0B44C, alpha: 0.11, darkAlpha: 0.14)
        static let error = dynamicNSColor(light: 0xC9372C, dark: 0xEB6B63)
        static let errorSoft = dynamicNSColor(light: 0xC9372C, dark: 0xEB6B63, alpha: 0.10, darkAlpha: 0.14)
        static let windowBackground = dynamicNSColor(light: 0xF7F7F8, dark: 0x18181B)
        static let sidebarBackground = dynamicNSColor(light: 0xF2F2F4, dark: 0x141416)
        static let successFragment = dynamicNSColor(light: 0x2E7D4F, dark: 0x7BC496, alpha: 0.22, darkAlpha: 0.28)
        static let errorFragment = dynamicNSColor(light: 0xC9372C, dark: 0xEB6B63, alpha: 0.22, darkAlpha: 0.28)
        static let synKey = dynamicNSColor(light: 0x5C4D3C, dark: 0xD8C6B4)
        static let synString = dynamicNSColor(light: 0x2E7D4F, dark: 0x7BC496)
        static let synNumber = dynamicNSColor(light: 0x2563A8, dark: 0x6FB8E0)
        static let synBool = dynamicNSColor(light: 0x9A5B25, dark: 0xD2A06E)
        static let synPunctuation = dynamicNSColor(light: 0x71717A, dark: 0x84848F)
    }

    struct ShadowRecipe {
        let color: NSColor
        let radius: CGFloat
        let y: CGFloat
    }

    enum Shadow {
        /// Resting surfaces separate by surface luminance ladder, never shadow.
        static let panel = ShadowRecipe(color: Palette.panelShadow, radius: 1, y: 1)
        static let keycap = ShadowRecipe(color: Palette.subtleShadow, radius: 1, y: 1)
        static let paneHoverResting = ShadowRecipe(color: Palette.paneHoverShadowResting, radius: 6, y: 2)
        static let paneHoverLifted = ShadowRecipe(color: Palette.paneHoverShadowLifted, radius: 20, y: 6)
        static let card = ShadowRecipe(color: Palette.cardShadow, radius: 5, y: 2)
        /// Floating feedback surfaces (toast / floating suggestion).
        static let floating = ShadowRecipe(color: Palette.subtleShadow, radius: 8, y: 3)
        /// Modal layers (command palette).
        static let modal = ShadowRecipe(color: Palette.subtleShadow, radius: 16, y: 6)
    }

    static func categoryNSGradient(_ id: ToolCategoryID) -> NSGradient? { nil }

    enum SynNSColor {
        static let key = Palette.synKey
        static let string = Palette.synString
        static let number = Palette.synNumber
        static let bool = Palette.synBool
        static let punctuation = Palette.synPunctuation
        static let textPrimary = Palette.textPrimary
    }

    enum SelectionNSColor {
        static let fill = Palette.selectionFill
        static let rail = Palette.accent
    }

    /// AppKit token for the sidebar's permanent thin scroll knob (see
    /// `SidebarScrollIndicatorView`). Translucent ink matching the native
    /// overlay knob sampled on the sidebar surface (~50% black over beige).
    enum ScrollbarNSColor {
        static let sidebarKnob = dynamicNSColor(
            light: 0x000000,
            dark: 0xFFFFFF,
            alpha: 0.5,
            darkAlpha: 0.4
        )
    }

    static func dynamicNSColor(
        light: UInt32,
        dark: UInt32,
        alpha: CGFloat = 1,
        darkAlpha: CGFloat? = nil
    ) -> NSColor {
        NSColor(
            name: nil,
            dynamicProvider: { appearance in
                if appearance.isDarkMode {
                    return .toolHex(dark, alpha: darkAlpha ?? alpha)
                }

                return .toolHex(light, alpha: alpha)
            }
        )
    }
}

private extension NSAppearance {
    var isDarkMode: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

private extension NSColor {
    static func toolHex(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
