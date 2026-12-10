typealias ToolPageFactory = @MainActor (ToolWorkspaceRepository) -> ToolPageController

extension RegisteredTool {
    @MainActor
    func makePage(in repository: ToolWorkspaceRepository, hint: HubSegmentEntryHint) -> ToolPageController {
        ToolPageEntryTrace.makePageStarted(self)
        defer { ToolPageEntryTrace.makePageFinished(self) }
        let page = pageFactory(repository)
        (page as? ToolHubEntryReceiving)?.entryHint = hint
        page.traceContext = ToolPageEntryTraceContext(toolID: id, title: title)
        return page
    }
}
