import AppKit
import Combine

@MainActor
final class FormatterHubWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "formatter"

    static let key = ToolWorkspaceKey<FormatterHubWorkspaceModel>(toolID: toolID) { preferences in
        FormatterHubWorkspaceModel(preferences: preferences)
    }

    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.formatter.segment.v1",
        default: .json
    )

    /// Hub 分段：rawValue 即 IndexSegmentedControl 的 item id，
    /// 顺序 JSON | XML | YAML | SQL（用户原始表述顺序）。
    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case json
        case xml
        case yaml
        case sql

        var label: String {
            switch self {
            case .json: return "JSON"
            case .xml: return "XML"
            case .yaml: return "YAML"
            case .sql: return "SQL"
            }
        }

        /// 页面副标题沿用合并前各工具的文案，随分段切换。
        var subtitle: String {
            switch self {
            case .json: return "格式化、压缩和验证 JSON，支持自定义选项。"
            case .xml: return "格式化与压缩 XML，支持 2/4 空格缩进与 Minify。"
            case .yaml: return "规整 YAML 空白与键值间距，支持 Key 排序。"
            case .sql: return "格式化与压缩 SQL，支持关键字大小写和缩进选项。"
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

final class FormatterHubPageController: ToolHubPageController<FormatterHubWorkspaceModel.Segment> {
    private let repository: ToolWorkspaceRepository

    init(repository: ToolWorkspaceRepository) {
        self.repository = repository
        let workspace = repository.model(for: FormatterHubWorkspaceModel.key)
        super.init(title: "格式化", toolID: FormatterHubWorkspaceModel.toolID, semantic: .structuredEditorTransform,
                   selection: workspace.$segment, select: { workspace.segment = $0 })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeContent(for segment: FormatterHubWorkspaceModel.Segment) -> ToolHubContent {
        switch segment {
        case .json: repository.model(for: JSONFormatterToolWorkspaceModel.key).makeWorkbench(owner: self)
        case .xml: repository.model(for: XMLFormatterToolWorkspaceModel.key).makeWorkbench(owner: self)
        case .yaml: repository.model(for: YAMLPrettifyToolWorkspaceModel.key).makeWorkbench(owner: self)
        case .sql: repository.model(for: SQLPrettifyToolWorkspaceModel.key).makeWorkbench(owner: self)
        }
    }
}

extension NumberConversionOptions {
    convenience init(indentLabel: String? = nil, onChange: @escaping (FormatterIndentMode) -> Void) {
        self.init(label: indentLabel, items: FormatterIndentMode.allCases.map { ($0.id, $0.label) },
                  compact: true, accessibilityLabel: "缩进") { id in
            if let mode = FormatterIndentMode(rawValue: id) { onChange(mode) }
        }
    }
}
