import XToolsCore
import AppKit
import Combine

struct StringObfuscationRequest: Equatable, Sendable {
    let input: String
    let keepFirst: Int
    let keepLast: Int
    let keepSpaces: Bool
    let replacementCharacter: Character

    var inputByteCount: Int {
        input.utf8.count
    }
}

typealias StringObfuscationRenderer = @Sendable (
    _ request: StringObfuscationRequest,
    _ shouldCancel: @escaping @Sendable () -> Bool
) -> String?

typealias StringObfuscationBackgroundRenderer = @Sendable (
    _ request: StringObfuscationRequest
) async -> String?

@MainActor
final class StringObfuscatorToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "string-obfuscator"

    static let synchronousInputByteLimit = 64 * 1_024
    // 档位收口：键盘输入类防抖统一走 IndexDebouncer.keystrokeDebounce（200ms）。
    static let backgroundDebounce: Duration = IndexDebouncer.keystrokeDebounce

    static let key = ToolWorkspaceKey<StringObfuscatorToolWorkspaceModel>(toolID: toolID) { preferences in
        StringObfuscatorToolWorkspaceModel(preferences: preferences)
    }

    @Published var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            refresh()
        }
    }
    @Published private(set) var output = ""
    @Published private(set) var isProcessing = false
    @Published private(set) var usesNativeOutput = false
    @Published var keepFirst: Int {
        didSet {
            guard keepFirst != oldValue else { return }
            preferences.set(keepFirst, for: SensitiveToolPreferenceKeys.obfuscatorKeepFirst)
            refresh()
        }
    }
    @Published var keepLast: Int {
        didSet {
            guard keepLast != oldValue else { return }
            preferences.set(keepLast, for: SensitiveToolPreferenceKeys.obfuscatorKeepLast)
            refresh()
        }
    }
    @Published var keepSpaces: Bool {
        didSet {
            guard keepSpaces != oldValue else { return }
            preferences.set(keepSpaces, for: SensitiveToolPreferenceKeys.obfuscatorKeepSpaces)
            refresh()
        }
    }
    @Published private(set) var replacementChar: String

    private let preferences: ToolPreferenceStore
    private let synchronousInputByteLimit: Int
    private var debounce: InputDebounce
    private let renderer: StringObfuscationRenderer
    private let backgroundRenderer: StringObfuscationBackgroundRenderer
    private let workGate = AsyncWorkGate()

    init(
        preferences: ToolPreferenceStore,
        synchronousInputByteLimit: Int = StringObfuscatorToolWorkspaceModel.synchronousInputByteLimit,
        debounce: Duration = StringObfuscatorToolWorkspaceModel.backgroundDebounce,
        renderer: @escaping StringObfuscationRenderer = { request, shouldCancel in
            StringObfuscator.obfuscate(
                request.input,
                keepFirst: request.keepFirst,
                keepLast: request.keepLast,
                keepSpaces: request.keepSpaces,
                replacementCharacter: request.replacementCharacter,
                shouldCancel: shouldCancel
            )
        },
        backgroundRenderer: StringObfuscationBackgroundRenderer? = nil
    ) {
        self.preferences = preferences
        self.synchronousInputByteLimit = max(0, synchronousInputByteLimit)
        self.debounce = InputDebounce(debounce)
        self.renderer = renderer
        self.backgroundRenderer = backgroundRenderer ?? { request in
            await Self.renderInBackground(request)
        }
        keepFirst = preferences.value(for: SensitiveToolPreferenceKeys.obfuscatorKeepFirst)
        keepLast = preferences.value(for: SensitiveToolPreferenceKeys.obfuscatorKeepLast)
        keepSpaces = preferences.value(for: SensitiveToolPreferenceKeys.obfuscatorKeepSpaces)

        let storedReplacement = preferences.value(for: SensitiveToolPreferenceKeys.obfuscatorReplacementCharacter)
        replacementChar = storedReplacement.count == 1 ? storedReplacement : "*"
    }

    func setReplacementCharacter(_ newValue: String) {
        let limitedValue = String(newValue.prefix(1))
        guard !ExactUTF8Identity.isExactlyEqual(replacementChar, limitedValue) else { return }
        replacementChar = limitedValue
        preferences.set(limitedValue, for: SensitiveToolPreferenceKeys.obfuscatorReplacementCharacter)
        refresh()
    }

    func clear() {
        guard !input.isEmpty else {
            invalidateCurrentRequest()
            clearDerivedState()
            return
        }
        input = ""
    }

    private func refresh() {
        invalidateCurrentRequest()

        guard !input.isEmpty else {
            clearDerivedState()
            return
        }

        let request = StringObfuscationRequest(
            input: input,
            keepFirst: keepFirst,
            keepLast: keepLast,
            keepSpaces: keepSpaces,
            replacementCharacter: replacementChar.first ?? "*"
        )

        guard request.inputByteCount > synchronousInputByteLimit else {
            output = renderer(request) { false } ?? ""
            isProcessing = false
            usesNativeOutput = false
            return
        }

        output = ""
        isProcessing = true
        usesNativeOutput = true
        scheduleBackgroundRender(for: request)
    }

    private func scheduleBackgroundRender(for request: StringObfuscationRequest) {
        let token = workGate.token
        workGate.schedule(debounce: debounce.delay()) { [weak self] in
            guard let self, self.workGate.isCurrent(token) else { return }

            let result = await backgroundRenderer(request)

            guard self.workGate.isCurrent(token) else { return }
            self.output = result ?? ""
            self.isProcessing = false
        }
    }

    private func invalidateCurrentRequest() {
        workGate.invalidate()
    }

    private func clearDerivedState() {
        output = ""
        isProcessing = false
        usesNativeOutput = false
    }

    nonisolated private static func renderInBackground(
        _ request: StringObfuscationRequest
    ) async -> String? {
        let task = Task.detached(priority: .userInitiated) {
            StringObfuscator.obfuscate(
                request.input,
                keepFirst: request.keepFirst,
                keepLast: request.keepLast,
                keepSpaces: request.keepSpaces,
                replacementCharacter: request.replacementCharacter,
                shouldCancel: { Task.isCancelled }
            )
        }

        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

final class StringObfuscatorPageController: ToolPageController {
    private let workspace: StringObfuscatorToolWorkspaceModel
    private lazy var controls = ObfuscationControls(workspace: workspace)
    private lazy var workbench = ToolTextConversionView(
        owner: self, inputTitle: "输入", outputTitle: "遮蔽后", placeholder: "输入要遮蔽的字符串…",
        semantic: .securityTransformWorkspace,
        inputCount: .charactersOrUTF8Size(largeTextByteLimit: StringObfuscatorToolWorkspaceModel.synchronousInputByteLimit),
        inputRenderingMode: .textKit2Viewport,
        onEdit: { [weak self] text in
            guard let self, self.entryGeneration > 0,
                  !ExactUTF8Identity.isExactlyEqual(text, self.workspace.input) else { return }
            self.workspace.input = text
        }, onClear: { [workspace] in workspace.clear() }
    )
    override var initialFocus: NSView? { workbench.editor.textView }

    init(workspace: StringObfuscatorToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("字符串遮蔽", subtitle: "保留首尾指定位数并遮蔽中部；遮蔽不是加密，仍可能泄露长度和结构。",
                                semantic: .securityTransformWorkspace)
        page.addSection(controls, height: ToolMetrics.ControlHeight.field38)
        page.addSection(workbench)
        view = page
        workspace.$input.combineLatest(workspace.$output, workspace.$isProcessing)
            .sink { [weak workbench] input, output, processing in
                workbench?.display(input: input, output: output, processing: processing ? "正在更新遮蔽结果…" : nil,
                                   clearDisabled: input.isEmpty && output.isEmpty)
            }.store(in: &observations)
        workspace.$keepFirst.combineLatest(workspace.$keepLast, workspace.$keepSpaces, workspace.$replacementChar)
            .sink { [weak controls] first, last, spaces, replacement in
                controls?.display(first: first, last: last, spaces: spaces, replacement: replacement)
            }.store(in: &observations)
        controls.setLive(entryGeneration > 0)
        workbench.setLive(entryGeneration > 0)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        controls.setLive(generation > 0)
        workbench.setLive(generation > 0)
    }
}

private final class ObfuscationControls: ToolSurface {
    private let first: ToolNumberInput
    private let last: ToolNumberInput
    private let spaces: ToolOptionSwitch
    private let replacement: ToolOptionInput
    private let group = ToolSurface()

    init(workspace: StringObfuscatorToolWorkspaceModel) {
        first = ToolNumberInput(value: workspace.keepFirst, range: SensitiveToolPreferenceKeys.obfuscatorKeepFirstRange,
                                fieldWidth: 36, embedsFlat: true) { workspace.keepFirst = $0 }
        last = ToolNumberInput(value: workspace.keepLast, range: SensitiveToolPreferenceKeys.obfuscatorKeepLastRange,
                               fieldWidth: 36, embedsFlat: true) { workspace.keepLast = $0 }
        spaces = ToolOptionSwitch(title: "保留空格", isOn: workspace.keepSpaces, inline: true) { workspace.keepSpaces = $0 }
        replacement = ToolOptionInput(placeholder: "*", fieldWidth: 44, embedsFlat: true)
        super.init(frame: .zero)
        replacement.onEdit = { [weak replacement] text in
            workspace.setReplacementCharacter(text)
            replacement?.display(workspace.replacementChar)
        }
        first.field.setAccessibilityLabel("保留首")
        last.field.setAccessibilityLabel("保留尾")
        replacement.field.setAccessibilityLabel("替换字符")
        group.fill = ToolPalette.utilityBackground
        group.radius = ToolMetrics.CornerRadius.field
        group.stroke = ToolPalette.strongBorder
        group.strokeWidth = 1
        addSubview(group)
        let height = ToolMetrics.ControlHeight.field38
        var x: CGFloat = 8
        func add(_ item: NSView, size: NSSize? = nil) {
            let size = size ?? item.intrinsicContentSize
            item.frame = NSRect(origin: NSPoint(x: x, y: (height - size.height) / 2), size: size)
            group.addSubview(item)
            x += size.width + 10
        }
        func label(_ title: String) {
            add(NSTextField.toolLabel(title, font: ToolFonts.bodyPlain, color: ToolPalette.textSecondary))
        }
        func divider() {
            let separator = ToolSurface()
            separator.fill = ToolPalette.strongBorder
            separator.strokeWidth = 0
            separator.setAccessibilityElement(false)
            add(separator, size: NSSize(width: 0.5, height: 20))
        }
        label("保留首")
        add(first)
        divider()
        label("保留尾")
        add(last)
        divider()
        add(spaces)
        divider()
        label("替换字符")
        add(replacement)
        group.frame = NSRect(x: 0, y: 0, width: x - 2, height: height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(first: Int, last: Int, spaces: Bool, replacement: String) {
        self.first.display(first)
        self.last.display(last)
        self.spaces.display(spaces)
        self.replacement.display(replacement)
    }

    func setLive(_ live: Bool) {
        first.setLive(live)
        last.setLive(live)
        spaces.setLive(live)
        replacement.setLive(live)
    }
}
