import AppKit
import Combine
import XToolsCore

enum IndexFormatWorkbenchAction {
    case format
    case convert

    var labels: (title: String, running: String, stale: String) {
        switch self {
        case .format:
            (title: "格式化", running: "正在格式化…", stale: "输入已更改，请重新格式化。")
        case .convert:
            (title: "转换", running: "正在转换…", stale: "输入已更改，请重新转换。")
        }
    }
}

/// 格式化、Docker 和 HTML 转换共享固定双栏。诊断只占用独立的一行，不重建编辑器或切换焦点。
final class IndexFormatWorkbench: ToolHubContent {
    let editor: ToolTextEditor
    let outputFileName: String
    private(set) var isLive = false
    var reduceMotion: Bool { owner?.reduceMotion == true || ToolMotion.systemReduceMotionEnabled }
    var reduceTransparency: Bool {
        get { outputSurface.reduceTransparency }
        set { outputSurface.reduceTransparency = newValue }
    }
    override var initialFocus: NSView? { editor.textView }
    private weak var owner: ToolPageController?
    private let action: IndexFormatWorkbenchAction
    private let leadingControls: [NSView]
    private let outputControl: NSView?
    private let inputTitle = ToolConversionTitle("STDIN")
    private let outputTitle = ToolConversionTitle("STDOUT")
    private let outputSurface: IndexOutputSurface
    private let status = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.accent)
    private let spinner = NSProgressIndicator()
    private let divider = ToolSurface()
    private let clear: ToolActionButton
    private let save: ToolSaveButton?
    private let primary: ToolActionButton?
    private var output = ""
    private var refreshing = false
    private var refresh: ((IndexFormatWorkbench) -> Void)?
    private lazy var copy: ToolActionButton = ToolActionButton("复制", style: .secondary) { [weak self] in
        guard let self, self.isLive else { return }
        self.owner?.copyText(self.output, from: self.copy)
    }
    private var hovers: [ConversionPaneHover] = []
    private let outputPulse = CALayer()
    private var errorTinted = false
    private let diagnostic: IndexDiagnosticBanner
    private var diagnosticNavigationToken = 0
    private var currentMessage: String?
    private var currentDetail: FormatDiagnostic?
    private var currentTone: ToolFeedbackTone = .error
    private var currentMarker: IndexTextAreaDiagnosticMarker?
    private let droppedFile = IndexDroppedTextFile()
    private let onDrop: (String) -> Void
    private var fresh = true
    private var running = false

    init(owner: ToolPageController, inputPlaceholder: String = "", action: IndexFormatWorkbenchAction = .format,
         leadingControls: [NSView] = [], outputControl: NSView? = nil,
         onEdit: @escaping (String) -> Void, onFormat: (() -> Void)? = nil, onClear: @escaping () -> Void,
         showsOutputSave: Bool = false, outputFileName: String = "output.txt") {
        self.owner = owner
        self.action = action
        self.leadingControls = leadingControls
        self.outputControl = outputControl
        self.outputFileName = outputFileName
        editor = ToolTextEditor(placeholder: inputPlaceholder, semantic: .structuredEditorTransform,
                                lineNumbers: true) { [weak droppedFile] value in
            if droppedFile?.rejection != nil { droppedFile?.dismissRejection() }
            onEdit(value)
        }
        outputSurface = IndexOutputSurface(owner: owner)
        diagnostic = IndexDiagnosticBanner(owner: owner)
        save = showsOutputSave ? ToolSaveButton(owner: owner, fileName: outputFileName) : nil
        clear = ToolActionButton("清空", symbol: IndexActionSymbol.clear, style: .secondary) { [weak editor, weak droppedFile] in
            droppedFile?.invalidate()
            droppedFile?.dismissRejection()
            editor?.clear()
            onClear()
        }
        primary = onFormat.map { ToolActionButton(action.labels.title, style: .primary, keycap: "⌘↩", action: $0) }
        onDrop = { text in
            onEdit(text)
            onFormat?()
        }
        super.init(frame: .zero)
        wantsLayer = true
        radius = ToolMetrics.CornerRadius.panel
        fill = ToolPalette.panelBackground
        strokeWidth = 1
        layer?.cornerRadius = radius
        layer?.borderWidth = strokeWidth
        setErrorState(false)
        outputPulse.opacity = 0
        outputPulse.cornerRadius = ToolMetrics.CornerRadius.field
        outputPulse.borderWidth = 1
        outputPulse.zPosition = 1
        layer?.addSublayer(outputPulse)
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        inputTitle.title.stringValue = "输入"
        outputTitle.title.stringValue = "输出"
        editor.textView.setAccessibilityLabel("输入")
        editor.textView.sharedDroppedFile = droppedFile
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        copy.setAccessibilityHelp("复制全部 (⇧⌘C)")
        copy.keyEquivalentModifierMask = [.command, .shift]
        primary?.setActionLabel("\(action.labels.title)（⌘↩）")
        for view in [inputTitle, outputTitle, status, spinner, divider, clear, copy, diagnostic, editor, outputSurface] as [NSView] {
            addSubview(view)
        }
        for control in leadingControls { addSubview(control) }
        if let outputControl { addSubview(outputControl) }
        if let save { addSubview(save) }
        if let primary { addSubview(primary) }
        for view in [editor, outputSurface] as [ToolSurface] {
            let hover = ConversionPaneHover(background: view)
            addSubview(hover)
            hovers.append(hover)
        }
        droppedFile.$rejection.sink { [weak self] in self?.showDiagnostic(rejection: $0) }.store(in: &observations)
        droppedFile.$isDropTargeted.removeDuplicates().sink { [weak editor] active in
            editor?.fill = active ? ToolPalette.selectionFill : ToolPalette.editorBackground
            editor?.stroke = active ? ToolPalette.accentBorder : ToolPalette.border
            editor?.strokeWidth = active ? 1 : 0.5
        }.store(in: &observations)
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 合并渲染要等到下一轮，旧结果的导出权限则必须在本轮撤销。
    func invalidateOutputActions() {
        copy.isEnabled = false
        copy.resetCopyFeedback()
        save?.display(output, fresh: false)
    }

    /// 同一轮输入、诊断与执行结果会发布多次，统一在属性写入后刷新一次。
    func bind(_ execution: IndexFormatExecutionSession, refresh: @escaping (IndexFormatWorkbench) -> Void) {
        self.refresh = refresh
        execution.objectWillChange.sink { [weak self] in
            guard let self, !self.refreshing else { return }
            self.invalidateOutputActions()
            self.refreshing = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshing = false
                refresh(self)
            }
        }.store(in: &observations)
        refresh(self)
    }

    func display(input: String, execution: IndexFormatExecutionSession, syntax: IndexSyntaxKind?) {
        let binding = execution.binding
        display(input: input, output: binding.output, diagnostic: binding.error ?? binding.warning,
                diagnosticTone: binding.error == nil ? .warning : .error, diagnosticDetail: execution.diagnostic,
                diagnosticMarker: execution.diagnosticMarker, syntax: syntax, isRunning: execution.isRunning,
                isOutputFresh: execution.isOutputFresh, clearDisabled: input.isEmpty && !execution.hasClearableContent)
    }

    func display(input: String, output: String, diagnostic: String? = nil, diagnosticTone: ToolFeedbackTone = .error,
                 diagnosticDetail: FormatDiagnostic? = nil, diagnosticMarker: IndexTextAreaDiagnosticMarker? = nil,
                 syntax: IndexSyntaxKind? = nil, isRunning: Bool = false, isOutputFresh: Bool = true,
                 clearDisabled: Bool = false, outputPresentation: IndexTextConversionOutputPresentation = .standard,
                 outputProcessingText: String? = nil, previewAuthorizationGeneration: Int = 0) {
        let stale = !isOutputFresh && (!output.isEmpty || diagnostic != nil)
        let hasDiagnostic = !isRunning && isOutputFresh && diagnostic != nil
        let arrived = !fresh && isOutputFresh && primary != nil && !output.isEmpty && diagnosticTone != .error
        fresh = isOutputFresh
        running = isRunning
        if !ExactUTF8Identity.isExactlyEqual(output, self.output) {
            copy.resetCopyFeedback()
            self.output = output
        }
        if droppedFile.rejection != nil && !ExactUTF8Identity.isExactlyEqual(input, editor.textView.string) {
            droppedFile.dismissRejection()
        }
        editor.display(input)
        clear.isEnabled = !clearDisabled
        copy.isEnabled = isOutputFresh && !output.isEmpty
        save?.display(output, fresh: isOutputFresh)
        primary?.isEnabled = !isRunning && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        status.isHidden = !isRunning && !stale
        status.stringValue = isRunning ? action.labels.running : action.labels.stale
        status.setAccessibilityLabel("信息：\(status.stringValue)")
        updateSpinner()
        currentMessage = hasDiagnostic ? diagnostic : nil
        currentDetail = hasDiagnostic ? diagnosticDetail : nil
        currentTone = diagnosticTone
        currentMarker = hasDiagnostic ? diagnosticMarker : nil
        editor.updateDiagnostic(currentMarker, requestToken: diagnosticNavigationToken)
        showDiagnostic(rejection: droppedFile.rejection)
        let error = hasDiagnostic && diagnosticTone == .error
        if error != errorTinted { setErrorState(error, animated: isLive && window != nil && !reduceMotion) }
        outputSurface.display(output, syntax: syntax, presentation: outputPresentation, processing: outputProcessingText,
                              authorizationGeneration: previewAuthorizationGeneration, label: stale ? "输出，结果已过期" : "输出")
        if arrived && isLive && !reduceMotion { pulseOutput() }
        needsLayout = true
    }

    func revokeRemoteImages() { outputSurface.revokeRemoteImages() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\r",
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let primary {
            // 与图片工作台相同，直接把快捷键交给活动按钮，避免模拟鼠标点击的嵌套事件循环。
            return isLive && primary.accessibilityPerformPress()
        }
        return super.performKeyEquivalent(with: event)
    }

    override func setLive(_ live: Bool) {
        isLive = live
        for pane in hovers { pane.setLive(live, reduceMotion: reduceMotion) }
        for case let menu as NSPopUpButton in leadingControls {
            if !live { menu.menu?.cancelTracking() }
            menu.isEnabled = live
        }
        editor.textView.isEditable = live
        editor.textView.isSelectable = live
        outputSurface.setLive(live)
        copy.keyEquivalent = live ? "c" : ""
        if live {
            editor.textView.onFileDrop = { [weak self] text in
                guard let self, self.isLive else { return }
                self.onDrop(text)
            }
        } else {
            editor.textView.onFileDrop = nil
            droppedFile.invalidate()
            droppedFile.setDropTargeted(false)
            diagnostic.closeDetails()
            layer?.removeAnimation(forKey: "borderColor")
            outputPulse.removeAllAnimations()
        }
        updateSpinner()
        refresh?(self)
    }

    private func showDiagnostic(rejection: IndexDroppedTextRejection?) {
        if let rejection {
            diagnostic.display(diagnostic: nil, message: rejection.message, onDismiss: droppedFile.dismissRejection)
        } else {
            diagnostic.display(diagnostic: currentDetail, message: currentMessage, tone: currentTone,
                               onLocate: currentMarker == nil ? nil : { [weak self] in self?.locate() })
        }
        needsLayout = true
    }

    private func locate() {
        guard isLive, let currentMarker else { return }
        diagnosticNavigationToken &+= 1
        editor.updateDiagnostic(currentMarker, requestToken: diagnosticNavigationToken)
    }

    private func updateSpinner() {
        if isLive && running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func pulseOutput() {
        outputPulse.backgroundColor = ToolPalette.accent.withAlphaComponent(0.015).cgColor
        outputPulse.borderColor = ToolPalette.accentBorder.withAlphaComponent(0.28).cgColor
        let arc = CAKeyframeAnimation(keyPath: "opacity")
        arc.beginTime = CACurrentMediaTime() + ToolMotion.Duration.outputBreathDelay
        arc.duration = ToolMotion.Duration.outputBreathHalfArc * 2
        arc.values = [0, 1, 0]
        arc.keyTimes = [0, 0.5, 1]
        arc.timingFunctions = [ToolMotion.AppKitPreset.controlFeedback.timingFunction,
                               ToolMotion.AppKitPreset.pageExit.timingFunction]
        outputPulse.add(arc, forKey: "outputBreath")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { layer?.removeAnimation(forKey: "borderColor") }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setErrorState(errorTinted)
    }

    private func setErrorState(_ active: Bool, animated: Bool = false) {
        errorTinted = active
        let shadow = NSShadow()
        shadow.shadowColor = active ? ToolPalette.errorSoft : ToolPalette.panelShadow
        shadow.shadowBlurRadius = active ? 3 : ToolTheme.Shadow.panel.radius
        shadow.shadowOffset = NSSize(width: 0, height: active ? 0 : -ToolTheme.Shadow.panel.y)
        self.shadow = shadow

        // 在现有图层上只过渡边框色，不改变内容尺寸或创建延时任务。
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = ToolPalette.error.withAlphaComponent(active ? 0.55 : 0).cgColor
            ToolMotion.AppKitPreset.applyErrorTint(to: layer, color: color, active: active, animated: animated)
        }
    }

    override func layout() {
        super.layout()
        let inset = ToolMetrics.Spacing.md
        let gap = ToolMetrics.Spacing.sm
        let row = ToolMetrics.ControlHeight.bar44
        divider.frame = NSRect(x: 0, y: row - 0.5, width: bounds.width, height: 0.5)
        diagnostic.frame = NSRect(x: inset, y: row, width: max(0, bounds.width - 2 * inset), height: diagnostic.isHidden ? 0 : 36)
        let y = diagnostic.frame.maxY + gap
        let width = max(0, (bounds.width - gap) / 2 - inset)
        editor.frame = NSRect(x: inset, y: y, width: width, height: max(0, bounds.height - inset - y))
        outputSurface.frame = editor.frame.offsetBy(dx: width + gap, dy: 0)
        outputPulse.frame = outputSurface.frame
        for hover in hovers { hover.frame = hover.background.frame }

        func place(_ view: NSView, at x: CGFloat) {
            let size = view.intrinsicContentSize
            view.frame = NSRect(origin: NSPoint(x: x, y: (row - size.height) / 2), size: size)
        }
        var right = bounds.width - inset
        for case let view? in [primary, save, copy, clear] as [NSView?] {
            right -= view.intrinsicContentSize.width
            place(view, at: right)
            right -= 6
        }
        let controlWidth = leadingControls.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + 6 }
        place(inputTitle, at: inset)
        inputTitle.isHidden = inputTitle.frame.maxX + controlWidth > outputSurface.frame.minX
        var x = inputTitle.isHidden ? inset : inputTitle.frame.maxX + 6
        for control in leadingControls {
            place(control, at: x)
            x = control.frame.maxX + 6
        }
        let messageWidth = status.isHidden ? 0 : min(160, status.intrinsicContentSize.width + (running ? 20 : 0))
        let available = right - (outputControl.map { $0.intrinsicContentSize.width + 6 } ?? 0) - messageWidth
        x = max(x, min(outputSurface.frame.minX, available - outputTitle.intrinsicContentSize.width - 6))
        place(outputTitle, at: x)
        outputTitle.isHidden = outputTitle.frame.maxX > available
        if !outputTitle.isHidden { x = outputTitle.frame.maxX + 6 }
        if let outputControl {
            place(outputControl, at: x)
            x = outputControl.frame.maxX + 6
        }
        spinner.frame = NSRect(x: x, y: (row - 16) / 2, width: 16, height: 16)
        if running { x += 20 }
        let size = status.intrinsicContentSize
        status.frame = NSRect(x: x, y: (row - size.height) / 2, width: max(0, min(size.width, right - x)), height: size.height)
    }
}
