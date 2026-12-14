import Foundation

enum IndexWorkspaceSemantic: Equatable {
    case unmigratedPageDefault
    case structuredOutputReading
    case structuredEditorTransform
    case copyTransformWorkspace
    case securityTransformWorkspace
    case fixedInputWorkspace
    case longTextNaturalInput
    case boundedLongTextInput
    case longSingleLineWrapping
    case naturalHeightShortResultPanel
    case imagePreviewStage
    case liveImagePreviewStage
    case queryListWorkspace
    case base64FileWorkspace
    case editableDiffWorkspace
    case regexResultWorkspace

    var resolvedWorkspace: IndexWorkspaceResolution {
        IndexWorkspaceResolution(
            behavior: behavior,
            pageShell: pageShell,
            textArea: IndexWorkspaceTextAreaContract(
                expandsWithContent: behavior.inputExpandsWithContent,
                renderingMode: textAreaRenderingMode
            )
        )
    }

    var behavior: IndexWorkspaceBehaviorContract {
        switch self {
        case .unmigratedPageDefault,
             .structuredEditorTransform,
             .copyTransformWorkspace,
             .securityTransformWorkspace,
             .longSingleLineWrapping,
             .queryListWorkspace:
            return .fixedHeightInternalScroll
        case .structuredOutputReading, .editableDiffWorkspace:
            return .naturalInputPageScrolling
        case .fixedInputWorkspace, .base64FileWorkspace:
            return .fixedHeightPageScrolling
        case .longTextNaturalInput:
            return .naturalHeightPageScrolling
        case .regexResultWorkspace:
            return .fixedHeightInternalScroll
        case .boundedLongTextInput, .naturalHeightShortResultPanel:
            return .naturalHeightFixedInput
        case .imagePreviewStage, .liveImagePreviewStage:
            return .imageStageControlDefaults
        }
    }

    private var pageShell: IndexWorkspacePageShell {
        switch self {
        case .unmigratedPageDefault:
            return .init(layout: .fill, chrome: .standard)
        case .structuredOutputReading:
            return .init(layout: .scroll, chrome: .standard)
        case .structuredEditorTransform:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .copyTransformWorkspace:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .securityTransformWorkspace:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .fixedInputWorkspace:
            return .init(layout: .fill, chrome: .standard)
        case .longTextNaturalInput:
            return .init(layout: .scroll, chrome: .standard)
        case .boundedLongTextInput:
            return .init(layout: .scroll, chrome: .standard)
        case .longSingleLineWrapping:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .naturalHeightShortResultPanel:
            return .init(layout: .scroll, chrome: .standard)
        case .imagePreviewStage:
            return .init(layout: .scroll, chrome: .standard)
        case .liveImagePreviewStage:
            return .init(layout: .fill, chrome: .standard)
        case .queryListWorkspace:
            return .init(layout: .fill, chrome: .standard)
        case .base64FileWorkspace:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .editableDiffWorkspace:
            return .init(layout: .fill, chrome: .compactWorkspace)
        case .regexResultWorkspace:
            return .init(layout: .fill, chrome: .compactWorkspace)
        }
    }

    private var textAreaRenderingMode: IndexTextAreaRenderingMode {
        switch self {
        case .boundedLongTextInput, .base64FileWorkspace:
            return .textKit2Viewport
        default:
            return .measuredContent
        }
    }
}

struct IndexWorkspaceResolution: Equatable {
    let behavior: IndexWorkspaceBehaviorContract
    let pageShell: IndexWorkspacePageShell
    let textArea: IndexWorkspaceTextAreaContract
}

struct IndexWorkspacePageShell: Equatable {
    let layout: IndexPageLayout
    let chrome: IndexPageChrome
}

struct IndexWorkspaceTextAreaContract: Equatable {
    let expandsWithContent: Bool
    let renderingMode: IndexTextAreaRenderingMode
}

/// 工作区行为契约：只保留生产实际读取的布尔维度（滚动归属由
/// pageShell 与 outputScrollsInternally 的组合表达，滚动/安全两维
/// 枚举从未被消费，已随坍缩删除）。
struct IndexWorkspaceBehaviorContract: Equatable {
    /// 输入随内容自然增高（否则固定高度）。
    let inputExpandsWithContent: Bool
    /// 输出面在自身内部滚动（否则交给页面级滚动）。
    let outputScrollsInternally: Bool
    /// 超长 token 按可用宽度逐字符换行（否则保留控件默认）。
    let wrapsLongTokensToAvailableWidth: Bool
    /// 结果面板按内容自然高度呈现（否则填充可用空间）。
    let usesNaturalHeightSurface: Bool

    /// 固定双栏工作台（结构化格式化 / 转换 / 查询族）：输入固定、
    /// 输出内部滚动、逐字符换行、不追求自然高度。
    static let fixedHeightInternalScroll = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: true,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    /// 自然输入 + 页面级滚动的阅读型工作台（结构化阅读 / 可编辑对比）。
    static let naturalInputPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: true,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    /// 固定输入、输出交给页面滚动的工作区（固定输入 / Base64 文件）。
    /// Wide mode fills residual IndexPage height (min 398pt); stacked mode
    /// keeps outer scroll.
    static let fixedHeightPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    /// 自然高度 + 页面滚动的长文本输入工作区（长文本）。
    static let naturalHeightPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: true,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: true
    )

    /// 固定输入、结果面板自然高度的短结果工作区（有界长输入 / 短结果面板）。
    static let naturalHeightFixedInput = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: true
    )

    /// 图片舞台：交给控件自身的默认行为（不内部滚动、不强制换行）。
    static let imageStageControlDefaults = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: false,
        usesNaturalHeightSurface: false
    )
}

/// 工具页的布局范式及布局安全护栏。
///
/// ## 默认值安全规则
/// 默认值 `fill` 确保未点名页面不会被自动迁移到外层滚动模型。
///
/// ## 布局安全合同
/// 受保护：固定输入工作区、复制型转换工作区、查询列表工作区。
/// 不通过 spacer、空白占位、额外容器或整体下移制造外层滚动效果。
enum IndexPageLayout: Equatable {
    /// 固定铺满视口、整页不滚动。默认值。未点名页面不会被自动迁移。
    case fill
    /// 由外层 ScrollView 承载整页滚动。须显式选择。
    case scroll
}

enum IndexPageChrome: Equatable {
    case standard
    case compactWorkspace

    var horizontalPadding: CGFloat { 30 }

    /// Space between the native unified toolbar bottom and the page title.
    /// Asymmetric from bottom padding so identity sits tighter under chrome
    /// without pinching the workbench against the window edge.
    var topPadding: CGFloat {
        switch self {
        case .standard: return 6
        case .compactWorkspace: return 5
        }
    }

    var bottomPadding: CGFloat {
        switch self {
        case .standard: return ToolMetrics.Spacing.panelSection
        case .compactWorkspace: return 8
        }
    }

    var sectionSpacing: CGFloat {
        switch self {
        case .standard: return 10
        case .compactWorkspace: return 9
        }
    }

    var headerBottomPadding: CGFloat {
        switch self {
        case .standard: return 5
        case .compactWorkspace: return 4
        }
    }

    /// Small identity rail keeps the page title anchored without adding a
    /// second toolbar or competing with the native window chrome.
    var headerLeadingPadding: CGFloat { ToolMetrics.Spacing.sm - 2 }
    var headerRailWidth: CGFloat { ToolMetrics.Spacing.xs / 2 }
}

enum IndexPanelMetrics {
    static let headerHeight: CGFloat = 38
    static let headerHorizontalPadding: CGFloat = ToolMetrics.Spacing.panelInset
    static let contentPadding: CGFloat = ToolMetrics.Spacing.panelInset
    static var cornerRadius: CGFloat { ToolMetrics.CornerRadius.panel }
}
