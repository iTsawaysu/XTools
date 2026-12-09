import XToolsCore
import SwiftUI

@MainActor
final class DiffToolWorkspaceModel: ObservableObject, ToolWorkspacePayloadEvicting {
    @Published var left = "" {
        didSet {
            if !isClearing { scheduleCurrent(delay: leftDebounce.delay()) }
        }
    }
    @Published var right = "" {
        didSet {
            if !isClearing { scheduleCurrent(delay: rightDebounce.delay()) }
        }
    }
    @Published var ignoreWhitespace: Bool = false {
        didSet { optionDidChange() }
    }
    @Published var ignoreCase: Bool = false {
        didSet { optionDidChange() }
    }
    @Published var ignoreArrayOrder: Bool = false {
        didSet { optionDidChange() }
    }
    @Published var foldUnchanged: Bool = false

    let execution: DiffExecutionSession
    let kind: DiffExecutionKind
    private let operation: DiffExecutionOperation
    // 两边分别合并连续输入，粘贴另一份文档时不必等待第一栏的防抖。
    private var leftDebounce: InputDebounce
    private var rightDebounce: InputDebounce
    private var isClearing = false
    private var needsResultRestore = false

    init(
        kind: DiffExecutionKind = .text,
        debounce: Duration = .milliseconds(200),
        operation: @escaping DiffExecutionOperation = DiffExecution.project
    ) {
        self.kind = kind
        self.leftDebounce = InputDebounce(debounce)
        self.rightDebounce = InputDebounce(debounce)
        self.operation = operation
        self.execution = DiffExecutionSession()
    }

    var leftDisplayText: String? { execution.binding.leftDisplayText }
    var rightDisplayText: String? { execution.binding.rightDisplayText }
    var diffRows: [DiffAlignedRow] { execution.binding.rows }
    var error: String? { execution.binding.error }

    var hasAnyContent: Bool {
        !left.isEmpty
            || !right.isEmpty
            || execution.binding != DiffExecutionBinding()
            || execution.isRunning
    }

    func clear() {
        needsResultRestore = false
        execution.invalidate()
        isClearing = true
        left = ""
        right = ""
        isClearing = false
    }

    func evictHeavyPayloads() {
        guard !execution.isRunning,
              !diffRows.isEmpty || leftDisplayText != nil || rightDisplayText != nil else { return }
        needsResultRestore = true
        execution.invalidate()
    }

    func restoreResultIfNeeded() {
        guard needsResultRestore else { return }
        scheduleCurrent(delay: .zero)
    }

    private func optionDidChange() {
        scheduleCurrent(delay: max(leftDebounce.delay(), rightDebounce.delay()))
    }

    private func scheduleCurrent(delay: Duration) {
        needsResultRestore = false
        let effectiveKind: DiffExecutionKind
        switch kind {
        case .text:
            effectiveKind = .text(options: TextDiffOptions(
                ignoreWhitespace: ignoreWhitespace,
                ignoreCase: ignoreCase
            ))
        case .json(let labels, _):
            effectiveKind = .json(
                labels: labels,
                options: JSONDiffOptions(
                    ignoreArrayOrder: ignoreArrayOrder,
                    foldUnchanged: false
                )
            )
        }
        let request = DiffExecutionRequest(kind: effectiveKind, left: left, right: right)
        execution.schedule(request: request, delay: delay, operation: operation)
    }
}

/// 「对比」Hub 的 JSON 分段，与文本分段共用工具身份，分别保留草稿。
struct IndexJSONDiffSegment: View {
    static let key = ToolWorkspaceKey<DiffToolWorkspaceModel>(toolID: DiffHubWorkspaceModel.toolID, slot: "json") { _ in
        DiffToolWorkspaceModel(
            kind: .json(labels: .init(left: "原始 JSON", right: "对比 JSON"))
        )
    }

    var body: some View {
        ToolWorkspaceHost(key: Self.key) { workspace, _ in
            IndexJSONDiffWorkspaceContent(
                workspace: workspace,
                execution: workspace.execution
            )
        }
    }
}

private struct IndexJSONDiffWorkspaceContent: View {
    @ObservedObject var workspace: DiffToolWorkspaceModel
    @ObservedObject var execution: DiffExecutionSession

    var body: some View {
        IndexEditableDiffWorkspace(
            inputTitle: "原始 JSON",
            outputTitle: "对比 JSON",
            leftPlaceholder: #"{"name":"Alice","age":30}"#,
            rightPlaceholder: #"{"name":"Bob","age":30,"city":"NY"}"#,
            leftDisplayText: execution.binding.leftDisplayText,
            rightDisplayText: execution.binding.rightDisplayText,
            left: $workspace.left,
            right: $workspace.right,
            rows: execution.binding.rows,
            resultState: execution.resultState,
            syntax: .json,
            foldUnchanged: workspace.foldUnchanged,
            error: execution.binding.error,
            warning: execution.binding.warning,
            onClear: workspace.clear,
            clearDisabled: !workspace.hasAnyContent,
            leadingControl: {
                HStack(spacing: 6) {
                    IndexOptionSwitch(title: "忽略数组顺序", style: .button, isOn: $workspace.ignoreArrayOrder)
                    ToolButton(
                        systemImage: "chevron.up.chevron.down",
                        role: .secondary,
                        size: .compact28,
                        state: workspace.foldUnchanged ? .active : .idle,
                        help: "折叠未变更行",
                        accessibilityLabel: "折叠未变更行"
                    ) {
                        workspace.foldUnchanged.toggle()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear(perform: workspace.restoreResultIfNeeded)
    }
}
