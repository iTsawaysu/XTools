import XToolsCore
import AppKit
import Combine

@MainActor
final class HTMLToMarkdownToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "html-to-markdown"

    static let key = ToolWorkspaceKey<HTMLToMarkdownToolWorkspaceModel>(toolID: toolID) { preferences in
        HTMLToMarkdownToolWorkspaceModel(preferences: preferences)
    }

    let session = HTMLToMarkdownSession()

    /// Renders the Markdown output through the Clay preview theme; the
    /// monospaced source view stays one toggle away. Persisted per tool.
    @Published var showsRenderedPreview: Bool {
        didSet {
            guard showsRenderedPreview != oldValue else { return }
            preferences.set(showsRenderedPreview, for: TextDevelopmentToolPreferenceKeys.htmlMarkdownRenderedPreview)
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore = ToolPreferenceStore(defaults: .standard)) {
        self.preferences = preferences
        showsRenderedPreview = preferences.value(for: TextDevelopmentToolPreferenceKeys.htmlMarkdownRenderedPreview)
    }
}

final class HTMLToMarkdownPageController: ToolPageController {
    private let workspace: HTMLToMarkdownToolWorkspaceModel
    private var session: HTMLToMarkdownSession { workspace.session }
    private lazy var urlBar = MarkdownURLBar(session: session)
    private lazy var extract = ToolOptionSwitch(title: "仅提取正文", isOn: session.extractArticleOnly) { [weak self] value in
        self?.session.setExtractArticleOnly(value)
    }
    private lazy var mode = NumberConversionOptions(
        items: [("source", "源码"), ("preview", "预览")], compact: true, accessibilityLabel: "Markdown 显示方式"
    ) { [weak self] id in self?.workspace.showsRenderedPreview = id == "preview" }
    private lazy var workbench = IndexFormatWorkbench(
        owner: self, inputPlaceholder: "<h1>标题</h1>\n<p>段落</p>", leadingControls: [extract], outputControl: mode,
        onEdit: { [session] in session.userEditedHTML($0) }, onClear: { [session] in session.clear() },
        showsOutputSave: true, outputFileName: "markdown-output.md"
    )
    private var scheduled = false

    init(workspace: HTMLToMarkdownToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var initialFocus: NSView? { workbench.initialFocus }

    override func loadView() {
        let page = ToolPageView("HTML → Markdown", subtitle: "粘贴 HTML 或获取 URL，转换为 Markdown。",
                                semantic: .structuredEditorTransform)
        page.addSection(urlBar, height: ToolMetrics.ControlHeight.compact28 + 12)
        page.addSection(workbench)
        view = page
        session.$markdown.dropFirst().sink { [weak self] _ in
            self?.workbench.invalidateOutputActions()
        }.store(in: &observations)
        session.$previewAuthorizationGeneration.dropFirst().sink { [weak self] _ in
            self?.workbench.revokeRemoteImages()
        }.store(in: &observations)
        workspace.$showsRenderedPreview.dropFirst().sink { [weak self] preview in
            if !preview { self?.workbench.revokeRemoteImages() }
        }.store(in: &observations)
        workspace.objectWillChange.merge(with: session.objectWillChange).sink { [weak self] in
            guard let self, !self.scheduled else { return }
            self.scheduled = true
            Task { @MainActor [weak self] in
                self?.scheduled = false
                self?.refresh()
            }
        }.store(in: &observations)
        workbench.setLive(entryGeneration > 0)
        refresh()
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        workbench.setLive(generation > 0)
        refresh()
    }

    private func refresh() {
        let live = entryGeneration > 0
        urlBar.refresh(live: live)
        extract.display(session.extractArticleOnly)
        extract.setLive(live && !session.isURLProcessing)
        mode.select(workspace.showsRenderedPreview ? "preview" : "source", reduceMotion: !live || reduceMotion)
        workbench.display(input: session.inputHTML, output: session.markdown, diagnostic: session.error ?? session.warning,
                          diagnosticTone: session.error == nil ? .warning : .error, diagnosticDetail: session.diagnostic,
                          clearDisabled: !session.canClear,
                          outputPresentation: workspace.showsRenderedPreview ? .markdownPreview : .nativeReadOnlyText,
                          outputProcessingText: session.processingText,
                          previewAuthorizationGeneration: session.previewAuthorizationGeneration)
    }
}

private final class MarkdownURLInput: ToolOptionInput {
    var submit: (() -> Void)?
    var escape: (() -> Void)?

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard field.isEditable, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): submit?()
        case #selector(NSResponder.cancelOperation(_:)): escape?()
        default: return false
        }
        return true
    }
}

private final class MarkdownURLBar: ToolSurface {
    private let session: HTMLToMarkdownSession
    private let icon = NSImageView()
    private let input = MarkdownURLInput(placeholder: "URL...", fieldWidth: 0, embedsFlat: true)
    private let clear: ToolActionButton
    private let fetch: ToolActionButton
    private let stop: ToolActionButton
    private let spinner = NSProgressIndicator()

    init(session: HTMLToMarkdownSession) {
        self.session = session
        let clearURL = {
            if !session.isURLProcessing { session.urlText = "" }
        }
        clear = ToolActionButton("清空 URL 地址", symbol: "xmark.circle.fill", style: .icon, action: clearURL)
        fetch = ToolActionButton("获取", symbol: "arrow.down.doc", style: .primary, action: session.fetchURL)
        stop = ToolActionButton("停止", symbol: IndexActionSymbol.stop, style: .secondary, action: session.cancelURLFetch)
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        stroke = .clear
        strokeWidth = 0
        icon.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        icon.contentTintColor = ToolPalette.textTertiary
        icon.setAccessibilityElement(false)
        clear.setAccessibilityHelp("清空 URL (Esc)")
        stop.setActionLabel("停止解析网页")
        input.onEdit = { session.urlText = $0 }
        input.submit = session.fetchURL
        input.escape = clearURL
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        for child in [icon, input, clear, fetch, stop, spinner] as [NSView] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func refresh(live: Bool) {
        let busy = session.isURLProcessing
        input.setLive(live && !busy)
        input.display(session.urlText)
        clear.isHidden = session.urlText.isEmpty || busy
        fetch.isEnabled = live && !busy && !session.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        fetch.title = busy ? "正在解析…" : "获取"
        fetch.setActionLabel(busy ? "正在解析网页" : "获取网页")
        stop.isHidden = !busy
        if live && busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 6
        for button in [stop, fetch, clear] where !button.isHidden {
            let size = button.intrinsicContentSize
            right -= size.width
            button.frame = NSRect(origin: NSPoint(x: right, y: bounds.midY - size.height / 2), size: size)
            right -= 6
        }
        if !stop.isHidden { right -= 20 }
        spinner.frame = NSRect(x: right, y: bounds.midY - 8, width: 16, height: 16)
        icon.frame = NSRect(x: 8, y: bounds.midY - 8, width: 16, height: 16)
        input.frame = NSRect(x: 30, y: 6, width: max(0, right - 30), height: max(0, bounds.height - 12))
    }
}
