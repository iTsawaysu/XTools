import SwiftUI

@MainActor
struct ToolWorkspaceHost<Model: ObservableObject, Content: View>: View {
    @EnvironmentObject private var repository: ToolWorkspaceRepository

    private let key: ToolWorkspaceKey<Model>
    private let content: (Model, ObservedObject<Model>.Wrapper) -> Content

    init(
        key: ToolWorkspaceKey<Model>,
        @ViewBuilder content: @escaping (Model, ObservedObject<Model>.Wrapper) -> Content
    ) {
        self.key = key
        self.content = content
    }

    var body: some View {
        ToolWorkspaceObservedHost(
            model: repository.model(for: key),
            content: content
        )
    }
}

@MainActor
private struct ToolWorkspaceObservedHost<Model: ObservableObject, Content: View>: View {
    @ObservedObject var model: Model
    let content: (Model, ObservedObject<Model>.Wrapper) -> Content

    var body: some View {
        content(model, $model)
    }
}
