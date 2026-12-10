import AppKit
import Combine

final class FileTypeDetectorPageController: ToolPageController {
    private let session: FileTypeDetectorSession
    private lazy var upload = FileInspectionUpload { [weak self] in
        guard let self else { return }
        session.selectFile(filePanel: fileInputPanelClient)
    }
    private lazy var results = ToolKeyValueResults(layout: .list, controller: self)
    private let warning = NSTextField.toolLabel("", font: ToolFonts.body, color: ToolPalette.warning)
    private lazy var clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary) {
        [weak self] in self?.session.reset()
    }

    init(workspace: FileTypeDetectorSession) {
        session = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("文件类型探测器", subtitle: "上传文件，对比扩展名与文件内容证据。",
                                semantic: .naturalHeightShortResultPanel)
        view = page
        upload.acceptsDrops = entryGeneration > 0
        upload.singleFile({ [session] in session.inspect($0) }, reject: { [session] in session.rejectMultipleFileDrop() })
        page.addSection(ToolPanelView("上传文件", content: upload, accessory: clear)) { [upload] width in
            ToolPanelView.height(forContent: upload.height(for: width - 2 * IndexPanelMetrics.contentPadding))
        }
        let content = ToolSurface()
        content.addSubview(results)
        content.addSubview(warning)
        warning.maximumNumberOfLines = 0
        warning.lineBreakMode = .byWordWrapping
        page.addSection(ToolPanelView("检测结果", content: content)) { [results, warning] width in
            let w = max(0, width - 2 * IndexPanelMetrics.contentPadding)
            let h = results.height(for: w)
            results.frame = CGRect(x: 0, y: 0, width: w, height: h)
            warning.preferredMaxLayoutWidth = w
            warning.frame = CGRect(x: 0, y: h + 12, width: w, height: warning.intrinsicContentSize.height)
            return ToolPanelView.height(forContent: warning.isHidden ? h : warning.frame.maxY)
        }
        session.objectWillChange.debounce(for: .zero, scheduler: RunLoop.main).sink { [weak self] in self?.refresh() }
            .store(in: &observations)
        refresh()
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        upload.acceptsDrops = generation > 0
    }

    private func refresh() {
        clear.isEnabled = session.canReset
        upload.display(session)
        warning.stringValue = session.warning ?? ""
        warning.isHidden = warning.stringValue.isEmpty
        let values = session.report.map { report in
            [("文件名", report.fileName), ("文件扩展名", report.fileExtension),
             ("扩展名推断 MIME", report.extensionMIMEType), ("内容签名 MIME", report.contentMIMEType),
             ("最终判定 MIME", report.resolvedMIMEType), ("文件大小", report.fileSize),
             ("文件头（前 16 字节）", report.headerBytes)]
        } ?? []
        results.display(values, empty: "尚未检测文件", explanation: "选择文件后显示检测结果", symbol: "doc.text.magnifyingglass")
        view.needsLayout = true
    }
}

private final class FileInspectionUpload: IndexDropZone {
    private let button: ToolActionButton
    private let name = NSTextField(wrappingLabelWithString: "")

    init(select: @escaping () -> Void) {
        button = ToolActionButton("选择文件", symbol: "doc", style: .secondary, action: select)
        super.init(frame: .zero)
        name.alignment = .center
        name.lineBreakMode = .byCharWrapping
        addSubview(name)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ session: FileTypeDetectorSession) {
        button.title = session.isInspecting ? "正在检测…" : "选择文件"
        button.isEnabled = !session.isInspecting
        name.stringValue = session.fileName.isEmpty ? "也可拖入单个普通文件" : session.fileName
        name.font = session.fileName.isEmpty ? ToolFonts.caption() : ToolFonts.bodyMedium()
        name.textColor = session.fileName.isEmpty ? ToolPalette.textSecondary : ToolPalette.textPrimary
        showError(session.error)
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        name.preferredMaxLayoutWidth = max(1, width - 16)
        return diagnosticHeight + 28 + button.intrinsicContentSize.height + name.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        let size = button.intrinsicContentSize
        button.frame = CGRect(origin: CGPoint(x: bounds.midX - size.width / 2, y: diagnosticHeight + 8), size: size)
        name.frame = CGRect(x: 8, y: button.frame.maxY + 12, width: max(0, bounds.width - 16),
                            height: name.intrinsicContentSize.height)
    }
}
