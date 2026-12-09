enum SidebarTogglePresentation: Equatable {
    case show
    case hide

    var title: String {
        switch self {
        case .show:
            return "显示侧边栏"
        case .hide:
            return "隐藏侧边栏"
        }
    }

    var help: String {
        "\(title)（⌘B）"
    }

    static let accessibilityHint = "键盘快捷键 Command-B"
}
