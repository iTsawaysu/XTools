import AppKit
import Combine

@MainActor
protocol ToolHubEntryReceiving: AnyObject {
    var entryHint: HubSegmentEntryHint? { get set }
}

class ToolHubContent: ToolSurface {
    var observations = Set<AnyCancellable>()
    var initialFocus: NSView? { nil }
    func setLive(_ live: Bool) {}
    func height(for width: CGFloat) -> CGFloat { 0 }
    func invalidateHeight() {
        sequence(first: self as NSView, next: \.superview).first { $0 is ToolPageView }?.needsLayout = true
    }
}

/// 工作区持有各段的数据，宿主只挂载当前分段的控件与观察者。
class ToolHubPageController<Segment: HubSegmentIdentifier>: ToolPageController, ToolHubEntryReceiving {
    var entryHint: HubSegmentEntryHint?
    private let toolID: ToolID
    private let selection: Published<Segment>.Publisher
    private let select: (Segment) -> Void
    private let page: ToolPageView
    private let container = ToolSurface()
    private var content: ToolHubContent?
    private lazy var options = NumberConversionOptions(items: Segment.allCases.map { ($0.id, $0.label) }) {
        [weak self] id in
        guard let self, self.entryGeneration > 0, let segment = Segment(rawValue: id) else { return }
        self.select(segment)
    }

    init(title: String, toolID: ToolID, semantic: IndexWorkspaceSemantic,
         selection: Published<Segment>.Publisher, select: @escaping (Segment) -> Void) {
        self.toolID = toolID
        self.selection = selection
        self.select = select
        page = ToolPageView(title, subtitle: "", semantic: semantic)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var initialFocus: NSView? { content?.initialFocus }

    func makeContent(for segment: Segment) -> ToolHubContent {
        preconditionFailure("分段页需提供内容")
    }

    override func loadView() {
        view = page
        page.addSection(options, height: options.intrinsicContentSize.height)
        if page.scrollView != nil {
            page.addSection(container, fillsRemainingHeight: true) { [weak self] width in self?.content?.height(for: width) ?? 0 }
        } else {
            page.addSection(container)
        }
        selection.removeDuplicates().sink { [weak self] in self?.show($0) }.store(in: &observations)
        entryHint?.$request.compactMap { $0 }.sink { [weak self] request in
            // Published 在写入前发送。下个主线程回合只处理仍有效、指向当前页的请求。
            guard let self, request.toolID == self.toolID else { return }
            Task { @MainActor [weak self] in self?.consumeEntryHint() }
        }.store(in: &observations)
    }

    private func consumeEntryHint() {
        guard entryGeneration > 0, let request = entryHint?.request, request.toolID == toolID else { return }
        entryHint?.request = nil
        if let segment = Segment(rawValue: request.segment) { select(segment) }
    }

    private func show(_ segment: Segment) {
        let replacing = content != nil
        content?.setLive(false)
        content?.removeFromSuperview()
        let next = makeContent(for: segment)
        content = next
        next.frame = container.bounds
        next.autoresizingMask = [.width, .height]
        container.addSubview(next)
        page.setSubtitle(segment.subtitle)
        options.select(segment.id, reduceMotion: reduceMotion || entryGeneration == 0)
        next.setLive(entryGeneration > 0)
        if replacing && entryGeneration > 0 {
            settleContent(next)
            requestFocus()
        }
    }

    override func setEntryGeneration(_ generation: Int) {
        guard generation != entryGeneration else { return }
        let previous = content
        super.setEntryGeneration(generation)
        consumeEntryHint()
        if content === previous { content?.setLive(generation > 0) }
    }
}
