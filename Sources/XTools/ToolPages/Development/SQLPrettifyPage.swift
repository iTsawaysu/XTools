import XToolsCore
import AppKit

@MainActor
final class SQLPrettifyToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let key = ToolWorkspaceKey<SQLPrettifyToolWorkspaceModel>(toolID: FormatterHubWorkspaceModel.toolID, slot: "sql") { preferences in
        SQLPrettifyToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            execution.sourceDidChange()
        }
    }
    @ObservedState var keywordCase: SQLFormatting.KeywordCase {
        didSet {
            guard keywordCase != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(keywordCase, for: TextDevelopmentToolPreferenceKeys.sqlKeywordCase)
        }
    }
    @ObservedState var formatMode: FormatterIndentMode {
        didSet {
            guard formatMode != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(formatMode, for: TextDevelopmentToolPreferenceKeys.sqlIndent)
        }
    }

    let execution = IndexFormatExecutionSession()
    private let preferences: ToolPreferenceStore

    var output: String { execution.binding.output }
    var error: String? { execution.binding.error }

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        keywordCase = preferences.value(for: TextDevelopmentToolPreferenceKeys.sqlKeywordCase)
        formatMode = preferences.value(for: TextDevelopmentToolPreferenceKeys.sqlIndent)
    }

    func clear() {
        execution.invalidate()
        input = ""
    }

    func makeWorkbench(owner: ToolPageController) -> IndexFormatWorkbench {
        let indent = NumberConversionOptions(indentLabel: nil) { [self] mode in
            formatMode = mode
            if !execution.binding.output.isEmpty { format() }
        }
        let casing = NumberConversionOptions(items: [("upper", "大写"), ("lower", "小写")],
                                             compact: true, accessibilityLabel: "关键字大小写") { [self] id in
            keywordCase = id == "lower" ? .lower : .upper
            if !execution.binding.output.isEmpty { format() }
        }
        let bench = IndexFormatWorkbench(
            owner: owner,
            inputPlaceholder: "with active_users as (select id,name from users where deleted_at is null) select * from active_users order by name",
            leadingControls: [indent, casing],
            onEdit: { self.input = $0 }, onFormat: format, onClear: clear
        )
        bench.bind(execution) { [self] workbench in
            indent.select(formatMode.id, reduceMotion: workbench.reduceMotion)
            casing.select(keywordCase.rawValue, reduceMotion: workbench.reduceMotion)
            workbench.display(input: input, execution: execution, syntax: .sql)
        }
        return bench
    }

    private func format() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            execution.invalidate()
            return
        }

        let indentWidth = formatMode == .four ? 4 : 2
        let minify = formatMode == .compact
        let snapshot = (
            input: input,
            options: SQLFormatting.Options(
                keywordCase: keywordCase,
                indentWidth: indentWidth,
                minify: minify
            )
        )
        execution.schedule(snapshot: snapshot, sourceText: snapshot.input, delay: .zero, cooperativeCancellation: true) { snapshot in
            FormatRunner.run(snapshot.input) {
                try SQLFormatting.format($0, options: snapshot.options)
            }
            .binding(text: { $0 })
        }
    }
}
