import AppKit

@MainActor
final class GeneratorHubWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    nonisolated static let toolID: ToolID = "generator"

    static let key = ToolWorkspaceKey<GeneratorHubWorkspaceModel>(toolID: toolID) { preferences in
        GeneratorHubWorkspaceModel(preferences: preferences)
    }

    private static let segmentPreference = ToolPreferenceKey<Segment>.rawRepresentable(
        "tools.generator.segment.v1",
        default: .token
    )

    enum Segment: String, CaseIterable, Sendable, HubSegmentIdentifier {
        case token
        case uuid
        case password

        var label: String {
            switch self {
            case .token: return "Token"
            case .uuid: return "UUID"
            case .password: return "密码"
            }
        }

        var subtitle: String {
            switch self {
            case .token: return "使用系统安全随机数生成 Base64url、Hex 或字符集 Token。"
            case .uuid: return "批量生成 UUID v4 或按时间排序的 UUID v7，支持单个复制与全部复制。"
            case .password: return "生成网站兼容的随机密码，可设置长度与字符类别。"
            }
        }
    }

    @ObservedState var segment: Segment {
        didSet {
            guard segment != oldValue else { return }
            preferences.set(segment, for: Self.segmentPreference)
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        segment = preferences.value(for: Self.segmentPreference)
    }
}

final class GeneratorHubPageController: ToolHubPageController<GeneratorHubWorkspaceModel.Segment> {
    private let repository: ToolWorkspaceRepository

    init(repository: ToolWorkspaceRepository) {
        self.repository = repository
        let workspace = repository.model(for: GeneratorHubWorkspaceModel.key)
        super.init(title: "生成器", toolID: GeneratorHubWorkspaceModel.toolID, semantic: .queryListWorkspace,
                   selection: workspace.$segment, select: { workspace.segment = $0 })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeContent(for segment: GeneratorHubWorkspaceModel.Segment) -> ToolHubContent {
        switch segment {
        case .token: IndexTokenGeneratorSegment(model: repository.model(for: TokenGeneratorToolWorkspaceModel.key), owner: self)
        case .uuid: IndexUUIDGeneratorSegment(model: repository.model(for: UUIDGeneratorToolWorkspaceModel.key), owner: self)
        case .password: IndexPasswordGeneratorSegment(model: repository.model(for: PasswordGeneratorToolWorkspaceModel.key), owner: self)
        }
    }
}

class GeneratorSegment: ToolHubContent {
    private weak var owner: ToolPageController?
    private let segment: GeneratorHubWorkspaceModel.Segment
    private let generate: () -> Void
    private let values: () -> [String]
    private let error: () -> String?
    private var needsInitialGeneration: Bool
    private let parameters = ToolSurface()
    private let rows: IndexGeneratedValueRowList
    private var controls: [NSView] = []
    private var switches: [ToolOptionSwitch] = []
    private let lengthLabel = NSTextField.toolLabel("长度", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary)
    private var length: ToolNumberInput?
    private var choices: NumberConversionOptions?
    private var live = false
    var timestamp: NSTextField? {
        didSet { if let timestamp { parameters.addSubview(timestamp) } }
    }
    private lazy var copy = ToolActionButton("全部复制", style: .secondary) { [weak self] in self?.copyAll() }
    private lazy var run = ToolActionButton("生成", style: .primary, keycap: "⌘↩") { [weak self] in
        guard let self, live else { return }
        if let length, let editor = length.field.currentEditor() as? NSTextView {
            guard !editor.hasMarkedText() else { return }
            let previous = length.value
            length.commit()
            if length.value != previous { return }
        }
        refresh()
    }

    init(owner: ToolPageController, segment: GeneratorHubWorkspaceModel.Segment, needsInitialGeneration: Bool,
         generate: @escaping () -> Void, values: @escaping () -> [String], error: @escaping () -> String?) {
        self.owner = owner
        self.segment = segment
        self.generate = generate
        self.values = values
        self.error = error
        self.needsInitialGeneration = needsInitialGeneration
        let noun = segment == .password ? segment.label : " " + segment.label
        rows = IndexGeneratedValueRowList(owner: owner, copyHelp: "复制此" + noun, wrapsValues: segment != .uuid)
        super.init(frame: .zero)
        for surface in [parameters, rows] {
            surface.fill = ToolPalette.panelBackground
            surface.stroke = .clear
            surface.strokeWidth = 0
            surface.radius = ToolMetrics.CornerRadius.panel
            addSubview(surface)
        }
        run.setActionLabel("生成" + noun + "（⌘↩）")
        run.keyEquivalentModifierMask = .command
        parameters.addSubview(run)
        parameters.addSubview(copy)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\r",
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            return live && run.accessibilityPerformPress()
        }
        return super.performKeyEquivalent(with: event)
    }

    override func setLive(_ live: Bool) {
        length?.setLive(live)
        self.live = live
        run.keyEquivalent = live ? "\r" : ""
        for item in switches { item.setLive(live && !item.isHidden) }
        if live {
            refresh(regenerate: needsInitialGeneration)
            needsInitialGeneration = false
        }
    }

    private func refresh(regenerate: Bool = true) {
        guard live else { return }
        if regenerate { generate() }
        let output = values()
        copy.resetCopyFeedback()
        copy.isEnabled = !output.isEmpty
        rows.display(output, emptyText: error() ?? IndexEmptyStateCopy.noResults, animate: regenerate)
        needsLayout = true
    }

    private func copyAll() {
        guard live, let owner, owner.entryGeneration > 0 else { return }
        let text = values().joined(separator: "\n")
        guard !text.isEmpty else { return }
        guard IndexPasteboard.copyString(text, to: owner.pasteboard) else {
            owner.toastCenter?.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            return
        }
        owner.toastCenter?.show(ToolFeedbackCopy.copiedAll(noun: segment.label), tone: .success)
        copy.confirmCopy()
    }

    private func add(_ control: NSView) {
        controls.append(control)
        parameters.addSubview(control)
    }

    func addChoices(_ label: String, items: [(String, String)], selected: String, change: @escaping (String) -> Void) {
        add(NSTextField.toolLabel(label, font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary))
        let options = NumberConversionOptions(items: items, accessibilityLabel: label) { [weak self] key in
            guard let self, self.live else { return }
            change(key)
        }
        choices = options
        options.select(selected, reduceMotion: true)
        add(options)
    }

    func select(_ key: String) {
        choices?.select(key, reduceMotion: owner?.reduceMotion ?? true)
        refresh()
    }

    func addLength(_ value: Int, range: ClosedRange<Int>, change: @escaping (Int) -> Void) {
        let normalized = min(range.upperBound, max(range.lowerBound, value))
        change(normalized)
        let input = ToolNumberInput(value: normalized, range: range) { [weak self] next in
            change(next)
            self?.refresh()
        }
        input.field.setAccessibilityLabel(lengthLabel.stringValue)
        length = input
        add(lengthLabel)
        add(input)
    }

    func addQuantity(_ value: Int, range: ClosedRange<Int>, change: @escaping (Int) -> Void) {
        add(NSTextField.toolLabel("数量", font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary))
        add(IndexStepperInput(value: value, range: range) { [weak self] next in
            change(next)
            self?.refresh()
        })
    }

    func addOption(_ title: String, value: Bool, change: @escaping (Bool) -> Void) {
        let item = ToolOptionSwitch(title: title, isOn: value) { [weak self] next in
            change(next)
            self?.refresh()
        }
        switches.append(item)
        add(item)
    }

    func showCharacterOptions(_ visible: Bool) {
        lengthLabel.stringValue = visible ? "长度" : "字节数"
        length?.field.setAccessibilityLabel(lengthLabel.stringValue)
        for item in switches {
            item.isHidden = !visible
            item.setLive(live && visible)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let spacing: CGFloat = segment == .uuid ? 10 : 6
        var right = bounds.width - 12
        let actions: [NSView?] = [run, copy, timestamp]
        for case let view? in actions {
            let size = view.intrinsicContentSize
            right -= size.width
            view.frame = NSRect(origin: NSPoint(x: right, y: 26 - size.height / 2), size: size)
            right -= spacing
        }
        let limit = right + spacing - (segment == .uuid ? 12 : 16)
        let height = arrangeControls(until: limit)
        parameters.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(32, height) + 20)
        let y = parameters.frame.maxY + ToolMetrics.Spacing.md
        rows.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
    }

    private func arrangeControls(until limit: CGFloat) -> CGFloat {
        let gap: CGFloat = segment == .uuid ? 10 : 8
        var x: CGFloat = 12
        var y: CGFloat = 10
        var line: [NSView] = []
        var height: CGFloat = 0
        func centerLine() {
            for view in line { view.frame.origin.y = y + (height - view.frame.height) / 2 }
        }
        for control in controls where !control.isHidden {
            let size = control.intrinsicContentSize
            var required = size.width
            if segment == .password, control === switches.first {
                required = switches.reduce(-12) { $0 + $1.intrinsicContentSize.width + 12 }
            }
            if !line.isEmpty && x + required > limit {
                centerLine()
                y += height + 8
                height = 0
                x = 12
                line.removeAll(keepingCapacity: true)
            }
            line.append(control)
            height = max(height, size.height)
            control.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + (segment == .password && control is ToolOptionSwitch ? 12 : gap)
        }
        centerLine()
        return y + height - 10
    }
}
