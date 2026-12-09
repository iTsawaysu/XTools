import SwiftUI

/// SwiftUI 过渡期只在界面边界做适配。注册时选定一种实现，不同时构造两个页面。
enum ToolPageFactory {
    case native(@MainActor (ToolWorkspaceRepository) -> ToolPageController)
    case hosted(@MainActor () -> AnyView)
}

extension RegisteredTool {
    init<Page: View>(
        id: ToolID,
        title: String,
        categoryID: ToolCategoryID,
        systemImage: String,
        keywords: [String],
        aliases: [ToolAlias] = [],
        pasteRoutes: [PasteRoute] = [],
        @ViewBuilder page: @escaping @MainActor () -> Page
    ) {
        self.init(
            id: id, title: title, categoryID: categoryID, systemImage: systemImage,
            keywords: keywords, aliases: aliases, pasteRoutes: pasteRoutes,
            pageFactory: .hosted { AnyView(page()) }
        )
    }

    @MainActor
    func makePage() -> AnyView {
        switch pageFactory {
        case .hosted(let make): return make()
        case .native(let make): return AnyView(ToolPageBridge(make: make))
        }
    }
}

private struct ToolPageBridge: NSViewControllerRepresentable {
    let make: @MainActor (ToolWorkspaceRepository) -> ToolPageController

    @EnvironmentObject private var repository: ToolWorkspaceRepository
    @Environment(\.toolPageEntryGeneration) private var generation
    @Environment(\.toolInteractionIsLive) private var live
    #if DEBUG
    @Environment(\.toolPageEntryTraceContext) private var traceContext
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.toolToastCenter) private var toastCenter
    @Environment(\.toolPasteboard) private var pasteboard

    func makeNSViewController(context: Context) -> ToolPageController {
        make(repository)
    }

    func updateNSViewController(_ controller: ToolPageController, context: Context) {
        controller.toastCenter = toastCenter
        controller.pasteboard = pasteboard
        controller.reduceMotion = reduceMotion
        #if DEBUG
        controller.traceContext = traceContext
        #endif
        controller.setEntryGeneration(live ? generation : 0)
    }

    static func dismantleNSViewController(_ controller: ToolPageController, coordinator: ()) {
        controller.setEntryGeneration(0)
    }
}

private struct ToolToastCenterKey: EnvironmentKey {
    static let defaultValue: ToolToastCenter? = nil
}

extension EnvironmentValues {
    var toolToastCenter: ToolToastCenter? {
        get { self[ToolToastCenterKey.self] }
        set { self[ToolToastCenterKey.self] = newValue }
    }
}
