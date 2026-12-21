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

struct IndexWorkspaceBehaviorContract: Equatable {
    let inputExpandsWithContent: Bool
    let outputScrollsInternally: Bool
    let wrapsLongTokensToAvailableWidth: Bool
    let usesNaturalHeightSurface: Bool

    static let fixedHeightInternalScroll = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: true,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    static let naturalInputPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: true,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    static let fixedHeightPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: false
    )

    static let naturalHeightPageScrolling = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: true,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: true
    )

    static let naturalHeightFixedInput = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: true,
        usesNaturalHeightSurface: true
    )

    static let imageStageControlDefaults = IndexWorkspaceBehaviorContract(
        inputExpandsWithContent: false,
        outputScrollsInternally: false,
        wrapsLongTokensToAvailableWidth: false,
        usesNaturalHeightSurface: false
    )
}

enum IndexPageLayout: Equatable {
    case fill
    case scroll
}

enum IndexPageChrome: Equatable {
    case standard
    case compactWorkspace

    var horizontalPadding: CGFloat { 30 }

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
        case .standard: return ToolMetrics.Spacing.md
        case .compactWorkspace: return ToolMetrics.Spacing.md
        }
    }

    var headerBottomPadding: CGFloat {
        switch self {
        case .standard: return ToolMetrics.Spacing.sm
        case .compactWorkspace: return ToolMetrics.Spacing.sm
        }
    }

    var headerLeadingPadding: CGFloat { 0 }
}

enum IndexPanelMetrics {
    static let headerHeight: CGFloat = 38
    static let headerHorizontalPadding: CGFloat = ToolMetrics.Spacing.panelInset
    static let contentPadding: CGFloat = ToolMetrics.Spacing.panelInset
    static var cornerRadius: CGFloat { ToolMetrics.CornerRadius.panel }
}
