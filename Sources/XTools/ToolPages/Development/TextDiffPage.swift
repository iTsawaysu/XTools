/// 「对比」Hub 的文本分段，与 JSON 分段共用工具身份，分别保留草稿。
@MainActor
enum IndexTextDiffSegment {
    static let key = ToolWorkspaceKey<DiffToolWorkspaceModel>(toolID: DiffHubWorkspaceModel.toolID, slot: "text") { _ in
        DiffToolWorkspaceModel(kind: .text)
    }
}
