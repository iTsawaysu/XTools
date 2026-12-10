import XToolsCore
import AppKit
import Combine

@MainActor
final class ChmodToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "chmod-calculator"

    static let key = ToolWorkspaceKey<ChmodToolWorkspaceModel>(toolID: toolID) { _ in
        ChmodToolWorkspaceModel()
    }

    @Published private(set) var mode: ChmodMode
    @Published private(set) var octalDraft: String
    @Published private(set) var error: String?

    init(mode: ChmodMode = .standard644) {
        self.mode = mode
        octalDraft = mode.octalString
    }

    func updateOctalDraft(_ draft: String) {
        octalDraft = draft

        do {
            mode = try ChmodMode(octal: draft)
            error = nil
        } catch let issue {
            self.error = issue.localizedDescription
        }
    }

    func set(_ value: Bool, for keyPath: WritableKeyPath<ChmodMode, Bool>) {
        var updated = mode
        updated[keyPath: keyPath] = value
        mode = updated
        octalDraft = updated.octalString
        error = nil
    }

    var u1: Bool {
        get { mode.owner.execute }
        set { set(newValue, for: \ChmodMode.owner.execute) }
    }

    var o4: Bool {
        get { mode.other.read }
        set { set(newValue, for: \ChmodMode.other.read) }
    }
}

final class ChmodPageController: ToolPageController {
    private let workspace: ChmodToolWorkspaceModel
    private let input: ToolInputView
    private let matrix: ChmodMatrix
    private let output = ChmodResult()
    private lazy var copyButton = ToolActionButton("复制八进制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        self?.copyOctal()
    }

    private func copyOctal() { copyText(workspace.mode.octalString, from: copyButton) }

    init(workspace: ChmodToolWorkspaceModel) {
        self.workspace = workspace
        input = ToolInputView("644 或 4755", alignment: .center, maxWidth: 280, onChange: workspace.updateOctalDraft)
        matrix = ChmodMatrix(workspace: workspace)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("Chmod 计算器", subtitle: "在八进制与 rwx（含特殊权限位）之间双向换算。",
                                semantic: .naturalHeightShortResultPanel)
        input.field.setAccessibilityLabel("Chmod 八进制权限")
        input.field.setAccessibilityHelp("输入三位 rwx 权限或四位特殊权限模式")
        page.addSection(ToolPanelView("八进制权限", content: input)) { [input] width in
            ToolPanelView.height(forContent: input.height(forWidth: width - 2 * IndexPanelMetrics.contentPadding))
        }
        page.addSection(ToolPanelView("权限矩阵", content: matrix),
                        height: ToolPanelView.height(forContent: ChmodMatrix.height))
        page.addSection(ToolPanelView("结果", content: output, accessory: copyButton),
                        height: ToolPanelView.height(forContent: output.contentHeight))
        view = page
        workspace.$octalDraft.sink { [weak self] in self?.input.display($0) }.store(in: &observations)
        workspace.$error.sink { [weak self] in self?.input.error = $0 }.store(in: &observations)
        workspace.$mode.removeDuplicates().sink { [weak self] mode in
            guard let self else { return }
            self.copyButton.resetCopyFeedback()
            let animated = self.entryGeneration > 0 && !self.reduceMotion && self.view.window != nil
            self.matrix.display(mode, animated: animated)
            self.output.display(mode, animated: animated)
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        if generation == 0, let editor = input.field.currentEditor(), input.window?.firstResponder === editor {
            input.window?.makeFirstResponder(nil)
        }
        super.setEntryGeneration(generation)
        matrix.setLive(generation > 0)
        output.value.isSelectable = generation > 0
    }
}

private final class ChmodMatrix: ToolSurface {
    static let height: CGFloat = 4 * 24 + 4 * 14 + 0.5
    private let rows = ["所有者", "所属组", "其他"].map {
        NSTextField.toolLabel($0, font: ToolFonts.body, color: ToolPalette.textSecondary)
    }
    private let divider = ToolSurface()
    private var toggles: [ChmodToggle] = []

    init(workspace: ChmodToolWorkspaceModel) {
        super.init(frame: .zero)
        divider.fill = ToolPalette.border
        divider.strokeWidth = 0
        divider.setAccessibilityElement(false)
        addSubview(divider)
        let triads: [WritableKeyPath<ChmodMode, ChmodMode.PermissionTriad>] = [\.owner, \.group, \.other]
        let permissions: [(String, WritableKeyPath<ChmodMode.PermissionTriad, Bool>)] =
            [("读 r", \.read), ("写 w", \.write), ("执行 x", \.execute)]
        for (label, triad) in zip(rows, triads) {
            addSubview(label)
            for (name, bit) in permissions {
                toggles.append(ChmodToggle(name, key: triad.appending(path: bit), workspace: workspace,
                                           label: label.stringValue + name))
            }
        }
        let special: [(String, WritableKeyPath<ChmodMode, Bool>, String)] =
            [("setuid", \.setuid, "显示所有者 s/S"), ("setgid", \.setgid, "显示所属组 s/S"), ("sticky", \.sticky, "显示其他用户 t/T")]
        for (name, key, hint) in special {
            let toggle = ChmodToggle(name, key: key, workspace: workspace, label: name)
            toggle.hint = hint
            toggle.setAccessibilityHelp("控制 \(name) 特殊权限位")
            toggles.append(toggle)
        }
        for toggle in toggles { addSubview(toggle) }
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        for toggle in toggles {
            toggle.isEnabled = live
            toggle.toolTip = live ? toggle.hint : nil
        }
    }

    func display(_ mode: ChmodMode, animated: Bool) {
        for toggle in toggles { toggle.display(mode[keyPath: toggle.key], animated: animated) }
    }

    override func layout() {
        super.layout()
        let width = min(520, bounds.width)
        let step = max(0, (width - 70) / 3)
        for (row, label) in rows.enumerated() {
            let y = CGFloat(row) * 38
            let height = label.intrinsicContentSize.height
            label.frame = NSRect(x: -2, y: y + (24 - height) / 2, width: 72, height: height)
            for column in 0..<3 {
                let toggle = toggles[row * 3 + column]
                toggle.frame = NSRect(x: 86 + CGFloat(column) * step, y: y, width: toggle.intrinsicContentSize.width, height: 24)
            }
        }
        divider.frame = NSRect(x: 0, y: 114, width: bounds.width, height: 0.5)
        var x: CGFloat = 0
        for toggle in toggles.suffix(3) {
            toggle.frame = NSRect(x: x, y: divider.frame.maxY + 14, width: toggle.intrinsicContentSize.width, height: 24)
            x = toggle.frame.maxX + 14
        }
    }
}

private final class ChmodToggle: NSButton {
    let key: WritableKeyPath<ChmodMode, Bool>
    private let workspace: ChmodToolWorkspaceModel
    private let thumb = ToolSurface()
    var hint: String?

    init(_ title: String, key: WritableKeyPath<ChmodMode, Bool>, workspace: ChmodToolWorkspaceModel, label: String) {
        self.key = key
        self.workspace = workspace
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.switch)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(label)
        action = #selector(change)
        target = self
        thumb.radius = 7
        thumb.strokeWidth = 0
        thumb.setAccessibilityElement(false)
        addSubview(thumb)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((title as NSString).size(withAttributes: [.font: ToolFonts.body]).width) + 43, height: 24)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil else { return false }
        state = state == .on ? .off : .on
        return sendAction(action, to: target)
    }

    @objc private func change() {
        guard isEnabled, window != nil else { return }
        workspace.set(state == .on, for: key)
    }

    func display(_ enabled: Bool, animated: Bool) {
        state = enabled ? .on : .off
        thumb.fill = enabled ? ToolPalette.accent : ToolPalette.textSecondary
        let next = NSRect(x: enabled ? 17 : 3, y: 5, width: 14, height: 14)
        if animated && next != thumb.frame {
            ToolMotion.AppKitPreset.controlFeedback.animate { thumb.animator().frame = next }
        } else {
            thumb.frame = next
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 2.5, width: 33, height: 19), xRadius: 10, yRadius: 10)
        (state == .on ? ToolPalette.accentSoft : ToolPalette.editorBackground).setFill()
        track.fill()
        (state == .on ? ToolPalette.accentBorder : ToolPalette.border).setStroke()
        track.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: ToolFonts.body, .foregroundColor: ToolPalette.textSecondary]
        let height = (title as NSString).size(withAttributes: attributes).height
        (title as NSString).draw(at: NSPoint(x: 43, y: bounds.midY - height / 2), withAttributes: attributes)
    }
}

private final class ChmodResult: ToolSurface {
    let value = NSTextField.toolLabel("", font: ToolFonts.heroValue, color: ToolPalette.accentHover)
    private let command = NSTextField.toolLabel("", font: ToolFonts.monoCaption, color: ToolPalette.textSecondary)
    var contentHeight: CGFloat {
        2 * ToolMetrics.Spacing.lg + value.intrinsicContentSize.height + 8 + command.intrinsicContentSize.height
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for label in [value, command] {
            label.alignment = .center
            label.wantsLayer = true
            addSubview(label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ mode: ChmodMode, animated: Bool) {
        if value.currentEditor() != nil { window?.makeFirstResponder(nil) }
        if animated {
            let fade = CATransition()
            fade.duration = ToolMotion.Duration.quick
            for field in [value, command] { field.layer?.add(fade, forKey: "mode") }
        }
        value.stringValue = mode.octalString
        command.stringValue = "chmod \(mode.octalString)  ·  \(mode.symbolicString)"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        value.frame = NSRect(x: 0, y: ToolMetrics.Spacing.lg, width: bounds.width, height: value.intrinsicContentSize.height)
        command.frame = NSRect(x: 0, y: value.frame.maxY + 8, width: bounds.width, height: command.intrinsicContentSize.height)
    }
}
