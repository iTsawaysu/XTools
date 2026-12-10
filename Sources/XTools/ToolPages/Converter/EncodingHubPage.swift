import AppKit
import Combine

@MainActor
final class EncodingHubWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "text-encoding"

    static let key = ToolWorkspaceKey<EncodingHubWorkspaceModel>(toolID: toolID) { preferences in
        EncodingHubWorkspaceModel(preferences: preferences)
    }

    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.encoding.segment.v1",
        default: .base64
    )

    /// Hub 分段：rawValue 同时用作模式栏及工作区槽位标识，
    /// 顺序 Base64 | URL | ASCII/二进制 | Unicode（合并前注册表顺序）。
    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case base64
        case url
        case ascii
        case unicode

        var label: String {
            switch self {
            case .base64: return "Base64"
            case .url: return "URL"
            case .ascii: return "ASCII/二进制"
            case .unicode: return "Unicode"
            }
        }

        /// 页面副标题沿用合并前四工具的文案，随分段切换。
        var subtitle: String {
            switch self {
            case .base64: return "在纯文本与 Base64 之间互转，支持 UTF-8。"
            case .url: return "对路径片段、查询参数值等 URL 组件进行百分号编码与解码。"
            case .ascii: return "文本与 ASCII 码、二进制串之间互转。"
            case .unicode: return "文本与 Unicode 转义序列互转。"
            }
        }
    }

    /// 当前分段；切换即写入偏好，重启后回到上次使用的分段（全新用户默认 Base64）。
    @Published var segment: Segment {
        didSet {
            guard segment != oldValue else { return }
            preferences.set(segment, for: Self.segmentPreference)
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        segment = preferences.value(for: Self.segmentPreference)
    }
}

final class EncodingHubPageController: ToolHubPageController<EncodingHubWorkspaceModel.Segment> {
    private let repository: ToolWorkspaceRepository

    init(repository: ToolWorkspaceRepository) {
        self.repository = repository
        let workspace = repository.model(for: EncodingHubWorkspaceModel.key)
        super.init(title: "文本编码", toolID: EncodingHubWorkspaceModel.toolID, semantic: .copyTransformWorkspace,
                   selection: workspace.$segment, select: { workspace.segment = $0 })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeContent(for segment: EncodingHubWorkspaceModel.Segment) -> ToolHubContent {
        let configuration = switch segment {
        case .base64: IndexBase64StringSegment.configuration
        case .url: IndexURLCoderSegment.configuration
        case .ascii: IndexASCIIBinarySegment.configuration
        case .unicode: IndexUnicodeSegment.configuration
        }
        return EncodingSegmentContent(owner: self, configuration: configuration,
                                      workspace: repository.model(for: configuration.workspaceKey))
    }
}
