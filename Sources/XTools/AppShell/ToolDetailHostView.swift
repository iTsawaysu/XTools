import SwiftUI

/// 工具页列的动作出口。动作经一个生命周期与视图一致的对象转发，而不是
/// 每次 body 重估都生成新闭包：SwiftUI 按值比较子视图输入，新闭包必然
/// 判定不等，会让 detail 列（含当前工具页整棵树）在每次 shell 抖动（侧栏
/// 键入、toast、建议横幅）时整链重估并重跑 makePage()。引用类型的路由盒
/// 让输入退化为可指针比较的稳定值。
@MainActor
protocol DetailActionRouting: AnyObject, Sendable {
    func selectTool(_ toolID: ToolID)
    func selectCategory(_ categoryID: ToolCategoryID)
    func openCommandPalette()
}

struct ToolDetailHostView: View {
    let registry: ToolRegistry
    let selectedToolID: ToolID?
    let launchHistory: ToolLaunchHistoryStore?
    let workspaceRepository: ToolWorkspaceRepository
    let favorites: FavoritesStore
    let routing: any DetailActionRouting
    let smartPaste: SmartPasteMonitor
    let onOpenClipboardSuggestion: (SmartPasteMonitor.Suggestion) -> Void
    var entryHint = HubSegmentEntryHint()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let suggestion = smartPaste.suggestion
        ToolPageStage(
            target: pageKey, workspaceRepository: workspaceRepository, makePage: makePage,
            updateDashboard: { dashboard, live, reduced in
                dashboard.update(suggestion: suggestion, onOpen: onOpenClipboardSuggestion, onDismiss: smartPaste.dismiss,
                                 live: live, reduceMotion: reduced)
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ToolTheme.workspaceBackground)
        .toolAnimation(ToolMotion.Preset.pageEnter, value: selectedToolID)
        .overlay(alignment: .top) {
            if selectedToolID != nil, let suggestion {
                SmartPasteSuggestionBanner(
                    suggestion: suggestion,
                    onOpen: { onOpenClipboardSuggestion(suggestion) },
                    onDismiss: smartPaste.dismiss
                )
                .id(suggestion)
                .padding(.top, ToolMetrics.Spacing.md)
                .padding(.horizontal, ToolMetrics.Spacing.lg)
                .toolTransition(ToolMotion.Transition.toastPanel, reduceMotion: reduceMotion)
            }
        }
        .toolAnimation(ToolMotion.Preset.panelReveal, reduceMotion: reduceMotion, value: suggestion)
    }

    private var pageKey: ToolPageKey {
        if let selectedToolID,
           let tool = registry.tool(for: selectedToolID) {
            return .tool(tool.id)
        }
        return launchHistory != nil ? .dashboard : .emptySelection
    }

    private func makePage(_ key: ToolPageKey) -> NSViewController {
        switch key.payload {
        case .tool(let id):
            if let tool = registry.tool(for: id) {
                return tool.makePage(in: workspaceRepository, hint: entryHint)
            }
        case .dashboard:
            if let launchHistory {
                let dashboard = NSViewController()
                dashboard.view = DashboardContentView(store: launchHistory, registry: registry,
                                                      favorites: favorites, routing: routing)
                return dashboard
            }
        case .emptySelection: break
        }
        return HostedToolPage.controller(AnyView(EmptyToolSelectionView()))
    }
}

private struct EmptyToolSelectionView: View {
    var body: some View {
        IndexEmptyState(
            title: "选择一个工具",
            systemImage: "wrench.and.screwdriver",
            message: "从侧边栏选择工具，或按 ⌘K 搜索。"
        )
    }
}
