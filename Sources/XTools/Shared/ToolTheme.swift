import AppKit

/// Single source of truth for the app's visual language.
///
/// Palette = **Clay Terminal** — the Ink Terminal Pro layout (see `SPEC.md` §7)
/// re-skinned onto Anthropic / Claude's warm clay-orange brand accent. Dark is
/// the reference; the dark surface ladder is anchored on the user-chosen
/// `#151517` workspace tone (warmer + lighter than the old near-black). Light is
/// derived by intent into a matching warm-neutral set, not a naive invert, and
/// is verified in-app.
///
/// Existing semantic token *names* are kept so all 33 tools restyle by value;
/// SPEC §7.1's suggested names are noted in comments for cross-reference.
enum ToolTheme {
    enum Palette {
        static let chipBed = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.07, darkAlpha: 0.10)
        static let subtleShadow = dynamicNSColor(light: 0x1A140E, dark: 0x000000, alpha: 0.18, darkAlpha: 0.55)
        static let popoverBackground = dynamicNSColor(light: 0xFDFCFA, dark: 0x242429)
        static let elevatedBackground = dynamicNSColor(light: 0xFDFCFA, dark: 0x242429)
        static let onAccent = dynamicNSColor(light: 0xFFF8F2, dark: 0x1A0F0A)
        static let accentBorder = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.34, darkAlpha: 0.36)
        static let keycapWall = dynamicNSColor(light: 0xC7C0B4, dark: 0x101014)
        static let keycapSurface = dynamicNSColor(light: 0xFFFFFF, dark: 0x54545C)
        static let commandTriggerChip = dynamicNSColor(light: 0xEAE6DE, dark: 0x0F0F11)
        static let cardShadow = dynamicNSColor(light: 0x1A140E, dark: 0x000000, alpha: 0.075, darkAlpha: 0.38)
        static let onAccentSurface = dynamicNSColor(light: 0xFFF8F2, dark: 0x2A1D15, alpha: 0.95, darkAlpha: 0.95)
        static let onAccentForeground = dynamicNSColor(light: 0x1A0F0A, dark: 0xFFF8F2)
        static let onAccentWall = dynamicNSColor(light: 0x1A0F0A, dark: 0x0A0605, alpha: 0.35, darkAlpha: 0.45)
        static let paneHoverShadowResting = dynamicNSColor(light: 0x1A140E, dark: 0x000000, alpha: 0.05, darkAlpha: 0.18)
        static let paneHoverShadowLifted = dynamicNSColor(light: 0x1A140E, dark: 0x000000, alpha: 0.12, darkAlpha: 0.34)
        static let panelShadow = dynamicNSColor(light: 0x1A140E, dark: 0x000000, alpha: 0.05, darkAlpha: 0.32)
        static let accent = dynamicNSColor(light: 0xB4532F, dark: 0xD97757)
        static let accentHover = dynamicNSColor(light: 0x9E4628, dark: 0xE38A6D)
        static let accentSoft = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.10, darkAlpha: 0.12)
        static let textPrimary = dynamicNSColor(light: 0x2A2520, dark: 0xE4E2DC)
        static let textSecondary = dynamicNSColor(light: 0x6B645C, dark: 0x928C84)
        static let textTertiary = dynamicNSColor(light: 0x7A736A, dark: 0x7E7870)
        static let editorBackground = dynamicNSColor(light: 0xF5F2EC, dark: 0x0F0F11)
        static let workspaceBackground = dynamicNSColor(light: 0xF4F1EB, dark: 0x151517)
        static let panelBackground = dynamicNSColor(light: 0xFDFCFA, dark: 0x1E1E22)
        static let utilityBackground = dynamicNSColor(light: 0xF5F2EC, dark: 0x242429)
        static let selectionFill = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.10, darkAlpha: 0.12)
        static let selectionStroke = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.22, darkAlpha: 0.30)
        static let border = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08, darkAlpha: 0.07)
        static let strongBorder = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.13, darkAlpha: 0.11)
        static let hoverFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.045, darkAlpha: 0.045)
        static let focusRing = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.30, darkAlpha: 0.50)
        static let activeFill = dynamicNSColor(light: 0x000000, dark: 0xFFFFFF, alpha: 0.07, darkAlpha: 0.07)
        static let success = dynamicNSColor(light: 0x477247, dark: 0x8FBC8F)
        static let successSoft = dynamicNSColor(light: 0x477247, dark: 0x8FBC8F, alpha: 0.12, darkAlpha: 0.14)
        static let warning = dynamicNSColor(light: 0xB58105, dark: 0xD8B156)
        static let warningSoft = dynamicNSColor(light: 0xB58105, dark: 0xD8B156, alpha: 0.11, darkAlpha: 0.13)
        static let error = dynamicNSColor(light: 0xBC3029, dark: 0xE5635C)
        static let errorSoft = dynamicNSColor(light: 0xBC3029, dark: 0xE5635C, alpha: 0.11, darkAlpha: 0.13)
        static let windowBackground = dynamicNSColor(light: 0xE8E4DC, dark: 0x0E0F11)     // §7.1 surfaceWindow
        static let sidebarBackground = dynamicNSColor(light: 0xEAE6DE, dark: 0x121214)    // §7.1 surfaceSidebar
        static let successFragment = dynamicNSColor(light: 0x477247, dark: 0x8FBC8F, alpha: 0.27, darkAlpha: 0.30)
        static let errorFragment = dynamicNSColor(light: 0xBC3029, dark: 0xE5635C, alpha: 0.25, darkAlpha: 0.30)
        static let synKey = dynamicNSColor(light: 0x7D5F3E, dark: 0xD8C4B0)    // key：暖米
        static let synString = dynamicNSColor(light: 0x477247, dark: 0x8FBC8F) // string：柔橄榄绿
        static let synNumber = dynamicNSColor(light: 0x2563A8, dark: 0x6FB8E0) // number：柔蓝（避让橙 accent）
        static let synBool = dynamicNSColor(light: 0x875B2E, dark: 0xC99A6B)   // bool/null：暖棕
        static let synPunctuation = dynamicNSColor(light: 0x6F6961, dark: 0x827C73) // 标点：暖灰压暗
    }

    struct ShadowRecipe {
        let color: NSColor
        let radius: CGFloat
        let y: CGFloat
    }

    enum Shadow {
        /// Resting panels: separation comes from the surface ladder, not shadow.
        static let panel = ShadowRecipe(color: Palette.panelShadow, radius: 1, y: 1)
        static let keycap = ShadowRecipe(color: Palette.subtleShadow, radius: 1, y: 1)
        /// Wave 2 card-lift pane hover depth pair (timing lives in
        /// `ToolMotion.PaneHover`): resting → lifted is the hover transition.
        /// Lift values stay restrained per review feedback.
        static let paneHoverResting = ShadowRecipe(color: Palette.paneHoverShadowResting, radius: 6, y: 2)
        static let paneHoverLifted = ShadowRecipe(color: Palette.paneHoverShadowLifted, radius: 20, y: 6)
        /// Resting content cards: a low, short lift distinct from panels and
        /// substantially quieter than floating/modal surfaces.
        static let card = ShadowRecipe(color: Palette.cardShadow, radius: 5, y: 2)
        /// Floating feedback surfaces (toast / banner / diagnostic HUD).
        static let floating = ShadowRecipe(color: Palette.subtleShadow, radius: 12, y: 6)
        /// Modal layers (command palette, large popovers) — Arc-style depth.
        static let modal = ShadowRecipe(color: Palette.subtleShadow, radius: 24, y: 12)
    }

    static func categoryNSGradient(_ id: ToolCategoryID) -> NSGradient? {
        let (from, to) = categoryGradientStops(id)
        return NSGradient(starting: dynamicNSColor(light: from.0, dark: from.1),
                          ending: dynamicNSColor(light: to.0, dark: to.1))
    }

    private static func categoryGradientStops(_ id: ToolCategoryID) -> ((UInt32, UInt32), (UInt32, UInt32)) {
        switch id.rawValue {
        case "converter": return ((0xD97757, 0xE0875F), (0xE0A15E, 0xE7B268))   // 橙→金
        case "crypto": return ((0xD97757, 0xE0875F), (0xC96E8E, 0xD0819B))     // 橙→玫瑰
        case "development": return ((0xD97757, 0xE0875F), (0x9E6B4F, 0xA97B5C)) // 橙→赭
        case "web": return ((0xD97757, 0xE0875F), (0x8FA3B8, 0x9BB0C3))        // 橙→雾蓝
        case "text": return ((0xD97757, 0xE0875F), (0xC9B08A, 0xD2BC9A))       // 橙→砂
        case "image": return ((0xD97757, 0xE0875F), (0xA87BA0, 0xB489AC))      // 橙→藕紫
        case "time": return ((0xD97757, 0xE0875F), (0x7FA5A0, 0x8DB2AD))       // 橙→青瓷
        case "utility": return ((0xD97757, 0xE0875F), (0xA3B08A, 0xAFBC96))    // 橙→苔绿
        default: return ((0xD97757, 0xE0875F), (0x9A938A, 0xA6A097))           // 橙→暖灰
        }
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
        static let fill = dynamicNSColor(light: 0xB4532F, dark: 0xD97757, alpha: 0.10, darkAlpha: 0.12)
        static let rail = dynamicNSColor(light: 0xB4532F, dark: 0xD97757)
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
