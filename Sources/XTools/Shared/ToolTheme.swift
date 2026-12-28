import AppKit

enum ToolTheme {
    enum Palette {
        // Warm-neutral luminance ladder (Awwwards craft × Apple native restraint)
        static let windowBackground = dynamicNSColor(light: 0xF9F9FA, dark: 0x111113)
        static let sidebarBackground = dynamicNSColor(light: 0xF1F2F4, dark: 0x0E0E11)
        static let workspaceBackground = dynamicNSColor(light: 0xF9F9FA, dark: 0x111113)
        static let panelBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x18181B)
        static let elevatedBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x222227)
        static let popoverBackground = dynamicNSColor(light: 0xFFFFFF, dark: 0x1E1E23)
        static let editorBackground = dynamicNSColor(light: 0xF3F4F6, dark: 0x0D0D0F)
        static let utilityBackground = dynamicNSColor(light: 0xEAECEF, dark: 0x222228)
        static let segmentedTray = dynamicNSColor(light: 0xEAECEF, dark: 0x151519)
        static let commandTriggerChip = dynamicNSColor(light: 0xECEEF1, dark: 0x202026)

        // Accent: Terracotta (AA+ contrast in both Light and Dark)
        static let accent = dynamicNSColor(light: 0xC4532B, dark: 0xE88562)
        static let accentHover = dynamicNSColor(light: 0xAD4520, dark: 0xF09676)
        static let accentPressed = dynamicNSColor(light: 0x933818, dark: 0xD2704D)
        static let accentSoft = dynamicNSColor(light: 0xC4532B, dark: 0xE88562, alpha: 0.11, darkAlpha: 0.16)
        static let accentBorder = dynamicNSColor(light: 0xC4532B, dark: 0xE88562, alpha: 0.34, darkAlpha: 0.40)
        static let onAccent = dynamicNSColor(light: 0xFFFFFF, dark: 0x121215)
        static let onAccentSurface = dynamicNSColor(light: 0xFFFFFF, dark: 0x121215, alpha: 0.86, darkAlpha: 0.14)
        static let onAccentForeground = dynamicNSColor(light: 0x5C1D08, dark: 0x121215)
        static let onAccentWall = dynamicNSColor(light: 0x5C1D08, dark: 0x121215, alpha: 0.18, darkAlpha: 0.22)

        // High-contrast disabled CTA surfaces (fixes dark-on-muddy-brown contrast bug)
        static let disabledPrimaryFill = dynamicNSColor(light: 0xE5E7EB, dark: 0x2A2A31)
        static let disabledPrimaryInk = dynamicNSColor(light: 0x71717A, dark: 0x8E8E98)

        // Typography hierarchy
        static let textPrimary = dynamicNSColor(light: 0x141417, dark: 0xF4F4F6)
        static let textSecondary = dynamicNSColor(light: 0x52525B, dark: 0xA1A1AA)
        static let textTertiary = dynamicNSColor(light: 0x85858F, dark: 0x71717A)

        // Optical 0.5pt hairlines & interactive fills
        static let border = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08, darkAlpha: 0.09)
        static let strongBorder = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.14, darkAlpha: 0.15)
        static let hoverFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.045, darkAlpha: 0.06)
        static let activeFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.085, darkAlpha: 0.11)
        static let selectionFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.065, darkAlpha: 0.095)
        static let selectionStroke = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.12, darkAlpha: 0.16)
        static let focusRing = dynamicNSColor(light: 0xC4532B, dark: 0xE37A55, alpha: 0.45, darkAlpha: 0.58)
        static let chipBed = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.06, darkAlpha: 0.10)
        static let keycapWall = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08, darkAlpha: 0.11)
        static let keycapSurface = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.06, darkAlpha: 0.10)
        static let subtleShadow = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.12, darkAlpha: 0.42)
        static let scrim = dynamicNSColor(light: 0x09090B, dark: 0x000000, alpha: 0.20, darkAlpha: 0.52)

        // Semantic status colors
        static let success = dynamicNSColor(light: 0x267A4B, dark: 0x6FD196)
        static let successSoft = dynamicNSColor(light: 0x267A4B, dark: 0x6FD196, alpha: 0.11, darkAlpha: 0.15)
        static let warning = dynamicNSColor(light: 0xB07309, dark: 0xE5BA54)
        static let warningSoft = dynamicNSColor(light: 0xB07309, dark: 0xE5BA54, alpha: 0.11, darkAlpha: 0.15)
        static let error = dynamicNSColor(light: 0xC6352A, dark: 0xF06D65)
        static let errorSoft = dynamicNSColor(light: 0xC6352A, dark: 0xF06D65, alpha: 0.10, darkAlpha: 0.15)
        static let successFragment = dynamicNSColor(light: 0x267A4B, dark: 0x6FD196, alpha: 0.22, darkAlpha: 0.28)
        static let errorFragment = dynamicNSColor(light: 0xC6352A, dark: 0xF06D65, alpha: 0.22, darkAlpha: 0.28)

        // Syntax highlighting
        static let synKey = dynamicNSColor(light: 0x5C4A38, dark: 0xDECBB8)
        static let synString = dynamicNSColor(light: 0x267A4B, dark: 0x77CF9A)
        static let synNumber = dynamicNSColor(light: 0x2260A8, dark: 0x72BCE6)
        static let synBool = dynamicNSColor(light: 0x9C5921, dark: 0xDAA672)
        static let synPunctuation = dynamicNSColor(light: 0x71717A, dark: 0x868692)
    }

    struct ShadowRecipe {
        let color: NSColor
        let radius: CGFloat
        let y: CGFloat
    }

    enum Shadow {
        static let keycap = ShadowRecipe(color: Palette.subtleShadow, radius: 1, y: 1)
        static let floating = ShadowRecipe(color: Palette.subtleShadow, radius: 10, y: 4)
        static let modal = ShadowRecipe(color: Palette.subtleShadow, radius: 22, y: 8)
    }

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

    enum ScrollbarNSColor {
        static let sidebarKnob = dynamicNSColor(
            light: 0x000000,
            dark: 0xFFFFFF,
            alpha: 0.35,
            darkAlpha: 0.32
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
