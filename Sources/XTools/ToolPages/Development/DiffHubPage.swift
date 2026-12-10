import AppKit
import Combine

@MainActor
final class DiffHubWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "diff"

    static let key = ToolWorkspaceKey<DiffHubWorkspaceModel>(toolID: toolID) { preferences in
        DiffHubWorkspaceModel(preferences: preferences)
    }

    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.diff.segment.v1",
        default: .json
    )

    /// Hub 分段：rawValue 即 IndexSegmentedControl 的 item id，
    /// 顺序 JSON | 文本（用户原始表述顺序，亦为合并前注册表顺序）。
    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case json
        case text

        var label: String {
            switch self {
            case .json: return "JSON"
            case .text: return "文本"
            }
        }

        /// 页面副标题沿用合并前两工具的文案，随分段切换。
        var subtitle: String {
            switch self {
            case .json: return "对比两段 JSON，以左右对齐视图显示差异。"
            case .text: return "逐行对比两段文本的差异。"
            }
        }
    }

    /// 当前分段；切换即写入偏好，重启后回到上次使用的分段（全新用户默认 JSON）。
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

/// 两个分段持有独立的草稿，重访时按需重建已被回收的结果。
final class DiffHubPageController: ToolHubPageController<DiffHubWorkspaceModel.Segment> {
    private let repository: ToolWorkspaceRepository

    init(repository: ToolWorkspaceRepository) {
        self.repository = repository
        let model = repository.model(for: DiffHubWorkspaceModel.key)
        super.init(title: "对比", toolID: DiffHubWorkspaceModel.toolID, semantic: .editableDiffWorkspace,
                   selection: model.$segment, select: { model.segment = $0 })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeContent(for segment: DiffHubWorkspaceModel.Segment) -> ToolHubContent {
        let key = segment == .json ? IndexJSONDiffSegment.key : IndexTextDiffSegment.key
        return IndexEditableDiffWorkspace(owner: self, workspace: repository.model(for: key))
    }
}
