import XToolsCore
import AppKit
import Combine

private enum Base64FileLayout {
    static let primaryContentMinHeight: CGFloat = 136
    static let decodedPreviewHeight: CGFloat = 118
    static let footerTopSpacing: CGFloat = 11
    static let inlinePreviewCharacterLimit = 512
    static let fileReadProgressDelay: Duration = .milliseconds(150)
}

enum Base64FileWorkbenchLayoutMode: Equatable {
    case stacked
    case horizontal
}

struct Base64FileWorkbenchColumnWidths: Equatable {
    let leading: CGFloat
    let trailing: CGFloat
}

struct Base64FileWorkbenchLayoutPolicy: Equatable {
    static let minimumHorizontalWidth: CGFloat = 900
    static let columnSpacing: CGFloat = 14
    static let leadingWeight: CGFloat = 1
    static let trailingWeight: CGFloat = 1.05
    static let minimumStackedPaneHeight: CGFloat = 280
    static let minimumHorizontalHeight: CGFloat = 398

    func mode(for availableWidth: CGFloat) -> Base64FileWorkbenchLayoutMode {
        availableWidth >= Self.minimumHorizontalWidth ? .horizontal : .stacked
    }

    func columnWidths(for availableWidth: CGFloat) -> Base64FileWorkbenchColumnWidths? {
        guard mode(for: availableWidth) == .horizontal else { return nil }

        let distributableWidth = max(0, availableWidth - Self.columnSpacing)
        let totalWeight = Self.leadingWeight + Self.trailingWeight
        let leading = distributableWidth * Self.leadingWeight / totalWeight
        return Base64FileWorkbenchColumnWidths(
            leading: leading,
            trailing: distributableWidth - leading
        )
    }
}

final class Base64FilePageController: ToolPageController {
    private let session: Base64FileWorkflowSession
    private let bench = Base64FileWorkbench()
    private lazy var direction = NumberConversionOptions(items: [("encode", "编码"), ("decode", "解码")]) {
        [session] in session.changeDirection(to: Base64FileWorkflowDirection(rawValue: $0) ?? .encode)
    }

    private lazy var picker = Base64FilePicker { [weak self] in
        guard let self else { return }
        session.selectSourceFile(filePanel: fileInputPanelClient)
    }
    private lazy var clearFile = ToolActionButton("清空源文件", symbol: IndexActionSymbol.clear, style: .icon,
                                                   action: { [session] in session.clearSelection() })
    private lazy var source = Base64FilePane(picker)
    private lazy var sourcePanel = ToolPanelView("源文件", content: source, accessory: clearFile)

    private let output = ToolTextOutput(placeholder: "选择文件后生成", semantic: .copyTransformWorkspace)
    private let note = NSTextField.toolLabel("这里只显示有界预览，复制和保存会读取完整输出。",
                                            font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let empty = ToolResultStatus()
    private let shortOutput = ToolResultLabel(wrappingLabelWithString: "")
    private lazy var encoded = Base64FilePane(output)
    private lazy var mode = NumberConversionOptions(items: [("base64", "Base64"), ("dataURL", "Data URL")], compact: true) {
        [session] in session.changeOutputMode(to: Base64Conversion.FileOutputMode(rawValue: $0) ?? .dataURL)
    }
    private let outputCount = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
    private lazy var preview = ToolActionButton("在解码结果中预览", symbol: "eye", style: .icon) {
        [session] in session.sendCurrentOutputToDecodeResult()
    }
    private lazy var copyOutput = ToolActionButton("复制完整输出", symbol: IndexActionSymbol.copy, style: .icon) {
        [weak self] in self?.copyFullOutput()
    }
    private lazy var saveOutput = ToolActionButton("保存完整输出", symbol: IndexActionSymbol.save, style: .icon) { [weak self] in
        guard let self else { return }
        session.saveEncodedOutput(client: .sheet(outputPanel: fileOutputPanelClient)) { [weak self] in
            self?.toastCenter?.show(ToolFeedbackCopy.savedOutput, tone: .success)
        }
    }
    private lazy var outputHeader = Base64FileHeader([mode, outputCount, preview, copyOutput, saveOutput])
    private lazy var encodedPanel = ToolPanelView("编码输出", content: encoded, accessory: outputHeader)

    private lazy var editor = ToolTextEditor(placeholder: "粘贴 Base64 或 Data URL", semantic: .base64FileWorkspace,
                                              onEdit: { [session] in session.updateReverseInput($0) })
    private lazy var input = Base64FilePane(editor)
    private let inputCount = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
    private lazy var decode = ToolActionButton("解码", symbol: "arrow.down.doc", style: .primary) {
        [session] in session.decodeReverseInput()
    }
    private lazy var importText = ToolActionButton("导入", symbol: "doc.badge.plus", style: .secondary) { [weak self] in
        guard let self else { return }
        session.importEncodedTextFile(filePanel: fileInputPanelClient)
    }
    private lazy var clearText = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [weak self] in
        self?.editor.clear()
        self?.session.clearReverse()
    }
    private lazy var inputHeader = Base64FileHeader([inputCount, decode, importText, clearText])
    private lazy var inputPanel = ToolPanelView("Base64 输入", content: input, accessory: inputHeader)
    private lazy var file = Base64DecodedFile(session)
    private lazy var result = Base64FilePane(file)
    private lazy var saveFile = ToolActionButton("保存解码后的文件", symbol: IndexActionSymbol.save, style: .icon) {
        [weak self] in
        guard let self else { return }
        session.saveDecodedPayload(client: .sheet(outputPanel: fileOutputPanelClient)) { [weak self] in
            self?.toastCenter?.show(ToolFeedbackCopy.savedFile, tone: .success)
        }
    }
    private lazy var resultPanel = ToolPanelView("解码结果", content: result, accessory: saveFile)
    private var displayedDirection: Base64FileWorkflowDirection?

    init(workspace: Base64FileWorkflowSession) {
        session = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("Base64 文件", subtitle: "将文件编码为 Base64 / Data URL，或从 Base64 解码回文件。",
                                semantic: .base64FileWorkspace)
        view = page
        page.addSection(direction, height: direction.intrinsicContentSize.height)
        page.addSection(bench)
        picker.singleFile({ [session] in session.readSelectedFile(from: $0) }, reject: { [session] in session.rejectMultipleSourceFileDrop() })
        shortOutput.font = ToolFonts.monoCaption
        shortOutput.lineBreakMode = .byCharWrapping
        shortOutput.textColor = ToolPalette.textSecondary
        encoded.addSubview(shortOutput)
        encoded.addSubview(empty)
        encoded.inline = shortOutput
        encoded.addSubview(note)
        editor.inputPolicy = .init(maxUTF8Bytes: Base64FileWorkflowSession.editableReverseInputByteLimit,
                                   undoLevels: Base64FileWorkflowSession.reverseInputUndoLevels,
                                   onRejectedInput: { [session] in session.rejectReverseInputLimit(maxBytes: $0.maxUTF8Bytes) })
        session.objectWillChange.debounce(for: .zero, scheduler: RunLoop.main).sink { [weak self] in
            self?.refresh()
        }.store(in: &observations)
        refresh()
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        if isViewLoaded { refresh() }
    }

    private func copyFullOutput() {
        var client = Base64FileWorkflowClient()
        if let name = pasteboard?.name {
            client.pasteboard.write = { data in
                let board = NSPasteboard(name: name)
                board.clearContents()
                return board.setData(data, forType: .string)
            }
        }
        session.copyFullOutput(client: client) { [weak self] in
            self?.toastCenter?.show(ToolFeedbackCopy.copied, tone: .success)
            self?.copyOutput.confirmCopy()
        }
    }

    private var projection: Base64FileWorkspaceProjection {
        Base64FileWorkspaceProjection.make(
            selectedFile: session.selectedFile,
            outputMode: session.outputMode,
            outputPreview: session.outputPreview,
            isReadingFile: session.isReadingFile,
            isPreparingOutput: session.isPreparingOutput,
            fileError: session.fileError,
            reverseInput: session.reverseInput,
            decodedPayload: session.decodedPayload,
            reverseError: session.reverseError,
            isDecoding: session.isDecoding,
            hasPreviewImage: session.previewImage != nil,
            inlinePreviewCharacterLimit: Base64FileLayout.inlinePreviewCharacterLimit,
            previewImageByteLimit: Base64FileWorkflow.previewImageByteLimit
        )
    }

    private func refresh() {
        let encoding = session.direction == .encode
        let live = entryGeneration > 0
        let state = projection
        let changed = displayedDirection != session.direction
        if changed {
            direction.select(session.direction.rawValue, reduceMotion: reduceMotion || !live)
            bench.replace(encoding ? [sourcePanel, encodedPanel] : [inputPanel, resultPanel], decoding: !encoding)
            if displayedDirection != nil { settleContent(bench) }
            displayedDirection = session.direction
        }
        output.setLive(live && encoding)
        editor.textView.isEditable = live && !encoding
        editor.textView.isSelectable = live && !encoding
        picker.acceptsDrops = live && encoding
        picker.display(session, help: state.filePickerHelp, active: live && encoding)
        if encoding { showEncoding(state) } else { showDecoding(state) }
        bench.needsLayout = true
    }

    private func showEncoding(_ state: Base64FileWorkspaceProjection) {
        clearFile.isEnabled = !state.fileClearDisabled
        clearFile.isHidden = state.fileClearDisabled
        source.showError(session.fileError)
        source.footer(state.sourceStatus, "源文件不会被修改")
        mode.select(session.outputMode.rawValue, reduceMotion: reduceMotion || entryGeneration == 0)
        for tray in mode.subviews {
            for case let button as ToolActionButton in tray.subviews { button.isEnabled = !session.isReadingFile }
        }
        let truncated = session.outputPreview?.isTruncated == true
        let text = session.outputPreview?.visibleText ?? ""
        let count = state.outputCharacterCount
        outputCount.stringValue = "\(count) 字符" + (truncated ? "（已截断）" : "")
        outputCount.setAccessibilityLabel(truncated ? "输出共 \(count) 字符，当前为截断预览，复制或保存会使用完整输出" : "输出共 \(count) 字符")
        outputCount.toolTip = truncated ? "当前只显示前后片段，复制或保存会使用完整输出" : "输出字符数"
        outputCount.isHidden = session.selectedFile == nil
        for button in [preview, copyOutput, saveOutput] {
            button.isHidden = session.selectedFile == nil
            button.isEnabled = session.selectedFile != nil && session.outputPreview != nil
                && session.outputAction == nil && !session.isPreparingOutput && !session.isReadingFile
        }
        preview.setActivity(session.outputAction == .sending, label: "在解码结果中预览", busyLabel: "正在准备解码预览")
        copyOutput.setActivity(session.outputAction == .copying, label: "复制完整输出", busyLabel: "正在复制完整输出")
        saveOutput.setActivity(session.outputAction == .saving, label: "保存完整输出", busyLabel: "正在保存完整输出")
        outputHeader.needsLayout = true
        encodedPanel.needsLayout = true
        let scrolls = state.encodedOutputUsesBoundedScrolling
        output.display(scrolls ? text : "")
        output.isHidden = !scrolls
        shortOutput.stringValue = scrolls ? "" : text
        shortOutput.isHidden = text.isEmpty || scrolls
        empty.isHidden = !text.isEmpty
        empty.display(session.selectedFile == nil ? "选择文件后生成" : "输出预览将显示在这里", title: "等待输入", icon: "doc.fill")
        note.isHidden = !truncated
        encoded.placeholder = empty
        encoded.notice = truncated ? note : nil
        encoded.footer(state.encodedOutputStatus, state.encodedOutputSizeSummary)
    }

    private func showDecoding(_ state: Base64FileWorkspaceProjection) {
        editor.display(session.reverseInput)
        inputCount.stringValue = IndexInputCountPresentation.characters.label(for: session.reverseInput)
        decode.isEnabled = !session.isDecoding && session.reverseInput.contains { !$0.isWhitespace }
        decode.setActivity(session.decodeActivity == .manualInput, label: "解码输入", busyLabel: "正在解码输入")
        importText.isEnabled = !session.isDecoding
        importText.setActivity(session.decodeActivity == .encodedTextImport, label: "导入编码文本文件", busyLabel: "正在导入编码文本文件")
        clearText.isEnabled = !state.reverseClearDisabled
        clearText.setActionLabel("清空 Base64 输入和解码结果")
        inputHeader.needsLayout = true
        inputPanel.needsLayout = true
        input.showError(session.reverseError)
        input.footer(.init(text: "自动检测 Base64 与 Data URL", tone: .none), "支持导入编码文本文件")
        saveFile.isHidden = session.decodedPayload == nil
        saveFile.isEnabled = session.decodedPayload != nil && !session.isSavingDecoded
        saveFile.setActivity(session.isSavingDecoded, label: "保存解码后的文件", busyLabel: "正在保存解码后的文件")
        file.display(session, projection: state)
        result.footer(state.decodedResultStatus, session.decodedPayload == nil ? "解码后显示文件信息" : "保存前可修改文件名")
    }
}

private extension Base64FileStatusToneKind {
    var color: NSColor {
        switch self {
        case .none: ToolPalette.textSecondary
        case .accent: ToolPalette.accent
        case .success: ToolPalette.success
        case .failure: ToolPalette.error
        }
    }
}

private final class Base64FileHeader: ToolSurface {
    init(_ views: [NSView]) {
        super.init(frame: .zero)
        views.forEach { addSubview($0) }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let width = subviews.filter { !$0.isHidden }.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + 4 }
        return NSSize(width: max(0, width - 4), height: 30)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for item in subviews where !item.isHidden {
            let size = item.intrinsicContentSize
            item.frame = CGRect(origin: CGPoint(x: x, y: bounds.midY - size.height / 2), size: size)
            x += size.width + 4
        }
    }
}

private final class Base64FileWorkbench: ToolSurface {
    private let scroll = NSScrollView()
    private let stack = ToolSurface()
    private var panes = [NSView]()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = stack
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var decoding = false

    func replace(_ panes: [NSView], decoding: Bool) {
        self.decoding = decoding
        self.panes = panes
        stack.subviews = panes
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard panes.count == 2 else { return }
        scroll.frame = bounds
        let width = scroll.contentSize.width
        let gap = Base64FileWorkbenchLayoutPolicy.columnSpacing
        if let widths = Base64FileWorkbenchLayoutPolicy().columnWidths(for: width) {
            let h = max(scroll.contentSize.height, Base64FileWorkbenchLayoutPolicy.minimumHorizontalHeight)
            stack.frame.size = NSSize(width: width, height: h)
            panes[0].frame = CGRect(x: 0, y: 0, width: widths.leading, height: h)
            panes[1].frame = CGRect(x: widths.leading + gap, y: 0, width: widths.trailing, height: h)
        } else {
            let leading = max(Base64FileWorkbenchLayoutPolicy.minimumStackedPaneHeight,
                              ToolPanelView.height(forContent: Base64FileLayout.primaryContentMinHeight + 37))
            let trailing = max(leading, scroll.contentSize.height - leading - gap,
                               decoding ? Base64FileWorkbenchLayoutPolicy.minimumHorizontalHeight : 0)
            stack.frame.size = NSSize(width: width, height: leading + gap + trailing)
            panes[0].frame = CGRect(x: 0, y: 0, width: width, height: leading)
            panes[1].frame = CGRect(x: 0, y: leading + gap, width: width, height: trailing)
        }
    }
}

private final class Base64FilePane: ToolDiagnosticPanelContent {
    let body: NSView
    var placeholder: ToolResultStatus?
    var inline: ToolResultLabel?
    var notice: NSTextField?
    private let status = NSTextField.toolLabel("", font: ToolFonts.caption())
    private let detail = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)

    init(_ body: NSView) {
        self.body = body
        super.init(frame: .zero)
        [body, status, detail].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func footer(_ state: Base64FilePanelStatusProjection, _ hint: String) {
        status.stringValue = state.text
        status.textColor = state.tone.color
        status.toolTip = state.text
        detail.stringValue = hint
        detail.toolTip = hint
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let y = max(0, bounds.height - 24)
        let trailing = min(w * 0.5, detail.intrinsicContentSize.width)
        status.frame = CGRect(x: 0, y: y + 6, width: max(0, w - trailing - 8), height: 18)
        detail.frame = CGRect(x: w - trailing, y: y + 6, width: trailing, height: 18)
        let h = max(0, y - Base64FileLayout.footerTopSpacing)
        notice?.frame = CGRect(x: 0, y: h - 20, width: w, height: 20)
        body.frame = CGRect(x: 0, y: diagnosticHeight, width: w, height: max(0, h - diagnosticHeight - (notice == nil ? 0 : 24)))
        placeholder?.frame = body.frame
        if let inline, !inline.isHidden {
            inline.preferredMaxLayoutWidth = max(1, w - 24)
            inline.frame = CGRect(x: 12, y: 12, width: max(0, w - 24), height: inline.intrinsicContentSize.height)
        }
    }
}

private final class Base64FilePicker: IndexDropZone {
    private let action: () -> Void
    private let icon = NSImageView()
    private let progress = NSProgressIndicator()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
    private let hint = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private var delay: Task<Void, Never>?
    private var reading = false

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
        icon.contentTintColor = ToolPalette.textSecondary
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.large, weight: .regular)
        progress.style = .spinning
        progress.isDisplayedWhenStopped = false
        titleLabel.font = ToolFonts.bodyMedium()
        titleLabel.lineBreakMode = .byCharWrapping
        for label in [titleLabel, detail, hint] { label.alignment = .center }
        [icon, progress, titleLabel, detail, hint].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ session: Base64FileWorkflowSession, help: String, active: Bool) {
        let file = session.selectedFile
        toolTip = active ? help : nil
        setAccessibilityLabel(help)
        setAccessibilityEnabled(active && !session.isReadingFile)
        icon.image = LucideIconRenderer.templateImage(symbol: file == nil ? "doc.badge.plus" : "doc.fill", pointSize: 22)
        titleLabel.stringValue = file?.fileName ?? "选择或拖入文件"
        detail.stringValue = file.map { "\(ByteSizeFormatter.format(bytes: $0.byteCount)) · \($0.mimeType)" } ?? ""
        hint.stringValue = file == nil ? "普通文件 · 50 MB 以内" : "点击更换，或拖入另一个 50 MB 以内的文件"
        needsLayout = true
        guard reading != (session.isReadingFile && active) else { return }
        reading = session.isReadingFile && active
        delay?.cancel()
        progress.stopAnimation(nil)
        icon.isHidden = false
        if reading {
            delay = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Base64FileLayout.fileReadProgressDelay)
                guard !Task.isCancelled, let self, reading else { return }
                icon.isHidden = true
                progress.startAnimation(nil)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { _ = accessibilityPerformPress() }
    override var acceptsFirstResponder: Bool { acceptsDrops && !reading }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.specialKey == .carriageReturn { _ = accessibilityPerformPress() }
        else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool {
        guard acceptsDrops, !reading, window != nil else { return false }
        action()
        return true
    }

    private lazy var dashedBorderLayer: CAShapeLayer = {
        let shape = CAShapeLayer()
        shape.fillColor = nil
        shape.lineDashPattern = [4, 4]
        shape.lineWidth = 1
        layer?.addSublayer(shape)
        return shape
    }()

    override func updateLayer() {
        super.updateLayer()
        var strokeCG: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            strokeCG = ToolPalette.strongBorder.cgColor
        }
        dashedBorderLayer.strokeColor = strokeCG
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dashedBorderLayer.frame = bounds
        dashedBorderLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
        let w = max(1, bounds.width - 24)
        titleLabel.preferredMaxLayoutWidth = w
        let nameHeight = min(max(18, titleLabel.intrinsicContentSize.height), max(18, bounds.height - 88))
        let y = max(0, bounds.midY - (nameHeight + (detail.stringValue.isEmpty ? 56 : 78)) / 2)
        icon.frame = CGRect(x: bounds.midX - 14, y: y, width: 28, height: 28)
        progress.frame = icon.frame
        titleLabel.frame = CGRect(x: 12, y: y + 34, width: w, height: nameHeight)
        detail.frame = CGRect(x: 12, y: titleLabel.frame.maxY + 6, width: w, height: 16)
        hint.frame = CGRect(x: 12, y: (detail.stringValue.isEmpty ? titleLabel : detail).frame.maxY + 6, width: w, height: 16)
    }
}

private final class Base64DecodedFile: ToolSurface {
    private let preview = NSImageView()
    private let notice = ToolResultStatus()
    private let field: ToolInputView
    private let label = NSTextField.toolLabel("文件名", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
    private let reset: ToolActionButton
    private var rows = [(NSTextField, NSTextField)]()

    init(_ session: Base64FileWorkflowSession) {
        field = ToolInputView("文件名") { session.outputFileName = $0 }
        reset = ToolActionButton("重置文件名", symbol: IndexActionSymbol.reset, style: .icon, action: { [session] in session.resetOutputFileName() })
        super.init(frame: .zero)
        preview.imageScaling = .scaleProportionallyUpOrDown
        [preview, notice, label, field, reset].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ session: Base64FileWorkflowSession, projection: Base64FileWorkspaceProjection) {
        let exists = session.decodedPayload != nil
        preview.image = session.previewImage
        preview.isHidden = session.isDecoding || session.previewImage == nil
        notice.isHidden = !preview.isHidden
        if session.isDecoding {
            notice.display("正在解析输入…", busy: true)
        } else if let text = projection.decodedPreviewNoticeText {
            notice.display(text, icon: "photo")
        } else if exists {
            notice.display(projection.decodedPreviewDetail ?? "", title: session.outputFileName, icon: "doc")
        } else {
            notice.display("支持 Base64 与 Data URL", title: "解码后显示文件预览", icon: "doc")
        }
        while rows.count > projection.reverseRows.count {
            let row = rows.removeLast()
            row.0.removeFromSuperview()
            row.1.removeFromSuperview()
        }
        for (index, item) in projection.reverseRows.enumerated() {
            if index == rows.count {
                let key = NSTextField.toolLabel("", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
                let value = NSTextField.toolLabel("", font: ToolFonts.monoLabel)
                value.isSelectable = true
                addSubview(key)
                addSubview(value)
                rows.append((key, value))
            }
            rows[index].0.stringValue = item.label
            rows[index].1.stringValue = item.value
            rows[index].1.textColor = item.tone == .none ? ToolPalette.textPrimary : item.tone.color
        }
        field.display(session.outputFileName)
        field.isHidden = !exists
        label.isHidden = !exists
        reset.isHidden = !exists
        reset.isEnabled = session.outputFileName != session.defaultOutputFileName
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let h = min(Base64FileLayout.decodedPreviewHeight, max(0, bounds.height - (field.isHidden ? 0 : 132)))
        preview.frame = CGRect(x: 0, y: 0, width: width, height: h)
        notice.frame = preview.frame
        var y = h + 11
        for row in rows {
            row.0.frame = CGRect(x: 0, y: y, width: 74, height: 18)
            row.1.frame = CGRect(x: 82, y: y, width: max(0, width - 82), height: 18)
            y += 24
        }
        label.frame = CGRect(x: 0, y: y + 16, width: 44, height: 18)
        field.frame = CGRect(x: 53, y: y + 6, width: max(0, width - 86), height: ToolMetrics.ControlHeight.field38)
        reset.frame = CGRect(x: width - 24, y: y + 13, width: 24, height: 24)
    }
}
