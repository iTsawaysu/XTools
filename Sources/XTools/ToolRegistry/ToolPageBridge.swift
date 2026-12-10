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
    func makePage(in repository: ToolWorkspaceRepository, hint: HubSegmentEntryHint) -> NSViewController {
        ToolPageEntryTrace.makePageStarted(self)
        defer { ToolPageEntryTrace.makePageFinished(self) }
        let trace = ToolPageEntryTraceContext(toolID: id, title: title)
        switch pageFactory {
        case .native(let make):
            let page = make(repository)
            (page as? ToolHubEntryReceiving)?.entryHint = hint
            page.traceContext = trace
            return page
        case .hosted(let make):
            return HostedToolPage.controller(
                AnyView(make().environmentObject(repository).environmentObject(hint)), trace: trace
            )
        }
    }
}

/// 所有页面共用 AppKit 容器。仅尚未转换的工具通过此宿主获得窗口服务和进入代际。
struct HostedToolPage: View {
    let content: AnyView
    let trace: ToolPageEntryTraceContext?
    var generation = 0
    var services = EnvironmentValues()

    @MainActor
    static func controller(_ content: AnyView, trace: ToolPageEntryTraceContext? = nil) -> NSHostingController<Self> {
        let host = NSHostingController(rootView: Self(content: content, trace: trace))
        host.sizingOptions = []
        return host
    }

    var body: some View {
        content
            .environment(\.toolPageEntryGeneration, generation)
            .environment(\.toolInteractionIsLive, generation > 0)
            .environment(\.toolToastCenter, services.toolToastCenter)
            .environment(\.toolPasteboard, services.toolPasteboard)
            .environment(\.fileInputPanelClient, services.fileInputPanelClient)
            .environment(\.fileOutputPanelClient, services.fileOutputPanelClient)
            .environment(\.colorScheme, services.colorScheme)
            .environment(\._accessibilityReduceMotion, services.accessibilityReduceMotion)
            .tint(ToolTheme.accent)
            .allowsHitTesting(generation > 0)
            .accessibilityHidden(generation == 0)
            #if DEBUG
            .environment(\.toolPageEntryTraceContext, trace)
            .background {
                if let trace { ToolPageEntryTraceProbe(context: trace).environment(\.toolPageEntryGeneration, generation) }
            }
            #endif
    }
}

struct ToolPageStage: NSViewControllerRepresentable {
    let target: ToolPageKey
    let workspaceRepository: ToolWorkspaceRepository?
    var memoryPressureEvents: AsyncStream<Void>?
    let makePage: (ToolPageKey) -> NSViewController
    var updateDashboard: ((DashboardContentView, Bool, Bool) -> Void)?

    func makeNSViewController(context: Context) -> ToolPageStageController {
        ToolPageStageController(repository: workspaceRepository, memoryPressureEvents: memoryPressureEvents)
    }

    func updateNSViewController(_ stage: ToolPageStageController, context: Context) {
        let environment = context.environment
        let reduced = environment.accessibilityReduceMotion
        stage.show(target, reduceMotion: reduced, make: makePage) { controller, generation in
            if let page = controller as? ToolPageController {
                page.toastCenter = environment.toolToastCenter
                page.pasteboard = environment.toolPasteboard
                page.fileInputPanelClient = environment.fileInputPanelClient
                page.fileOutputPanelClient = environment.fileOutputPanelClient
                page.reduceMotion = reduced
                let changed = page.entryGeneration != generation
                page.setEntryGeneration(generation)
                if changed, generation > 0, let trace = page.traceContext { ToolPageEntryTrace.pageActivated(trace) }
            } else if let host = controller as? NSHostingController<HostedToolPage> {
                var page = host.rootView
                guard page.generation != generation || page.services.colorScheme != environment.colorScheme
                    || page.services.accessibilityReduceMotion != reduced
                    || page.services.toolPasteboard !== environment.toolPasteboard
                    || page.services.toolToastCenter !== environment.toolToastCenter else { return }
                page.generation = generation
                page.services = environment
                host.rootView = page
            } else if let dashboard = controller.view as? DashboardContentView {
                updateDashboard?(dashboard, generation > 0, reduced)
            }
        }
    }

    static func dismantleNSViewController(_ stage: ToolPageStageController, coordinator: ()) {
        stage.dismantle()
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
