import XToolsCore
import AppKit

@MainActor
final class XMLFormatterToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let key = ToolWorkspaceKey<XMLFormatterToolWorkspaceModel>(toolID: FormatterHubWorkspaceModel.toolID, slot: "xml") { preferences in
        XMLFormatterToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            execution.sourceDidChange()
        }
    }
    @ObservedState var formatMode: FormatterIndentMode {
        didSet {
            guard formatMode != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(formatMode, for: TextDevelopmentToolPreferenceKeys.xmlIndent)
        }
    }

    let execution = IndexFormatExecutionSession()
    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        formatMode = preferences.value(for: TextDevelopmentToolPreferenceKeys.xmlIndent)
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
        let bench = IndexFormatWorkbench(
            owner: owner,
            inputPlaceholder: #"<root><item id="1">a</item></root>"#,
            leadingControls: [indent],
            onEdit: { self.input = $0 }, onFormat: format, onClear: clear
        )
        bench.bind(execution) { [self] workbench in
            indent.select(formatMode.id, reduceMotion: workbench.reduceMotion)
            workbench.display(input: input, execution: execution, syntax: .xml)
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
        let snapshot = (input: input, indentWidth: indentWidth, minify: minify)
        execution.schedule(snapshot: snapshot, sourceText: snapshot.input, delay: .zero, cooperativeCancellation: true) { snapshot in
            FormatRunner.run(snapshot.input) {
                try XMLFormatting.format($0, indentWidth: snapshot.indentWidth, minify: snapshot.minify)
            }
            .binding(text: { $0 })
        }
    }
}
