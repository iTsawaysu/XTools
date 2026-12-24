import AppKit
import XToolsCore

/// 转换工具共享同一对编辑器。文本编码使用带模式的整栏，安全工具的操作各在对应面板内。
final class ToolTextConversionView: ToolSurface {
    let editor: ToolTextEditor
    var outputView: NSTextView { output.textView }
    let workspaceSemantic: IndexWorkspaceSemantic
    private let output: ToolTextOutput
    private let inputTitle = ToolConversionTitle("STDIN")
    private let outputTitle = ToolConversionTitle("STDOUT")
    private let count = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textTertiary)
    private let progress = NSTextField.toolLabel("", font: ToolFonts.body, color: ToolPalette.textSecondary)
    private let spinner = NSProgressIndicator()
    private let inputBackground = ToolSurface()
    private let outputBackground = ToolSurface()
    private let leadingControl: NSView?
    private let inputCount: IndexInputCountPresentation
    private let clear: ToolActionButton
    private weak var owner: ToolPageController?
    private lazy var copy: ToolActionButton = ToolActionButton(
        "复制", symbol: leadingControl == nil ? IndexActionSymbol.copy : nil,
        style: leadingControl == nil ? .icon : .secondary
    ) { [weak self] in
        guard let self, self.live else { return }
        self.owner?.copyText(self.result, from: self.copy)
    }
    private var live = false
    private var result = ""
    private var message: String?
    private var rejection: String?
    private let diagnostic = ToolDiagnosticPanelContent()
    private var dismissImport: ToolActionButton?

    init(owner: ToolPageController, inputTitle: String, outputTitle: String, placeholder: String,
         semantic: IndexWorkspaceSemantic = .copyTransformWorkspace,
         inputCount: IndexInputCountPresentation = .characters,
         inputRenderingMode: IndexTextAreaRenderingMode? = nil, leadingControl: NSView? = nil,
         onEdit: @escaping (String) -> Void, onClear: @escaping () -> Void) {
        self.owner = owner
        self.inputCount = inputCount
        self.leadingControl = leadingControl
        workspaceSemantic = semantic
        editor = ToolTextEditor(placeholder: placeholder, semantic: semantic, renderingMode: inputRenderingMode, onEdit: onEdit)
        output = ToolTextOutput(placeholder: IndexEmptyStateCopy.outputWillShowHere, semantic: semantic)
        clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .quiet) { [weak editor] in
            editor?.clear()
            onClear()
        }
        super.init(frame: .zero)
        for panel in [inputBackground, outputBackground] {
            panel.fill = ToolPalette.panelBackground
            panel.stroke = .clear
            panel.strokeWidth = 0
            panel.radius = IndexPanelMetrics.cornerRadius
            addSubview(panel)
        }
        addSubview(diagnostic)
        for item in [self.inputTitle, self.outputTitle, count, clear, copy, editor, output, progress, spinner] as [NSView] {
            addSubview(item)
        }
        if let leadingControl {
            addSubview(leadingControl)
            outputBackground.isHidden = true
            copy.keyEquivalentModifierMask = [.command, .shift]
            copy.setAccessibilityHelp("复制全部 (⇧⌘C)")
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        progress.isHidden = true
        output.display("")
        setTitles(input: inputTitle, output: outputTitle, placeholder: placeholder)
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setTitles(input: String, output: String, placeholder: String) {
        inputTitle.title.stringValue = input
        outputTitle.title.stringValue = output
        editor.textView.setAccessibilityLabel(input)
        outputView.setAccessibilityLabel(output)
        editor.setPlaceholder(placeholder)
        needsLayout = true
    }

    func setLive(_ live: Bool) {
        self.live = live
        editor.textView.isEditable = live
        editor.textView.isSelectable = live
        output.setLive(live && progress.isHidden)
        if leadingControl != nil { copy.keyEquivalent = live ? "c" : "" }
        updateProgress()
    }

    func display(input: String, output: String, error: String? = nil, processing: String? = nil, clearDisabled: Bool) {
        editor.display(input)
        count.stringValue = input.isEmpty ? "" : inputCount.label(for: input)
        clear.isEnabled = !clearDisabled
        if !ExactUTF8Identity.isExactlyEqual(result, output) {
            result = output
            copy.resetCopyFeedback()
            self.output.display(output)
        }
        copy.isEnabled = !output.isEmpty
        if progress.isHidden != (processing == nil) {
            progress.isHidden = processing == nil
            self.output.setLive(live && processing == nil)
            self.output.setPlaceholder(processing == nil ? IndexEmptyStateCopy.outputWillShowHere : "")
            outputView.enclosingScrollView?.isHidden = processing != nil
            updateProgress()
        }
        if let processing { progress.stringValue = processing }
        if message != error {
            message = error
            updateDiagnostic()
        }
        needsLayout = true
    }

    private func updateProgress() {
        if live && !progress.isHidden {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    func displayImportRejection(_ rejection: IndexDroppedTextRejection?, dismiss: @escaping () -> Void) {
        self.rejection = rejection?.message
        dismissImport?.removeFromSuperview()
        dismissImport = nil
        if rejection != nil {
            let close = ToolActionButton("关闭导入提示", symbol: "xmark", style: .icon, action: dismiss)
            addSubview(close)
            dismissImport = close
        }
        updateDiagnostic()
    }

    private func updateDiagnostic() {
        diagnostic.showError(rejection ?? message)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let unified = leadingControl != nil
        let gutter: CGFloat = unified ? ToolMetrics.Spacing.sm : ToolMetrics.Spacing.md
        let width = max(0, (bounds.width - gutter) / 2)
        let row = unified ? ToolMetrics.ControlHeight.bar44 : IndexPanelMetrics.headerHeight
        let inset = unified ? ToolMetrics.Spacing.md : IndexPanelMetrics.contentPadding
        let errorHeight = diagnostic.diagnosticHeight
        let top = unified || errorHeight == 0 ? 0 : errorHeight + 8
        let left = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        let right = left.offsetBy(dx: width + gutter, dy: 0)
        inputBackground.frame = unified ? bounds : left
        outputBackground.frame = right
        let bannerY = unified ? row : 0
        diagnostic.frame = NSRect(x: unified ? inset : 0, y: bannerY, width: max(0, bounds.width - (unified ? 2 * inset : 0) - (dismissImport == nil ? 0 : 32)), height: errorHeight)
        dismissImport?.frame = NSRect(x: bounds.width - (unified ? inset + 24 : 28), y: bannerY + 6, width: 24, height: 24)
        let y = top + row + (unified ? (errorHeight > 0 ? errorHeight + ToolMetrics.Spacing.sm : 0) : 0)
        let half = max(0, width - (unified ? inset : inset * 2))
        editor.frame = NSRect(x: inset, y: y, width: half, height: max(0, bounds.height - inset - y))
        output.frame = NSRect(x: right.minX + (unified ? 0 : inset), y: y, width: half, height: editor.frame.height)

        func place(_ child: NSView, at x: CGFloat) {
            let size = child.intrinsicContentSize
            child.frame = NSRect(origin: NSPoint(x: x, y: top + (row - size.height) / 2), size: size)
        }
        place(copy, at: bounds.width - inset - copy.intrinsicContentSize.width)
        place(clear, at: (unified ? copy.frame.minX - 6 : left.maxX - inset) - clear.intrinsicContentSize.width)
        let inputX = inset
        let controlWidth = leadingControl.map { $0.intrinsicContentSize.width + 6 } ?? 0
        let titleWidth = inputTitle.intrinsicContentSize.width
        inputTitle.isHidden = unified && inputX + titleWidth + controlWidth > right.minX
        place(inputTitle, at: inputX)
        if let leadingControl { place(leadingControl, at: inputTitle.isHidden ? inputX : inputTitle.frame.maxX + 6) }
        let inputEnd = leadingControl?.frame.maxX ?? inputTitle.frame.maxX
        let countX = unified ? inputEnd + 6 : clear.frame.minX - 8 - count.intrinsicContentSize.width
        place(count, at: countX)
        count.isHidden = count.stringValue.isEmpty || countX < inputEnd || (unified && count.frame.maxX > right.minX)
        place(outputTitle, at: max(output.frame.minX, inputEnd + 6))
        outputTitle.isHidden = outputTitle.frame.maxX > (unified ? clear.frame.minX : copy.frame.minX) - 6

        let size = progress.intrinsicContentSize
        progress.frame = NSRect(origin: NSPoint(x: output.frame.midX - size.width / 2 + 12,
                                                y: output.frame.midY - size.height / 2), size: size)
        spinner.frame = NSRect(x: progress.frame.minX - 22, y: output.frame.midY - 8, width: 16, height: 16)
    }
}

/// 栏头标题：保持干净中文标题，不强加 STDIN/STDOUT 胶囊标签。
final class ToolConversionTitle: ToolSurface {
    let title = NSTextField.toolLabel("", font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)

    init(_ tag: String = "") {
        _ = tag
        super.init(frame: .zero)
        addSubview(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: title.toolFittingSize.width, height: 20)
    }

    override func layout() {
        super.layout()
        let size = title.toolFittingSize
        title.frame = NSRect(x: 0, y: 10 - size.height / 2, width: size.width, height: size.height)
    }
}
