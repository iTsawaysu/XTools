import XToolsCore
import AppKit
import Combine

enum IndexConverterFailure: Error, Sendable {
    case invalidInput
}

typealias IndexConverterOperation = @Sendable (
    _ input: String,
    _ mode: String
) throws -> String

typealias IndexConverterEmptyInput = @Sendable (
    _ input: String,
    _ mode: String
) -> Bool

typealias IndexConverterErrorMessage = @Sendable (
    _ error: Error
) -> String

struct IndexConverterMode: Hashable, Identifiable {
    let id: String
    let label: String
}

struct IndexConverterRequest: Equatable, Hashable, Sendable {
    let input: String
    let mode: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mode == rhs.mode && ExactUTF8Identity.isExactlyEqual(lhs.input, rhs.input)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(mode)
        hasher.combine(ExactUTF8Identity(input))
    }

    var inputByteCount: Int {
        input.utf8.count
    }
}

enum IndexConverterExecutionResult: Equatable, Sendable {
    case success(String)
    case failure(String)
}

typealias IndexConverterBackgroundExecutor = @Sendable (
    _ request: IndexConverterRequest
) async -> IndexConverterExecutionResult

@MainActor
final class IndexConverterToolWorkspaceModel: ObservableObject {
    static let defaultSynchronousInputByteLimit = 4 * 1024
    static let defaultBackgroundDebounce: Duration = .milliseconds(120)

    @Published var mode: String {
        didSet {
            guard mode != oldValue, !isApplyingControlledMutation else { return }
            refresh()
        }
    }
    @Published var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue), !isApplyingControlledMutation else { return }
            inputReplacementToken = 0
            refresh()
        }
    }
    @Published private(set) var output = ""
    @Published private(set) var error: String?
    @Published private(set) var isProcessing = false
    @Published private(set) var inputReplacementToken = 0

    private let synchronousInputByteLimit: Int
    private let backgroundDebounce: Duration
    private let isEmptyInput: IndexConverterEmptyInput
    private let errorMessage: IndexConverterErrorMessage
    private let convert: IndexConverterOperation
    private let backgroundExecutor: IndexConverterBackgroundExecutor?

    private let workGate = AsyncWorkGate()
    private var completedRequest: IndexConverterRequest?
    private var isApplyingControlledMutation = false
    private var inputReplacementSequence = 0

    init(
        initialMode: String,
        synchronousInputByteLimit: Int = IndexConverterToolWorkspaceModel.defaultSynchronousInputByteLimit,
        backgroundDebounce: Duration = IndexConverterToolWorkspaceModel.defaultBackgroundDebounce,
        isEmptyInput: @escaping IndexConverterEmptyInput = { input, _ in input.isEmpty },
        errorMessage: @escaping IndexConverterErrorMessage = { _ in "转换失败。" },
        convert: @escaping IndexConverterOperation,
        backgroundExecutor: IndexConverterBackgroundExecutor? = nil
    ) {
        mode = initialMode
        self.synchronousInputByteLimit = synchronousInputByteLimit
        self.backgroundDebounce = backgroundDebounce
        self.isEmptyInput = isEmptyInput
        self.errorMessage = errorMessage
        self.convert = convert
        self.backgroundExecutor = backgroundExecutor
    }

    deinit {
        // AsyncWorkGate cancels its task when deallocated with the model.
    }

    func clear() {
        guard !input.isEmpty else {
            invalidateCurrentRequest()
            clearDerivedState()
            return
        }
        input = ""
    }

    func changeMode(
        to newMode: String,
        backfillModeTransition: @escaping (String, String) -> Bool
    ) {
        guard newMode != mode else { return }

        // 只有 backfill 语义会替换输入（output → input）；其余情形一律保留
        // 用户文本——出错后切方向是为了换方向重试，清空输入反而丢上下文。
        // 出错态 output 为空、completedRequest 为 nil，backfill 守卫自然拦下。
        let nextInput: String?
        if backfillModeTransition(mode, newMode),
           !isProcessing,
           !output.isEmpty,
           completedRequest == IndexConverterRequest(input: input, mode: mode) {
            nextInput = output
        } else {
            nextInput = nil
        }

        isApplyingControlledMutation = true
        mode = newMode
        if let nextInput {
            input = nextInput
            inputReplacementSequence &+= 1
            inputReplacementToken = inputReplacementSequence
        }
        isApplyingControlledMutation = false
        refresh()
    }

    private func refresh() {
        invalidateCurrentRequest()

        let request = IndexConverterRequest(input: input, mode: mode)
        guard !isEmptyInput(request.input, request.mode) else {
            clearDerivedState()
            return
        }

        guard request.inputByteCount > synchronousInputByteLimit else {
            publish(Self.execute(request, convert: convert, errorMessage: errorMessage), for: request)
            return
        }

        output = ""
        error = nil
        completedRequest = nil
        isProcessing = true
        scheduleBackgroundExecution(for: request)
    }

    private func scheduleBackgroundExecution(for request: IndexConverterRequest) {
        let debounce = backgroundDebounce
        let backgroundExecutor = backgroundExecutor
        let convert = convert
        let errorMessage = errorMessage
        let token = workGate.token

        workGate.schedule(debounce: debounce) { [weak self] in
            guard let self, self.workGate.isCurrent(token) else { return }

            let result: IndexConverterExecutionResult
            if let backgroundExecutor {
                result = await backgroundExecutor(request)
            } else {
                result = await Task.detached(priority: .userInitiated) {
                    Self.execute(request, convert: convert, errorMessage: errorMessage)
                }.value
            }

            guard self.workGate.isCurrent(token) else { return }
            self.publish(result, for: request)
        }
    }

    private func invalidateCurrentRequest() {
        workGate.invalidate()
    }

    private func clearDerivedState() {
        output = ""
        error = nil
        completedRequest = nil
        isProcessing = false
    }

    private func publish(
        _ result: IndexConverterExecutionResult,
        for request: IndexConverterRequest
    ) {
        switch result {
        case .success(let output):
            self.output = output
            error = nil
            completedRequest = request
        case .failure(let message):
            output = ""
            error = message
            completedRequest = nil
        }
        isProcessing = false
    }

    nonisolated private static func execute(
        _ request: IndexConverterRequest,
        convert: @escaping IndexConverterOperation,
        errorMessage: @escaping IndexConverterErrorMessage
    ) -> IndexConverterExecutionResult {
        do {
            return .success(try convert(request.input, request.mode))
        } catch {
            return .failure(errorMessage(error))
        }
    }
}

@MainActor
struct IndexConverterPage {
    let modes: [IndexConverterMode]
    let placeholder: String
    let backfillModeTransition: (String, String) -> Bool

    let workspaceKey: ToolWorkspaceKey<IndexConverterToolWorkspaceModel>

    static func resolvedInitialMode(
        requested initialMode: String?,
        modes: [IndexConverterMode]
    ) -> String {
        let fallback = modes.first?.id ?? ""
        guard let initialMode,
              modes.contains(where: { $0.id == initialMode }) else {
            return fallback
        }
        return initialMode
    }

    init(
        segment: EncodingHubWorkspaceModel.Segment,
        modes: [IndexConverterMode],
        initialMode: String? = nil,
        placeholder: String,
        backfillsOutputOnModeChange: Bool = false,
        backfillModeTransition: ((String, String) -> Bool)? = nil,
        isEmptyInputForMode: @escaping IndexConverterEmptyInput = { input, _ in input.isEmpty },
        errorMessage: @escaping IndexConverterErrorMessage = { _ in "转换失败。" },
        convert: @escaping IndexConverterOperation
    ) {
        self.modes = modes
        self.placeholder = placeholder
        self.backfillModeTransition = backfillModeTransition ?? { _, _ in backfillsOutputOnModeChange }

        let resolvedInitialMode = Self.resolvedInitialMode(requested: initialMode, modes: modes)
        workspaceKey = ToolWorkspaceKey(toolID: EncodingHubWorkspaceModel.toolID, slot: segment.rawValue) { _ in
            IndexConverterToolWorkspaceModel(
                initialMode: resolvedInitialMode,
                isEmptyInput: isEmptyInputForMode,
                errorMessage: errorMessage,
                convert: convert
            )
        }
    }
}

/// 工作区按分段保留，撤销、选区和文件拖入的有效期只属于当前挂载的编辑器。
final class EncodingSegmentContent: ToolHubContent {
    private let workbench: ToolTextConversionView
    private let droppedFile = IndexDroppedTextFile()
    private let workspace: IndexConverterToolWorkspaceModel
    private var caret = IndexTextAreaCaretPlacementState()
    override var initialFocus: NSView? { workbench.editor.textView }

    init(owner: ToolPageController, configuration: IndexConverterPage, workspace: IndexConverterToolWorkspaceModel) {
        self.workspace = workspace
        let modes = NumberConversionOptions(items: configuration.modes.map { ($0.id, $0.label) },
                                            compact: true, accessibilityLabel: "转换模式") { [weak owner] mode in
            guard let owner, owner.entryGeneration > 0 else { return }
            workspace.changeMode(to: mode, backfillModeTransition: configuration.backfillModeTransition)
        }
        workbench = ToolTextConversionView(
            owner: owner, inputTitle: "输入", outputTitle: "输出", placeholder: configuration.placeholder,
            leadingControl: modes,
            onEdit: { [weak owner] input in
                guard let owner, owner.entryGeneration > 0,
                      !ExactUTF8Identity.isExactlyEqual(input, workspace.input) else { return }
                workspace.input = input
            }, onClear: workspace.clear
        )
        super.init(frame: .zero)
        addSubview(workbench)
        let editor = workbench.editor
        editor.textView.sharedDroppedFile = droppedFile
        workspace.$mode.sink { [weak modes, weak owner] mode in
            modes?.select(mode, reduceMotion: owner?.reduceMotion ?? true)
        }.store(in: &observations)
        workspace.$input.dropFirst().sink { [weak droppedFile] _ in
            droppedFile?.invalidate()
            if droppedFile?.rejection != nil { droppedFile?.dismissRejection() }
        }.store(in: &observations)
        workspace.$input.combineLatest(workspace.$output, workspace.$error, workspace.$isProcessing)
            .sink { [weak workbench] input, output, error, processing in
                workbench?.display(input: input, output: output, error: error,
                                   processing: processing ? "正在转换…" : nil,
                                   clearDisabled: input.isEmpty && output.isEmpty && error == nil)
            }.store(in: &observations)
        workspace.$inputReplacementToken.sink { [weak self] token in
            self?.placeCaret(token)
        }.store(in: &observations)
        droppedFile.$rejection.sink { [weak workbench, weak droppedFile] rejection in
            workbench?.displayImportRejection(rejection) { [weak droppedFile] in droppedFile?.dismissRejection() }
        }.store(in: &observations)
        droppedFile.$isDropTargeted.removeDuplicates().sink { [weak editor] active in
            editor?.fill = active ? ToolPalette.selectionFill : ToolPalette.editorBackground
            editor?.stroke = active ? ToolPalette.focusRing : .clear
            editor?.strokeWidth = active ? ToolMetrics.BorderWidth.focus : 0
        }.store(in: &observations)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func placeCaret(_ token: Int) {
        let textView = workbench.editor.textView
        guard let range = caret.selectionRange(requestToken: token == 0 ? nil : token,
                                               text: textView.string, hasMarkedText: textView.hasMarkedText()) else { return }
        textView.setSelectedRange(range)
        IndexTextAreaScrollPositioning.revealInsertionPoint(in: textView, growsWithContent: false)
    }

    override func setLive(_ live: Bool) {
        workbench.setLive(live)
        let textView = workbench.editor.textView
        if live {
            textView.onFileDrop = { [weak self] text in
                guard let self, self.workbench.editor.textView.isEditable else { return }
                self.workspace.input = text
            }
        } else {
            textView.onFileDrop = nil
            droppedFile.invalidate()
            droppedFile.setDropTargeted(false)
        }
    }

    override func layout() {
        super.layout()
        workbench.frame = bounds
    }
}
