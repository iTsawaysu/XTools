import XToolsCore
import AppKit

@MainActor
final class YAMLPrettifyToolWorkspaceModel: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let key = ToolWorkspaceKey<YAMLPrettifyToolWorkspaceModel>(toolID: FormatterHubWorkspaceModel.toolID, slot: "yaml") { preferences in
        YAMLPrettifyToolWorkspaceModel(preferences: preferences)
    }

    @ObservedState var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            execution.sourceDidChange()
        }
    }
    @ObservedState var sortKeys: Bool = false {
        didSet {
            guard sortKeys != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(sortKeys, for: TextDevelopmentToolPreferenceKeys.yamlSortKeys)
        }
    }

    let execution = IndexFormatExecutionSession()
    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        sortKeys = preferences.value(for: TextDevelopmentToolPreferenceKeys.yamlSortKeys)
    }

    func clear() {
        execution.invalidate()
        input = ""
    }

    func makeWorkbench(owner: ToolPageController) -> IndexFormatWorkbench {
        let sort = ToolOptionSwitch(title: "Key 排序", isOn: sortKeys) { [self] value in
            sortKeys = value
            if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { format() }
        }
        let bench = IndexFormatWorkbench(
            owner: owner,
            inputPlaceholder: "key:   value\nlist:\n   - a\n   - b",
            leadingControls: [sort],
            onEdit: { self.input = $0 }, onFormat: format, onClear: clear
        )
        bench.bind(execution) { [self] workbench in
            sort.display(sortKeys)
            sort.setLive(workbench.isLive)
            workbench.display(input: input, execution: execution, syntax: .yaml)
        }
        return bench
    }

    private func format() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            execution.invalidate()
            return
        }

        let options = YAMLPrettifier.Options(
            indent: 2,
            sortKeys: sortKeys
        )
        let snapshot = (input: input, options: options)
        execution.schedule(snapshot: snapshot, sourceText: snapshot.input, delay: .zero, cooperativeCancellation: true) { snapshot in
            FormatRunner.run(snapshot.input) {
                try YAMLPrettifier.formatValidated($0, options: snapshot.options)
            }
            .binding(text: { $0 })
        }
    }
}
