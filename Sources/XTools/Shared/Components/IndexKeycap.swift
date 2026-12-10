import AppKit
import SwiftUI

@MainActor
enum AppKitKeycap {
    static func draw(_ label: String, in key: NSRect, onAccent: Bool = false) {
        let radius = ToolMetrics.CornerRadius.keycap
        (onAccent ? ToolPalette.onAccentWall : ToolPalette.keycapWall).setFill()
        NSBezierPath(roundedRect: key, xRadius: radius, yRadius: radius).fill()
        (onAccent ? ToolPalette.onAccentSurface : ToolPalette.keycapSurface).setFill()
        let surface = key.insetBy(dx: 0, dy: 0.75).offsetBy(dx: 0, dy: -0.75)
        NSBezierPath(roundedRect: surface, xRadius: radius, yRadius: radius).fill()
        let text = spacedLabel(label) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.keycap, .foregroundColor: (onAccent ? ToolPalette.onAccentForeground : ToolPalette.textPrimary)]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2 - 1), withAttributes: attributes)
    }

    static func spacedLabel(_ label: String) -> String {
        label.map(String.init).joined(separator: "\u{2009}")
    }
}

// MARK: - IndexKeycap
//
// 全 App 统一键帽（brew.sh 式立体键帽）：白色顶面 + 底部露出的深一档侧壁
// 形成真实键帽的厚度，顶面一层极淡受光高光，配 1pt 落影。深色模式同构
// （亮灰顶面 + 近黑侧壁）。所有快捷键提示——顶栏 ⌘K、命令面板提示条、
// 侧栏 ⌘0、页内主按钮 hint——必须走本组件，禁止各处自建键帽底盒（源码
// 契约 `keycapsMustRenderThroughTheUnifiedComponent` 防回潮）。

struct IndexKeycap: View {
    enum Variant {
        /// 中性表面（顶栏 / 命令面板 / 侧栏）。
        case standard
        /// 实心 accent 主按钮内：onAccent 同色系键帽。
        case onAccent
    }

    /// 键帽厚度（底部露出的侧壁高度）。
    private static let wallThickness: CGFloat = 1.5

    let label: String
    var variant: Variant = .standard

    @Environment(\.colorScheme) private var colorScheme

    private var surface: Color {
        variant == .standard
            ? ToolTheme.Keycap.surface
            : ToolTheme.Keycap.onAccentSurface
    }

    private var wall: Color {
        variant == .standard
            ? ToolTheme.Keycap.wall
            : ToolTheme.Keycap.onAccentWall
    }

    /// 顶面受光高光强度：浅色明显、深色几乎不可见。
    private var sheenOpacity: Double {
        colorScheme == .light ? 0.5 : 0.08
    }

    /// 双字符快捷键插入细空格，让 `⌘↩`/`⌘K` 不再挤在一起；
    /// 单字符键帽保持原样。字面仍走系统字体，避免 SF Symbol 比例失衡。
    private var spacedLabel: String {
        AppKitKeycap.spacedLabel(label)
    }

    var body: some View {
        Text(spacedLabel)
            .font(ToolTypography.keycap)
            .tracking(0.3)
            .foregroundStyle(
                variant == .standard
                    ? ToolTheme.textPrimary
                    : ToolTheme.Keycap.onAccentForeground
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(keycap)
            .toolShadow(ToolTheme.Shadow.keycap)
    }

    /// 立体键帽：侧壁全尺寸垫底，顶面短一截厚度、对齐顶部——底带即侧壁。
    private var keycap: some View {
        let shape = RoundedRectangle(
            cornerRadius: ToolMetrics.CornerRadius.keycap,
            style: .continuous
        )
        return ZStack(alignment: .top) {
            shape.fill(wall)
            shape
                .fill(surface)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [.white.opacity(sheenOpacity), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(shape)
                }
                .padding(.bottom, Self.wallThickness)
        }
    }
}
