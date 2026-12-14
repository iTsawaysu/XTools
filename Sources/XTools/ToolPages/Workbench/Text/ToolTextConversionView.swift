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
    private let divider = ToolSurface()
    private var hoverPanes: [ConversionPaneHover] = []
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
        clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary) { [weak editor] in
            editor?.clear()
            onClear()
        }
        super.init(frame: .zero)
        for panel in [inputBackground, outputBackground] {
            panel.fill = ToolPalette.panelBackground
            panel.stroke = ToolPalette.border
            panel.radius = IndexPanelMetrics.cornerRadius
            panel.wantsLayer = true
            let shadow = NSShadow()
            shadow.shadowColor = ToolPalette.panelShadow
            shadow.shadowBlurRadius = ToolTheme.Shadow.panel.radius
            shadow.shadowOffset = NSSize(width: 0, height: -ToolTheme.Shadow.panel.y)
            panel.shadow = shadow
            addSubview(panel)
        }
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        divider.setAccessibilityElement(false)
        addSubview(divider)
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
        let panes: [ToolSurface] = leadingControl == nil ? [inputBackground, outputBackground] : [editor, output]
        for background in panes {
            let hover = ConversionPaneHover(background: background)
            hoverPanes.append(hover)
            addSubview(hover)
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
        for pane in hoverPanes { pane.setLive(live, reduceMotion: owner?.reduceMotion ?? false) }
        editor.textView.isEditable = live
        editor.textView.isSelectable = live
        output.setLive(live && progress.isHidden)
        if leadingControl != nil { copy.keyEquivalent = live ? "c" : "" }
        updateProgress()
    }

    func display(input: String, output: String, error: String? = nil, processing: String? = nil, clearDisabled: Bool) {
        editor.display(input)
        count.stringValue = inputCount.label(for: input)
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
        inputBackground.stroke = leadingControl != nil && message != nil
            ? ToolPalette.error.withAlphaComponent(0.55)
            : ToolPalette.border
        inputBackground.strokeWidth = leadingControl != nil && message != nil ? 1 : 0.5
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let unified = leadingControl != nil
        let gutter: CGFloat = unified ? ToolMetrics.Spacing.sm : 12
        let width = max(0, (bounds.width - gutter) / 2)
        let row = unified ? ToolMetrics.ControlHeight.bar44 : IndexPanelMetrics.headerHeight
        let inset = unified ? ToolMetrics.Spacing.md : IndexPanelMetrics.contentPadding
        let errorHeight = diagnostic.diagnosticHeight
        let top = unified || errorHeight == 0 ? 0 : errorHeight + 8
        let left = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        let right = left.offsetBy(dx: width + gutter, dy: 0)
        inputBackground.frame = unified ? bounds : left
        outputBackground.frame = right
        divider.frame = unified ? NSRect(x: 0, y: row - 0.5, width: bounds.width, height: 0.5)
                                : NSRect(x: bounds.midX - 0.25, y: top, width: 0.5, height: left.height)
        let bannerY = unified ? row : 0
        diagnostic.frame = NSRect(x: 0, y: bannerY, width: max(0, bounds.width - (dismissImport == nil ? 0 : 32)), height: errorHeight)
        dismissImport?.frame = NSRect(x: bounds.width - 28, y: bannerY + 6, width: 24, height: 24)
        let y = top + row + (unified ? errorHeight + ToolMetrics.Spacing.sm : inset)
        let half = max(0, width - (unified ? inset : inset * 2))
        editor.frame = NSRect(x: inset, y: y, width: half, height: max(0, bounds.height - inset - y))
        output.frame = NSRect(x: right.minX + (unified ? 0 : inset), y: y, width: half, height: editor.frame.height)

        for pane in hoverPanes { pane.frame = pane.background.frame }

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
        count.isHidden = countX < inputEnd || (unified && count.frame.maxX > right.minX)
        place(outputTitle, at: max(output.frame.minX, inputEnd + 6))
        outputTitle.isHidden = outputTitle.frame.maxX > (unified ? clear.frame.minX : copy.frame.minX) - 6

        let size = progress.intrinsicContentSize
        progress.frame = NSRect(origin: NSPoint(x: output.frame.midX - size.width / 2 + 12,
                                                y: output.frame.midY - size.height / 2), size: size)
        spinner.frame = NSRect(x: progress.frame.minX - 22, y: output.frame.midY - 8, width: 16, height: 16)
    }
}

final class ToolConversionTitle: ToolSurface {
    let title = NSTextField.toolLabel("", font: ToolFonts.bodyMedium(), color: ToolPalette.textSecondary)
    private let badge = ToolSurface()
    private let tagLabel: NSTextField

    init(_ tag: String) {
        tagLabel = .toolLabel(tag, font: ToolFonts.keycap, color: ToolPalette.accent)
        super.init(frame: .zero)
        badge.fill = ToolPalette.accentSoft
        badge.radius = 9
        badge.addSubview(tagLabel)
        addSubview(badge)
        addSubview(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 20 + tagLabel.toolFittingSize.width + title.toolFittingSize.width, height: 20)
    }

    override func layout() {
        super.layout()
        let size = tagLabel.toolFittingSize
        badge.frame = NSRect(x: 0, y: 1, width: size.width + 14, height: 18)
        tagLabel.frame = NSRect(origin: NSPoint(x: 7, y: 9 - size.height / 2), size: size)
        let height = title.toolFittingSize.height
        title.frame = NSRect(x: badge.frame.maxX + 6, y: 10 - height / 2,
                             width: title.toolFittingSize.width, height: height)
    }
}


/// 只绘制卡片的悬停效果，鼠标选择、拖放和辅助功能始终交给下方编辑器。
final class ConversionPaneHover: ToolSurface {
    let background: ToolSurface
    private var live = false
    private var reduceMotion = false

    init(background: ToolSurface) {
        self.background = background
        super.init(frame: .zero)
        wantsLayer = true
        radius = background.radius
        fill = ToolPalette.hoverFill
        stroke = ToolPalette.strongBorder
        strokeWidth = 1
        setAccessibilityElement(false)
        background.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil
        ))
        displayHover(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { if live { displayHover(true) } }
    override func mouseExited(with event: NSEvent) { displayHover(false) }

    func setLive(_ live: Bool, reduceMotion: Bool) {
        self.live = live
        self.reduceMotion = reduceMotion
        if !live { displayHover(false) }
    }

    private func displayHover(_ hovered: Bool) {
        let shadow = NSShadow()
        let recipe = hovered ? ToolTheme.Shadow.paneHoverLifted : ToolTheme.Shadow.paneHoverResting
        shadow.shadowColor = hovered ? ToolPalette.paneHoverShadowLifted : ToolPalette.paneHoverShadowResting
        shadow.shadowBlurRadius = recipe.radius
        shadow.shadowOffset = NSSize(width: 0, height: -recipe.y)
        background.shadow = shadow
        let opacity: CGFloat = hovered ? 1 : 0
        if live && !reduceMotion && !ToolMotion.systemReduceMotionEnabled {
            ToolMotion.AppKitPreset.paneHover(hovered).animate {
                animator().alphaValue = opacity
            }
        } else { alphaValue = opacity }
    }
}
