import SwiftUI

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

struct IndexFormatterHubPage: View {
    var body: some View {
        ToolWorkspaceHost(key: FormatterHubWorkspaceModel.key) { workspace, _ in
            IndexFormatterHubContent(workspace: workspace)
        }
    }
}

/// 「格式化」Hub：单一 IndexPage 外壳 + 顶部四段切换。各分段的输入与
/// 执行状态由 ToolWorkspaceRepository 按共享工具身份和各自分段槽位保活，
/// 切换分段或离开再回来不丢输入与输出。
private struct IndexFormatterHubContent: View {
    @ObservedObject var workspace: FormatterHubWorkspaceModel

    var body: some View {
        HubSegmentPage(
            title: "格式化",
            toolID: FormatterHubWorkspaceModel.toolID,
            workspaceSemantic: .structuredEditorTransform,
            segment: $workspace.segment
        ) { segment in
            switch segment {
            case .json: IndexJSONFormatterSegment()
            case .xml: IndexXMLFormatterSegment()
            case .yaml: IndexYAMLPrettifySegment()
            case .sql: IndexSQLPrettifySegment()
            }
        }
    }
}
