import AppKit
import SwiftUI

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
    /// V3 workbench aliases. The home layout has its own geometry, while its
    /// color language deliberately remains inside the established app theme.
    enum Workbench {
        static let canvas = workspaceBackground
        static let textPrimary = ToolTheme.textPrimary
        static let textSecondary = ToolTheme.textSecondary
        static let textFaint = ToolTheme.textTertiary
    }

    /// AppKit 和过渡中的 SwiftUI 页面从同一个动态颜色提供者取色。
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

    // MARK: - Accent (Claude 黏土橙)

    static let accent = Color(nsColor: Palette.accent)          // §7.1 accent · Clay（浅色压深以过 AA）
    static let accentHover = Color(nsColor: Palette.accentHover)
    static let accentSoft = Color(nsColor: Palette.accentSoft)  // §7.1 accentSoft
    static let accentBorder = Color(nsColor: Palette.accentBorder) // §7.1 accentBorder
    /// Foreground that sits *on top of* an accent fill (status mode block, brand mark).
    /// Light accent is mid-dark → white text reads; dark accent is bright → deep-brown text reads.
    static let onAccent = Color(nsColor: Palette.onAccent)        // §7.1 onAccent

    // MARK: - Surfaces (暖近黑底层级，锚定 #151517)
    //
    // Clay Warmth 层级（figure-ground）：浅色 = 暖灰底 + 白卡片；深色 = 亮度阶梯
    // （editor 最沉 < workspace < panel < utility/popover）。

    static let windowBackground = dynamicColor(light: 0xE8E4DC, dark: 0x0E0F11)     // §7.1 surfaceWindow
    static let workspaceBackground = Color(nsColor: Palette.workspaceBackground)  // previous palette
    static let sidebarBackground = dynamicColor(light: 0xEAE6DE, dark: 0x121214)    // §7.1 surfaceSidebar
    static let panelBackground = Color(nsColor: Palette.panelBackground)      // previous palette
    static let utilityBackground = Color(nsColor: Palette.utilityBackground)    // previous palette
    static let editorBackground = Color(nsColor: Palette.editorBackground)     // previous palette
    /// 顶栏 ⌘K 触发按钮的 chip 底。浅色比 `editorBackground` 深一档：统一键帽
    /// `IndexKeycap` 的白色顶面落在过浅的 chip 上会白对白糊成一团，需要约 8%
    /// 明度差才能读出 figure-ground 层次（见 `Keycap` 注释的实测锚）；深色沿用
    /// editorBackground 的近黑——亮灰键帽在近黑上已有足够分离。
    static let commandTriggerChip = Color(nsColor: Palette.commandTriggerChip)
    static let elevatedBackground = Color(nsColor: Palette.elevatedBackground)
    static let popoverBackground = Color(nsColor: Palette.popoverBackground)

    // MARK: - Text (暖白 / 次要 / 弱)

    static let textPrimary = Color(nsColor: Palette.textPrimary)     // §7.1 textPrimary · 暖白
    static let textSecondary = Color(nsColor: Palette.textSecondary)   // previous palette
    static let textTertiary = Color(nsColor: Palette.textTertiary)    // previous palette

    // MARK: - Lines & fills

    static let border = Color(nsColor: Palette.border)        // §7.1 border
    static let strongBorder = Color(nsColor: Palette.strongBorder)  // §7.1 border2
    static let hoverFill = Color(nsColor: Palette.hoverFill)   // §7.1 hover
    static let activeFill = Color(nsColor: Palette.activeFill)
    static let selectionFill = Color(nsColor: Palette.selectionFill)     // §7.1 selection
    static let selectionStroke = Color(nsColor: Palette.selectionStroke)   // §7.1 selectionBorder
    static let focusRing = Color(nsColor: Palette.focusRing)
    static let subtleShadow = Color(nsColor: Palette.subtleShadow)
    static let panelShadow = Color(nsColor: Palette.panelShadow)
    /// Persistent cards sit one step above the workspace. Keep the lift
    /// visible but restrained so cards never read as floating dialogs.
    static let cardShadow = Color(nsColor: Palette.cardShadow)
    /// Wave 2 card-lift pane hover: resting depth (prototype --pane-shadow).
    static let paneHoverShadowResting = Color(nsColor: Palette.paneHoverShadowResting)
    /// Wave 2 card-lift pane hover: lifted depth (prototype --pane-shadow-hov).
    static let paneHoverShadowLifted = Color(nsColor: Palette.paneHoverShadowLifted)

    // MARK: - Keycap（统一键帽配方 · 实心色片）
    //
    // 全 App 键帽的唯一视觉来源（`IndexKeycap`）。配方刻意归零装饰：
    // 一块比所在表面深（浅色）/亮（深色）一档的实心色片 + 干净硬边界 +
    // 近黑（浅）/暖白（深）字形，无渐变、无边线、无描边、无投影——
    // 质感全部来自色片与表面的明度差（参考实测：浅色床 #E6E6E6 落在
    // #FCFCFC 面板上，约 8% 明度差，边缘 1px 直切无任何过渡线）。

    /// 行内图标色片的静息底（Raycast 式图标底座），半透明不抢内容。
    static let chipBed = Color(nsColor: Palette.chipBed)

    enum Keycap {
        /// 键帽顶面：浅色＝纯白（brew.sh 式键帽），深色＝比表面亮两档的灰。
        static let surface = Color(nsColor: Palette.keycapSurface)
        /// 键帽侧壁（厚度）：浅色＝暖灰一档半，深色＝近黑。
        static let wall = Color(nsColor: Palette.keycapWall)
        /// onAccent 变体（实心 accent 主按钮内）：onAccent 同色系顶面。
        static let onAccentSurface = Color(nsColor: Palette.onAccentSurface)
        /// The keycap has its own surface; its glyph must contrast with that surface.
        static let onAccentForeground = Color(nsColor: Palette.onAccentForeground)
        /// onAccent 变体侧壁：accent 上再深一档。
        static let onAccentWall = Color(nsColor: Palette.onAccentWall)
    }

    // MARK: - Shadow recipes（层级语言：面板几乎无影靠色差，浮层与模态分层）

    /// A shadow recipe pairs a tint with radius/offset so every elevation
    /// level renders identically app-wide (`.toolShadow(...)`).
    struct ShadowRecipe {
        let color: Color
        let radius: CGFloat
        let y: CGFloat
    }

    enum Shadow {
        /// Resting panels: separation comes from the surface ladder, not shadow.
        static let panel = ShadowRecipe(color: panelShadow, radius: 1, y: 1)
        static let keycap = ShadowRecipe(color: subtleShadow, radius: 1, y: 1)
        /// Wave 2 card-lift pane hover depth pair (timing lives in
        /// `ToolMotion.PaneHover`): resting → lifted is the hover transition.
        /// Lift values stay restrained per review feedback.
        static let paneHoverResting = ShadowRecipe(color: paneHoverShadowResting, radius: 6, y: 2)
        static let paneHoverLifted = ShadowRecipe(color: paneHoverShadowLifted, radius: 20, y: 6)
        /// Resting content cards: a low, short lift distinct from panels and
        /// substantially quieter than floating/modal surfaces.
        static let card = ShadowRecipe(color: cardShadow, radius: 5, y: 2)
        /// Floating feedback surfaces (toast / banner / diagnostic HUD).
        static let floating = ShadowRecipe(color: subtleShadow, radius: 12, y: 6)
        /// Modal layers (command palette, large popovers) — Arc-style depth.
        static let modal = ShadowRecipe(color: subtleShadow, radius: 24, y: 12)
    }

    // MARK: - Status (红黄绿灯 / 状态)

    static let info = accent
    static let success = Color(nsColor: Palette.success)   // §7.1 statusGreen · 柔橄榄绿
    static let warning = Color(nsColor: Palette.warning)   // §7.1 statusAmber
    static let error = Color(nsColor: Palette.error)     // §7.1 statusRed
    static let successSoft = Color(nsColor: Palette.successSoft)
    static let warningSoft = Color(nsColor: Palette.warningSoft)
    static let errorSoft = Color(nsColor: Palette.errorSoft)

    // MARK: - Diff 行内片段强调(三层差异标记的片段层,比 soft 强一档)

    static let successFragment = dynamicColor(light: 0x477247, dark: 0x8FBC8F, alpha: 0.27, darkAlpha: 0.30)
    static let errorFragment = dynamicColor(light: 0xBC3029, dark: 0xE5635C, alpha: 0.25, darkAlpha: 0.30)

    // MARK: - Category identity gradients（135°，Clay 派生的低饱和暖色对）

    /// Arc Spaces 式分类身份徽章用。亮度/饱和度保持同档，仅色相微移，
    /// 与 Clay 橙和谐共处而不是各自争艳。
    static func categoryGradient(_ id: ToolCategoryID) -> LinearGradient {
        let (from, to) = Self.categoryGradientStops(id)
        return LinearGradient(
            colors: [Self.dynamicColor(light: from.0, dark: from.1),
                     Self.dynamicColor(light: to.0, dark: to.1)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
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

    // MARK: - Syntax highlight (§7.2 — 暖中性主调 + 柔蓝做唯一冷 pop)

    static let synKey = dynamicColor(light: 0x7D5F3E, dark: 0xD8C4B0)    // key：暖米
    static let synString = dynamicColor(light: 0x477247, dark: 0x8FBC8F) // string：柔橄榄绿
    static let synNumber = dynamicColor(light: 0x2563A8, dark: 0x6FB8E0) // number：柔蓝（避让橙 accent）
    static let synBool = dynamicColor(light: 0x875B2E, dark: 0xC99A6B)   // bool/null：暖棕
    static let synPunctuation = dynamicColor(light: 0x6F6961, dark: 0x827C73) // 标点：暖灰压暗

    enum SynNSColor {
        static let key = dynamicNSColor(light: 0x7D5F3E, dark: 0xD8C4B0)
        static let string = dynamicNSColor(light: 0x477247, dark: 0x8FBC8F)
        static let number = dynamicNSColor(light: 0x2563A8, dark: 0x6FB8E0)
        static let bool = dynamicNSColor(light: 0x875B2E, dark: 0xC99A6B)
        static let punctuation = dynamicNSColor(light: 0x6F6961, dark: 0x827C73)
        static let textPrimary = Palette.textPrimary
    }

    /// AppKit twin of the sidebar selection tokens for the flat navigation
    /// renderer's sliding indicator (see `SidebarSelectionIndicatorView`).
    /// Same values as `selectionFill` / `accent`; SwiftUI `Color` tokens cannot
    /// be wrapped back into appearance-tracking `NSColor` without duplicating
    /// the provider, mirroring the SynNSColor convention above.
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

    private static func dynamicColor(
        light: UInt32,
        dark: UInt32,
        alpha: CGFloat = 1,
        darkAlpha: CGFloat? = nil
    ) -> Color {
        Color(nsColor: dynamicNSColor(light: light, dark: dark, alpha: alpha, darkAlpha: darkAlpha))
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

extension View {
    /// Applies a `ToolTheme.Shadow` recipe so elevation renders identically
    /// app-wide instead of per-view radius/offset improvisation.
    func toolShadow(_ recipe: ToolTheme.ShadowRecipe) -> some View {
        shadow(color: recipe.color, radius: recipe.radius, y: recipe.y)
    }

    /// Casts a shadow from an opaque rounded shape placed *behind* the view
    /// instead of compositing the shadow out of the content itself. Panes
    /// that host native AppKit editors need this: their gutter hairlines are
    /// drawn at subpixel width inside `NSView.draw`, and a content-level
    /// shadow flattens the subtree into the shadow layer, dropping those
    /// hairlines. The backing shape is fully covered by the pane above it,
    /// so only the shadow is visible.
    func toolShadowBehind(
        _ recipe: ToolTheme.ShadowRecipe,
        cornerRadius: CGFloat
    ) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(ToolTheme.panelBackground)
                .shadow(color: recipe.color, radius: recipe.radius, y: recipe.y)
        }
    }
}
