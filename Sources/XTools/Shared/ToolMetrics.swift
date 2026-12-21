import Foundation

enum ToolMetrics {
    enum Workbench {
        static let mainMaxWidth: CGFloat = 980
        static let horizontalInset: CGFloat = 30
        static let topInset: CGFloat = 26
        static let sectionGap: CGFloat = 16
        static let searchHeroHeight: CGFloat = 48
        static let toolCardIconBox: CGFloat = 30
        static let toolCardHeight: CGFloat = 54
        static let categoryChipHeight: CGFloat = 36
        static let panelMinHeight: CGFloat = 176
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let base: CGFloat = 16
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let page: CGFloat = 32

        static let panelInset: CGFloat = 16
        static let panelSection: CGFloat = 12
    }

    enum CornerRadius {
        static let panel: CGFloat = 10
        static let control: CGFloat = 8
        static let field: CGFloat = 8
        static let card: CGFloat = 12
        static let modal: CGFloat = 12
        static let keycap: CGFloat = 4
        static let nestedControl: CGFloat = 6
    }

    enum BorderWidth {
        static let hairline: CGFloat = 0.5
        static let selection: CGFloat = 1
        static let focus: CGFloat = 1.5
    }

    enum IconSize {
        static let micro: CGFloat = 10
        static let small: CGFloat = 12
        static let medium: CGFloat = 13
        static let large: CGFloat = 15
        static let tool: CGFloat = 16
        static let display: CGFloat = 22
    }

    enum ControlHeight {
        static let icon24: CGFloat = 24
        static let compact28: CGFloat = 28
        static let field38: CGFloat = 38
        static let bar44: CGFloat = 44
        static let cta32: CGFloat = 32
    }

    enum Breakpoint {
        static let pairCollapseFormatter: CGFloat = 860
        static let pairCollapseImageTools: CGFloat = 660
    }

    enum Animation {
        static let fast: TimeInterval = ToolMotion.Duration.micro
        static let base: TimeInterval = ToolMotion.Duration.quick
    }
}
