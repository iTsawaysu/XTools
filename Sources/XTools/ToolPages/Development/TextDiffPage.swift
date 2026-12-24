@MainActor
enum IndexTextDiffSegment {
    static let key = ToolWorkspaceKey<DiffToolWorkspaceModel>(toolID: DiffHubWorkspaceModel.toolID, slot: "text") { _ in
        DiffToolWorkspaceModel(kind: .text)
    }
}
