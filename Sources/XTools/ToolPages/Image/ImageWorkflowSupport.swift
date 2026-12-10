import AppKit
import Combine
import XToolsCore

/// 保存结果的共享 toast 映射：成功只在确认保存后提示；写盘失败报
/// error；取消/阻止静默；单输出页对不可能出现的部分结果同样静默（部分
/// 成功的批量语义由计数映射降级为 warning）。
@MainActor
enum ImageSaveOutcomeToasts {
    /// 单输出/具名文件保存映射：`fileName` 非 nil 时提示保存的文件名
    /// （Favicon 单个部署文件），nil 时用通用「文件已保存」。
    static func presentSingleOutput(
        _ outcome: ImageSaveOutcome,
        fileName: String? = nil,
        toastCenter: ToolToastCenter?
    ) {
        switch outcome {
        case .saved:
            if let fileName {
                toastCenter?.show(ToolFeedbackCopy.saved(fileName: fileName), tone: .success)
            } else {
                toastCenter?.show(ToolFeedbackCopy.savedFile, tone: .success)
            }
        case let .failed(message):
            toastCenter?.show(message, tone: .error)
        case .cancelled, .blocked, .partiallySaved:
            break
        }
    }

    /// 计数保存（批量转换 / Favicon 整包）的共享映射：多件成功走计数词表，
    /// 单件成功与单输出页同词表；部分成功降级 warning 并保留安全计数。
    /// `successNoun` 不含量词（计数词表内部补「个」）；`partialNoun` 含量词
    /// （部分保存模板为「已保存 x/y <名词>。」直接拼接，模板内无量词）。
    static func presentCountedOutput(
        _ outcome: ImageSaveOutcome,
        savedCount: Int,
        successNoun: String = "文件",
        partialNoun: String,
        toastCenter: ToolToastCenter?
    ) {
        switch outcome {
        case .saved:
            if savedCount > 1 {
                toastCenter?.show(ToolFeedbackCopy.saved(count: savedCount, noun: successNoun), tone: .success)
            } else {
                toastCenter?.show(ToolFeedbackCopy.savedFile, tone: .success)
            }
        case let .partiallySaved(partiallySavedCount, totalCount):
            toastCenter?.show("已保存 \(partiallySavedCount)/\(totalCount) \(partialNoun)。", tone: .warning)
        case let .failed(message):
            toastCenter?.show(message, tone: .error)
        case .cancelled, .blocked:
            break
        }
    }
}

/// 只重新测量可见行。文本输入和滑动控件在工作区刷新时保留原实例与编辑焦点。
class ImageColumn: ToolSurface {
    var spacing: CGFloat = 8
    private var rows: [(NSView, CGFloat?)] = []

    func clearRows() {
        for (view, _) in rows { view.removeFromSuperview() }
        rows.removeAll()
    }

    func append(_ view: NSView, height: CGFloat? = nil) {
        rows.append((view, height))
        addSubview(view)
    }

    @discardableResult
    func label(_ text: String, color: NSColor = ToolPalette.textSecondary, wraps: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = wraps ? ToolFonts.caption() : ToolFonts.label
        label.textColor = color
        if !wraps { label.lineBreakMode = .byTruncatingTail }
        append(label, height: wraps ? nil : 17)
        return label
    }

    func divider() {
        let divider = ToolSurface()
        divider.fill = ToolPalette.border
        append(divider, height: 0.5)
    }

    @discardableResult
    func arrange(_ width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for (view, fixed) in rows where !view.isHidden {
            if y > 0 { y += spacing }
            if let label = view as? NSTextField { label.preferredMaxLayoutWidth = width }
            let height = fixed ?? (view as? ImageColumn)?.arrange(width) ?? view.intrinsicContentSize.height
            view.frame = CGRect(x: 0, y: y, width: width, height: max(0, height))
            y += max(0, height)
        }
        return y
    }
}

final class ImageWorkflowSettingsPanel: ToolSurface {
    let source = ImageColumn()
    let settings = ImageColumn()
    let output = ImageColumn()
    let primary: ToolActionButton
    let status = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let column = ImageColumn()
    private let line = ToolSurface()
    private let sectionLine = ToolSurface()
    private let outputLine = ToolSurface()

    init(primaryTitle: String, primaryHelp: String, isPrimaryDisabled: Bool, onPrimary: @escaping () -> Void) {
        primary = ToolActionButton(primaryTitle, symbol: IndexActionSymbol.save, style: .primary, keycap: "⌘S", action: onPrimary)
        super.init(frame: .zero)
        primary.setActionLabel(primaryHelp)
        primary.isEnabled = !isPrimaryDisabled
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = column
        column.spacing = 12
        column.append(source)
        column.append(sectionLine, height: 0.5)
        column.append(settings)
        column.append(outputLine, height: 0.5)
        column.append(output)
        status.font = ToolFonts.caption()
        status.textColor = ToolPalette.warning
        line.fill = ToolPalette.border
        sectionLine.fill = ToolPalette.border
        outputLine.fill = ToolPalette.border
        [scroll, line, primary, status].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.charactersIgnoringModifiers?.lowercased() == "s",
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           primary.isLive, primary.isEnabled, !primary.isHiddenOrHasHiddenAncestor {
            return primary.accessibilityPerformPress()
        }
        return super.performKeyEquivalent(with: event)
    }

    func update(title: String, help: String, enabled: Bool, note: String? = nil) {
        primary.title = title
        primary.setActionLabel(help)
        primary.isEnabled = enabled
        status.stringValue = note ?? ""
        status.isHidden = note == nil
        needsLayout = true
    }

    private func measure(_ width: CGFloat) -> (rows: CGFloat, action: CGFloat) {
        status.preferredMaxLayoutWidth = width
        sectionLine.isHidden = settings.isHidden
        outputLine.isHidden = output.isHidden
        let action = 57 + (status.stringValue.isEmpty ? 0 : status.intrinsicContentSize.height + 8)
        return (column.arrange(width), action)
    }

    func preferredHeight(for width: CGFloat) -> CGFloat {
        let measured = measure(width)
        return measured.rows + measured.action
    }

    override func layout() {
        super.layout()
        let measured = measure(bounds.width)
        let h = min(measured.rows, max(0, bounds.height - measured.action))
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        let width = scroll.contentSize.width
        column.frame = CGRect(x: 0, y: 0, width: width, height: column.arrange(width))
        line.frame = CGRect(x: 0, y: h + 12, width: bounds.width, height: 0.5)
        primary.frame = CGRect(x: 0, y: h + 25, width: bounds.width, height: 32)
        status.frame = CGRect(x: 0, y: h + 65, width: bounds.width, height: max(0, measured.action - 65))
    }
}

final class ImageUploadPanel: IndexDropZone {
    private let status = ToolResultStatus()
    private let button: ToolActionButton
    private let note = NSTextField.toolLabel("支持 PNG/JPG/WebP/HEIC，单张图片",
                                            font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    var input: ToolOptionInput? { didSet { if let input { addSubview(input) } } }

    init(select: @escaping () -> Void) {
        button = ToolActionButton("选择图片", symbol: "photo", style: .primary, action: select)
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        radius = ToolMetrics.CornerRadius.control
        note.alignment = .center
        [status, button, note].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ title: String, busy: Bool, multiple: Bool, error: String?) {
        showError(error)
        status.display(busy ? "正在读取图片…" : "拖入图片，或点击下方按钮。", title: busy ? nil : title,
                       icon: busy ? nil : "photo.on.rectangle.angled", busy: busy)
        note.isHidden = busy || multiple || input != nil
        button.isHidden = busy
        button.isEnabled = !busy
        input?.isHidden = busy
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        path.setLineDash([6, 5], count: 2, phase: 0)
        ToolPalette.strongBorder.setStroke()
        path.stroke()
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let y = max(diagnosticHeight, bounds.midY - (button.isHidden ? 35 : note.isHidden ? 72 : 90))
        status.frame = CGRect(x: 0, y: y, width: w, height: button.isHidden ? 70 : 100)
        note.frame = CGRect(x: 0, y: y + 108, width: w, height: 18)
        let size = button.intrinsicContentSize
        let field = input == nil ? 0 : min(256, max(0, w - size.width - 16))
        let left = (w - size.width - field) / 2
        button.frame = CGRect(x: left + field, y: y + (note.isHidden ? 112 : 140), width: size.width, height: 32)
        input?.frame = CGRect(x: left, y: button.frame.minY, width: max(0, field - 8), height: 32)
    }
}

final class ImagePreviewArea: IndexDropZone {
    var content: NSView? {
        didSet {
            if content === oldValue { return }
            oldValue?.removeFromSuperview()
            if let content { addSubview(content) }
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        content?.frame = CGRect(x: 0, y: diagnosticHeight, width: bounds.width, height: max(0, bounds.height - diagnosticHeight))
    }
}

private final class ImageInspectorSourceRow: ToolSurface {
    let title = NSTextField.toolLabel("", font: ToolFonts.bodyMedium())
    private let buttons: ToolButtonStrip

    init(buttons: ToolButtonStrip) {
        self.buttons = buttons
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        addSubview(title)
        addSubview(buttons)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = buttons.isHidden ? 0 : buttons.intrinsicContentSize.width
        title.frame = CGRect(x: 0, y: 3, width: max(0, bounds.width - width - 4), height: 18)
        buttons.frame = CGRect(x: bounds.width - width, y: 0, width: width, height: 24)
    }
}

/// 五段共享上传、预览和带固定保存动作的检查器。模型与后台任务由窗口工作区持有。
class ImageWorkflowContent: ToolHubContent {
    weak var owner: ToolPageController?
    private let emptyTitle: String
    private let multiple: Bool
    private let sourceActions = ToolButtonStrip()
    private lazy var sourceRow = ImageInspectorSourceRow(buttons: sourceActions)
    private let sourceMeta = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let badge = NSTextField.toolLabel("", font: ToolFonts.label, color: ToolPalette.textSecondary)
    private lazy var section = inspector.source.label("源文件")
    private lazy var preview = ToolPanelView("预览", content: stage)
    private var inspectorPanel: ToolPanelView!
    private(set) var isLive = false
    lazy var upload = ImageUploadPanel { [weak self] in self?.select() }
    let stage = ImagePreviewArea()
    lazy var inspector = ImageWorkflowSettingsPanel(primaryTitle: "保存", primaryHelp: "保存", isPrimaryDisabled: true) {
        [weak self] in self?.save()
    }

    init(owner: ToolPageController, empty: String, title: String, replace: String, clear: String, multiple: Bool = false) {
        self.owner = owner
        emptyTitle = empty
        self.multiple = multiple
        super.init(frame: .zero)
        inspectorPanel = ToolPanelView(title, content: inspector, accessory: badge)
        preview.contentPadding = 0
        addSubview(upload)
        addSubview(preview)
        addSubview(inspectorPanel)
        sourceActions.addSubview(ToolActionButton(replace, symbol: multiple ? "plus" : "arrow.triangle.2.circlepath",
                                                 style: .icon) { [weak self] in self?.select() })
        sourceActions.addSubview(ToolActionButton(clear, symbol: "xmark", style: .icon) { [weak self] in self?.clear() })
        _ = section
        inspector.source.append(sourceRow, height: 24)
        inspector.source.append(sourceMeta, height: 16)
        inspector.output.label("输出")
        for zone in [upload as IndexDropZone, stage] {
            if multiple {
                zone.onFiles = { [weak self] urls in
                    guard !urls.isEmpty, let self else { return false }
                    receive(urls)
                    return true
                }
            } else {
                zone.singleFile({ [weak self] in self?.receive([$0]) }, reject: { [weak self] in self?.reject() })
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func observe<Model: ObservableObject>(_ model: Model) where Model.ObjectWillChangePublisher == ObservableObjectPublisher {
        model.objectWillChange.debounce(for: .zero, scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() }.store(in: &observations)
    }

    func select() {}
    func receive(_ urls: [URL]) {}
    func reject() {}
    func clear() {}
    func save() {}
    func refresh() {}

    func display(name: String?, summary: String, format: String?, busy: Bool, error: String?,
                 title: String = "预览", queue: Bool = false) {
        let loaded = name != nil
        let changed = loaded != upload.isHidden
        upload.isHidden = loaded
        preview.isHidden = !loaded
        inspectorPanel.isHidden = !loaded
        upload.acceptsDrops = isLive && !loaded
        stage.acceptsDrops = isLive && loaded
        upload.display(emptyTitle, busy: !loaded && busy, multiple: multiple, error: loaded ? nil : error)
        stage.showError(loaded ? error : nil)
        preview.titleLabel.stringValue = title
        preview.needsLayout = true
        section.stringValue = queue ? "队列" : "源文件"
        sourceActions.isHidden = queue
        sourceRow.title.stringValue = name ?? ""
        sourceRow.title.toolTip = name
        sourceRow.needsLayout = true
        sourceMeta.stringValue = summary
        sourceMeta.toolTip = summary
        badge.stringValue = format ?? ""
        inspectorPanel.needsLayout = true
        inspector.needsLayout = true
        // 上传区与预览区都可能填满同一视口，切换后即使外框不变也要重新排列两栏。
        needsLayout = true
        invalidateHeight()
        if changed { owner?.settleContent(loaded ? preview : upload) }
    }

    override func setLive(_ live: Bool) {
        isLive = live
        refresh()
    }

    private let minimumPanelHeight: CGFloat = 420

    override func height(for width: CGFloat) -> CGFloat {
        if !upload.isHidden { return 260 }
        if width >= ToolMetrics.Breakpoint.pairCollapseImageTools { return minimumPanelHeight }
        let contentWidth = max(1, width - 2 * IndexPanelMetrics.contentPadding)
        return minimumPanelHeight + 14 + ToolPanelView.height(forContent: inspector.preferredHeight(for: contentWidth))
    }

    override func layout() {
        super.layout()
        if !upload.isHidden {
            upload.frame = bounds
            return
        }
        let stacked = bounds.width < ToolMetrics.Breakpoint.pairCollapseImageTools
        let panelHeight = stacked ? minimumPanelHeight : max(minimumPanelHeight, bounds.height)
        let right: CGFloat = stacked ? bounds.width : 245
        let left = stacked ? bounds.width : max(0, bounds.width - right - 14)
        preview.frame = CGRect(x: 0, y: 0, width: left, height: panelHeight)
        let natural = ToolPanelView.height(forContent: inspector.preferredHeight(for: max(0, right - 2 * IndexPanelMetrics.contentPadding)))
        inspectorPanel.frame = CGRect(x: stacked ? 0 : left + 14, y: stacked ? panelHeight + 14 : 0,
                                      width: right, height: stacked ? natural : min(natural, panelHeight))
    }
}

class ImageProcessedContent: ImageWorkflowContent {
    let session: ImageProcessedOutputSession
    private let workflow: ImageOutputWorkflow
    private let operation: ImageProcessingOperation
    private let basename: String
    private let renderer: ImageBackgroundOutputRendererProvider
    private let selected: (ImageInputSelection) -> Void

    init(owner: ToolPageController, session: ImageProcessedOutputSession, workflow: ImageOutputWorkflow,
         operation: ImageProcessingOperation, basename: String, empty: String, title: String,
         replace: String, clear: String, renderer: @escaping ImageBackgroundOutputRendererProvider,
         onSelection: @escaping (ImageInputSelection) -> Void = { _ in }) {
        self.session = session
        self.workflow = workflow
        self.operation = operation
        self.basename = basename
        self.renderer = renderer
        self.selected = onSelection
        super.init(owner: owner, empty: empty, title: title, replace: replace, clear: clear)
        observe(session)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func select() {
        guard let owner else { return }
        session.selectImage(filePanel: owner.fileInputPanelClient, allowedContentTypes: ImageWorkflowClient.standardImageContentTypes,
                            operation: operation, onSelection: selected, renderProvider: renderer, render: renderer())
    }

    override func receive(_ urls: [URL]) {
        guard let url = urls.first else { return }
        session.receiveImageURL(url, allowedContentTypes: ImageWorkflowClient.standardImageContentTypes,
                                operation: operation, onSelection: selected, renderProvider: renderer, render: renderer())
    }

    override func clear() { session.reset() }

    override func reject() { session.rejectImageInput(SingleFileDropResolver.multipleFilesDiagnostic) }

    override func save() {
        guard let owner else { return }
        let name = OutputFileNaming.timestampedBase(source: session.sourceURL?.lastPathComponent, fallback: basename)
        Task { @MainActor [session, workflow] in
            let outcome = await session.save(workflow: workflow, defaultBasename: name,
                                             filePanel: owner.fileInputPanelClient, outputPanel: owner.fileOutputPanelClient)
            ImageSaveOutcomeToasts.presentSingleOutput(outcome, toastCenter: owner.toastCenter)
        }
    }

    override func refresh() {
        display(name: session.sourceURL?.lastPathComponent,
                summary: session.sourceMetadata.map(ImageOutputPresentation.sourceSummary) ?? "—",
                format: session.sourceMetadata?.format?.displayName, busy: session.isProcessing, error: session.error)
    }
}

final class ImageOutputFacts: ImageColumn {
    private let format = ImageInspectorFactRow()
    private let dimensions = ImageInspectorFactRow()
    private let quality = ImageInspectorFactRow()
    private let delta = ImageInspectorFactRow()

    override init(frame: NSRect) {
        super.init(frame: frame)
        spacing = 0
        for row in [format, dimensions, quality, delta] { append(row, height: 22) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ format: String?, dimensions: String?, quality: Double?, change: String?, tone: NSColor) {
        self.format.display("格式", format ?? "—")
        self.dimensions.display("尺寸", dimensions ?? "—")
        self.quality.isHidden = quality == nil
        if let quality { self.quality.display("实际质量", "\(Int(quality * 100))%") }
        delta.isHidden = change == nil
        if let change { delta.display("体积变化", change, tone: tone) }
    }
}
