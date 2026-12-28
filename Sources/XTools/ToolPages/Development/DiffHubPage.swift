import AppKit

@MainActor
final class DiffHubWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "diff"

    static let key = ToolWorkspaceKey<DiffHubWorkspaceModel>(toolID: toolID) { preferences in
        DiffHubWorkspaceModel(preferences: preferences)
    }

    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.diff.segment.v1",
        default: .json
    )

    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case json
        case text

        var label: String {
            switch self {
            case .json: return "JSON"
            case .text: return "文本"
            }
        }

        var subtitle: String {
            switch self {
            case .json: return "对比两段 JSON，以左右对齐视图显示差异。"
            case .text: return "逐行对比两段文本的差异。"
            }
        }
    }

    @ObservedState var segment: Segment {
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
