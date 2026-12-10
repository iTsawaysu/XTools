import AppKit

/// Single source of truth for recurring tool-page typography.
///
/// macOS tool pages use one stable native point-size hierarchy. Centralized
/// semantic tokens keep page, panel, body, control, editor, and display text
/// consistent without a second app-level scaling system.
enum ToolTypography {
    enum AppKitMirror {
        static var bodyLarge: NSFont { bodyLarge(weight: .regular) }
        static func bodyLarge(weight: NSFont.Weight) -> NSFont { .systemFont(ofSize: 13, weight: weight) }
        static var brandMark: NSFont { .monospacedSystemFont(ofSize: 13, weight: .semibold) }
        static var groupHeader: NSFont { .systemFont(ofSize: 12, weight: .semibold) }
        static var bodyPlain: NSFont { body }
        static var monoLabel: NSFont { .monospacedSystemFont(ofSize: 12, weight: .regular) }
        static var monoCaption: NSFont { .monospacedSystemFont(ofSize: 11, weight: .regular) }
        static var micro: NSFont { .systemFont(ofSize: 10, weight: .medium) }
        static var valueMedium: NSFont { .monospacedSystemFont(ofSize: 18, weight: .regular) }
        static var heroValue: NSFont { heroValue(rounded: false) }
        static func heroValue(rounded: Bool) -> NSFont {
            guard rounded else { return .monospacedSystemFont(ofSize: 30, weight: .semibold) }
            return roundedValue(size: 30)
        }
        static var giantValueRounded: NSFont { roundedValue(size: 46) }
        private static func roundedValue(size: CGFloat) -> NSFont {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
        }
        static var sectionHeader: NSFont { .systemFont(ofSize: 15, weight: .semibold) }
        static var label: NSFont { .systemFont(ofSize: 12, weight: .medium) }
        static var sectionTitle: NSFont { .systemFont(ofSize: 14, weight: .semibold) }
        static var codeBody: NSFont { .monospacedSystemFont(ofSize: 12.5, weight: .regular) }
        static var keycap: NSFont { .monospacedSystemFont(ofSize: 10.5, weight: .medium) }
        static var pageTitle: NSFont { NSFont.systemFont(ofSize: 18, weight: .semibold) }
        static var body: NSFont { NSFont.systemFont(ofSize: 12.5) }
        static var compactBody: NSFont { NSFont.systemFont(ofSize: 12) }
        static var buttonSmall: NSFont { NSFont.systemFont(ofSize: 11, weight: .medium) }
        static var statValue: NSFont { NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold) }
        static var monoValueSmall: NSFont { NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold) }
        static var monoValueMedium: NSFont { NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold) }
        static func bodyMedium() -> NSFont { .systemFont(ofSize: 12.5, weight: .medium) }
        static func caption() -> NSFont { .systemFont(ofSize: 11) }
    }
}
